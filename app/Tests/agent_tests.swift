// Automatic notes and titles: request, checks, jobs, the store's syncing and the OpenBot calls.
import Foundation

private final class PretendChannel: AgentChannel {
    var sent: [(agent: String, text: String, id: String)] = []
    var sendError: Error?
    var state = DeliveryState(status: "running")
    func send(agent: CloudAgent, text: String, messageID: String) async throws -> String {
        if let sendError { throw sendError }
        sent.append((agent.id, text, messageID))
        return "delivery-\(sent.count)"
    }
    func delivery(agent: CloudAgent, id: String) async throws -> DeliveryState { state }
}

private final class Clock { var now = Date(timeIntervalSince1970: 1_800_000_000) }

private let segments = [
    Segment(start: 0, absoluteStart: nil, speaker: "Ann Example", text: "We approve the budget today.", key: "c1", language: "en"),
    Segment(start: 5, absoluteStart: nil, speaker: "Bea Beispiel", text: "I will send the offer by Monday.", key: "c2", language: "en"),
]

private func codes(_ job: NotesJob) -> String {
    cloudCheckpoints(jobID: job.id, lineCount: job.lineCount).map { "\"\($0.code)\"" }.joined(separator: ",")
}

private func answer(_ job: NotesJob, title: String = "Budget and offer", summary: String = "Budget talk.\\n\\nOffer due Monday.",
                    hash: String? = nil, id: String? = nil, checkpoints: String? = nil) -> String {
    """
    ```json
    {"requestId":"\(id ?? job.id)","transcriptHash":"\(hash ?? job.transcriptHash)","checkpoints":[\(checkpoints ?? codes(job))],"model":"pretend model",
     "title":"\(title)","summary":"\(summary)",
     "decisions":[{"text":"The budget is approved","lines":[1]},{"text":"Invented","lines":[44]}],
     "actions":[{"text":"Send the offer","owner":"Bea Beispiel","due":"Monday","lines":[2]},{"text":"Hire someone","owner":"Zed","due":"2030","lines":[2, true, "1"]}],
     "suggestions":[{"text":"Agree who checks the offer","lines":[]},"Plan a follow-up"]}
    ```
    """
}

private func permissions(_ path: String) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

@MainActor
func agentTests(home: URL, base: String, config: AppConfig, log: String) async {
    do {
        print("request and answer")
        let manager = FileManager.default
        let lines = libraryLines(segments)
        let hash = transcriptFingerprint(lines)
        let words = [DictionaryEntry(word: "Vantakula", heard: ["Wantakula"])]
        let data = try requestFile(jobID: "gist-x", task: .notes, hash: hash, lines: lines, spellings: words)
        let file = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let rules = (file["instructions"] as! [String]).joined(separator: " ")
        let sentLines = file["transcript"] as! [String]
        check("request holds numbered lines and a check code", sentLines.count == 3 && sentLines[0].hasPrefix("L1 [") && sentLines[2].hasPrefix("CHECKPOINT "))
        check("asks for English, a detailed summary, suggestions and a title", rules.contains("Write in English") && rules.contains("paragraphs") && rules.contains("suggestions") && rules.contains("title:")
              && (file["reply_shape"] as! [String: Any])["questions"] == nil)
        check("gives the spellings", ((file["spellings"] as? [[String: Any]])?.first?["write"] as? String) == "Vantakula")
        let titleOnly = try JSONSerialization.jsonObject(with: requestFile(jobID: "gist-y", task: .title, hash: hash, lines: lines, spellings: [])) as! [String: Any]
        check("a title request asks for no notes", (titleOnly["reply_shape"] as! [String: Any])["summary"] == nil)
        let marks = cloudCheckpoints(jobID: "gist-x", lineCount: 95)
        check("long transcripts get a code every 40 lines and at the end", marks.map(\.after) == [40, 80, 95])
        check("the message holds no transcript text", !agentMessage(jobID: "gist-x", task: .notes, path: "/p").contains("budget"))

        check("titles are cleaned", cleanTitle("\"Teams • Budget review.\"\n") == "Budget review" && cleanTitle(String(repeating: "long ", count: 40)).count <= 80 && cleanTitle("MS Teams - Budget review") == "Budget review")
        check("agent titles are shown in Title Case", titleCased("client demo preparation for the iOS app") == "Client Demo Preparation for the iOS App" && titleCased("बजट review of Q3") == "बजट Review of Q3")

        var job = NotesJob(id: "gist-x", meeting: "m", task: .notes, transcriptHash: hash, lineCount: 2, createdAt: Date())
        let parsed = try parseAnswer(answer(job), jobID: job.id, task: .notes, hash: hash, lineCount: 2, agent: "notes", lines: lines)
        let page = parsed.notes!
        check("title, multi-paragraph summary and all sections", parsed.title == "Budget and Offer" && page.summary.contains("\n\n")
              && page.items.map(\.kind) == [.decision, .action, .action, .suggestion, .suggestion])
        check("citations point at transcript keys; an unreal one is dropped", page.items[0].refs == ["c1"] && page.warnings.contains { $0.contains("1 point") })
        check("unsupported owner and deadline are removed and explained", page.items[2].owner == "" && page.items[2].due == "" && page.items[2].flags.count >= 2)
        check("a suggestion needs no line", page.items[3].refs.isEmpty && page.items[4].text == "Plan a follow-up")
        for (label, bad) in [("another request's answer", answer(job, id: "gist-other")), ("another transcript", answer(job, hash: "0000")),
                             ("an answer that skipped lines", answer(job, checkpoints: "\"00000000\"")), ("plain text", "I cannot do that."),
                             ("a missing summary", answer(job, summary: ""))] {
            check("refuses \(label)", (try? parseAnswer(bad, jobID: job.id, task: .notes, hash: hash, lineCount: 2, agent: "n", lines: lines)) == nil)
        }
        check("a title answer needs a title", (try? parseAnswer(answer(job, title: ""), jobID: job.id, task: .title, hash: hash, lineCount: 2, agent: "n", lines: lines)) == nil)

        let hindi = libraryLines([Segment(start: 0, absoluteStart: nil, speaker: "रवि", text: "मैं रिपोर्ट शुक्रवार तक भेज दूँगा।", key: "h1")])
        let translated = NoteCheck.item(NoteCheck.Raw(text: "Send the report", owner: "Ravi", due: "by Friday", lines: [1]), kind: .action, lines: [1: hindi[0]])!
        check("English notes about Hindi speech keep owner and deadline", translated.owner == "Ravi" && translated.due == "by Friday" && translated.flags.contains { $0.contains("translated") })

        print("automatic notes")
        let root = home.appendingPathComponent("agent-test")
        try? manager.removeItem(at: root)
        let library = try MeetingLibrary(folder: root.appendingPathComponent("library"))
        let channel = PretendChannel()
        let clock = Clock()
        let folder = root.appendingPathComponent("cloud-notes")
        let agentID = CloudAgent(id: "agent-1", name: "notes")
        func make() -> NotesAgent { NotesAgent(folder: folder, agent: agentID, channel: channel, library: library, spellings: { words }, now: { clock.now }) }
        var agent = make()
        let first = try library.save(meeting(1), lines: lines).id
        func saved(_ id: Int64) throws -> SavedMeeting { try library.meetings().first { $0.id == id }! }

        var queued = agent.consider(try library.meetings())
        var shown = agent.progress(for: try saved(first))
        check("waits for the transcript to settle", !queued && agent.jobs.isEmpty && shown == .settling)
        clock.now += NotesAgent.settleTime + 1
        queued = agent.consider(try library.meetings())
        check("then queues one request without asking", queued && agent.jobs.count == 1 && agent.jobs[0].task == .notes)
        queued = agent.consider(try library.meetings())
        check("never two for the same meeting", !queued && agent.jobs.count == 1)

        channel.sendError = VexaError("OpenBot is not running.")
        await agent.tick()
        shown = agent.progress(for: try saved(first))
        check("OpenBot closed: waits and says why", agent.jobs[0].state == .queued && shown == .waiting("OpenBot is not running."))
        channel.sendError = nil
        await agent.tick()
        check("not retried before the wait is over", channel.sent.isEmpty)
        clock.now += 40
        await agent.tick()
        job = agent.jobs[0]
        let path = agent.requestPath(job.id)
        check("sent with the job id as message id", channel.sent.count == 1 && channel.sent[0].id == job.id && job.state == .waiting)
        check("request file and folders are private", permissions(path) == 0o600 && permissions(folder.path) == 0o700 && permissions(folder.appendingPathComponent("gist-jobs.json").path) == 0o600)
        agent = make()
        check("waiting jobs survive a restart", agent.jobs.first?.state == .waiting && manager.fileExists(atPath: path))
        await agent.tick()
        check("progress shows writing", { if case .writing = agent.progress(for: try! saved(first)) { return true }; return false }())
        channel.state = DeliveryState(status: "completed", answer: answer(job))
        await agent.tick()
        check("notes and title arrive", try library.notes(first)?.status == "draft" && saved(first).title == "Budget and Offer" && saved(first).titleSource == "agent")
        check("request file is deleted afterwards", !manager.fileExists(atPath: path))
        clock.now += 600
        queued = agent.consider(try library.meetings())
        shown = agent.progress(for: try saved(first))
        check("nothing more to do", !queued && shown == .none)

        print("never overwrite; titles for earlier meetings")
        channel.state = DeliveryState(status: "running"); channel.sent = []
        let old = try library.save(meeting(2, created: "2026-11-01T09:00:00"), lines: lines).id
        let mine = NoteSet(status: "edited", engine: "old", draftedAt: "", transcriptHash: "", summary: "My own words", items: [])
        try library.store(mine, for: old)
        _ = agent.consider(try library.meetings()); clock.now += 100; _ = agent.consider(try library.meetings())
        job = agent.jobs.last!
        check("a meeting with notes gets a title request only", job.task == .title)
        await agent.tick()
        job = agent.jobs.last!
        channel.state = DeliveryState(status: "completed", answer: answer(job, title: "Old meeting title"))
        await agent.tick()
        check("the title is added and the notes stay exactly", try saved(old).title == "Old Meeting Title" && library.notes(old) == mine)

        let named = try library.save(meeting(3), lines: lines).id
        try library.setTitle("Named by me", source: "you", for: named)
        channel.state = DeliveryState(status: "running")
        _ = agent.consider(try library.meetings()); clock.now += 100; _ = agent.consider(try library.meetings())
        await agent.tick()
        job = agent.jobs.last!
        try library.store(mine, for: named)  // written while the agent was working
        channel.state = DeliveryState(status: "completed", answer: answer(job))
        await agent.tick()
        check("a typed title and notes written meanwhile are not overwritten", try saved(named).title == "Named by me" && library.notes(named) == mine)

        print("failures")
        let flaky = try library.save(meeting(4), lines: lines).id
        channel.state = DeliveryState(status: "running"); channel.sent = []
        _ = agent.consider(try library.meetings()); clock.now += 100; _ = agent.consider(try library.meetings())
        await agent.tick()
        let firstID = agent.jobs.last!.id
        channel.state = DeliveryState(status: "completed", answer: "not json")
        await agent.tick()
        check("a bad answer is asked for once more under a new id", agent.jobs.last!.id != firstID && agent.jobs.last!.badAnswers == 1)
        await agent.tick()
        await agent.tick()
        check("a second bad answer fails", try { if case .failed = agent.progress(for: try saved(flaky)) { return true }; return false }() && library.notes(flaky) == nil)
        clock.now += 1000
        queued = agent.consider(try library.meetings()); clock.now += 100; queued = agent.consider(try library.meetings())
        check("a failure waits for Retry", !queued)
        agent = make()
        queued = agent.consider(try library.meetings()); clock.now += 100; queued = agent.consider(try library.meetings())
        check("also after a restart", !queued && agent.jobs.filter { $0.state == .failed }.count == 1)
        channel.state = DeliveryState(status: "running"); channel.sent = []
        agent.retry(try saved(flaky))
        await agent.tick()
        check("Retry sends at once", channel.sent.count == 1 && agent.jobs.last!.state == .waiting)
        channel.state = DeliveryState(status: "failed", error: "pretend")
        await agent.tick()
        check("a failed turn is reported", { if case .failed(let why) = agent.progress(for: try! saved(flaky)) { return why.contains("pretend") }; return false }())
        agent.retry(try saved(flaky)); channel.state = DeliveryState(status: "running")
        await agent.tick()
        clock.now += NotesAgent.answerTimeout + 1
        await agent.tick()
        check("gives up after 20 minutes without an answer", { if case .failed = agent.progress(for: try! saved(flaky)) { return true }; return false }())
        channel.sendError = CloudRefusal(message: "Local scripts is off.")
        agent.retry(try saved(flaky))
        await agent.tick()
        check("a refusal is not retried", agent.jobs.last!.state == .failed && agent.jobs.last!.attempts == 1)
        channel.sendError = VexaError("down")
        agent.retry(try saved(flaky))
        for _ in 0..<90 { await agent.tick(); clock.now += 601 }
        check("unreachable OpenBot is given up after 12 hours", agent.jobs.last!.state == .failed && agent.jobs.last!.attempts > 5)
        channel.sendError = nil

        channel.state = DeliveryState(status: "running"); channel.sent = []
        agent.retry(try saved(flaky))
        let two = try library.save(meeting(5), lines: lines).id
        _ = agent.consider(try library.meetings()); clock.now += 100; _ = agent.consider(try library.meetings())
        await agent.tick(); await agent.tick()
        check("one request at a time", channel.sent.count == 1 && agent.jobs.filter { $0.state == .queued }.count == 1)
        check("the second says it is waiting its turn", agent.progress(for: try saved(two)) == .waiting("after the meeting before this one"))
        let gone = try saved(flaky)
        job = agent.jobs.first { $0.meeting == gone.identity && $0.isActive }!
        agent.forget(gone.identity); try library.delete(gone)
        channel.state = DeliveryState(status: "completed", answer: answer(job))
        await agent.tick()
        check("a deleted meeting's answer goes nowhere", try library.meetings().allSatisfy { $0.identity != gone.identity })
        try "broken".write(to: folder.appendingPathComponent("gist-jobs.json"), atomically: true, encoding: .utf8)
        agent = make()
        queued = agent.consider(try library.meetings()); clock.now += 100; queued = agent.consider(try library.meetings())
        check("unreadable records pause sending", !agent.problem.isEmpty && !queued)

        print("keeping meetings")
        let appHome = home.appendingPathComponent("store-test")
        try? manager.removeItem(at: appHome)
        try manager.createDirectory(at: appHome.appendingPathComponent("keys"), withIntermediateDirectories: true)
        try? manager.copyItem(at: home.appendingPathComponent("keys/read.key"), to: appHome.appendingPathComponent("keys/read.key"))
        try? "up".write(to: home.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
        var local = config
        local.home = appHome
        channel.sent = []; channel.state = DeliveryState(status: "running")
        let store = GistStore(config: local, channel: channel, now: { clock.now })
        await store.sync(up: true)
        let count = try store.library!.meetings().count
        check("every meeting with text is kept without asking", count >= 1 && store.rows.count >= count && store.selection != nil && !store.lines.isEmpty)
        check("nothing is sent before it has settled", channel.sent.isEmpty)
        clock.now += NotesAgent.settleTime + 20
        await store.sync(up: true)
        check("finished meetings are sent once settled", channel.sent.count == 1)
        let target = store.rows.last!
        store.delete(target.id)
        await store.sync(up: true)
        check("a deleted meeting does not come back", !store.rows.contains { $0.id == target.id } && store.rows.count >= count - 1)
        store.saveWords([DictionaryEntry(word: "Nghiem")])
        check("dictionary saved from the app", try WordList.load(local.dictionary).map(\.word) == ["Nghiem"])
        let pending = GistStore(config: local, channel: channel, now: { clock.now })
        let pendingMeetings = try? await VexaClient(config: local).meetings()
        if let added = pendingMeetings?.first {
            pending.focus(live: added)
            await pending.sync(up: true)
            check("the meeting just added is opened when it appears", pending.selection != nil
                  && pending.rows.first(where: { $0.id == pending.selection })?.live?.id == added.id && pending.tab == .notes)
        } else { print("      focus seed ids:", pendingMeetings?.map { $0.id } ?? [-1]); check("a meeting to focus after adding gist", false) }
        let hits = GistStore(config: local, channel: channel)
        hits.query = "pretend transcript"
        check("search from the app", !hits.hits.isEmpty || hits.rows.isEmpty)
        if let entry = store.rows.first(where: { $0.saved != nil }) {
            store.select(entry.id)
            try store.library!.store(NoteSet(engine: "t", draftedAt: "", transcriptHash: "", summary: "First", items: [NoteItem(kind: .decision, text: "A")]), for: entry.saved!.id)
            store.reload()
            let added = store.addItem(.decision, after: store.notes!.items[0].id)
            store.setText(added, \.text, "B")
            store.edit { $0.summary = "Changed" }
            let kept = try store.library!.notes(entry.saved!.id)!
            check("edits are saved at once and marked as yours", kept.summary == "Changed" && kept.items.map(\.text) == ["A", "B"] && kept.status == "edited")
            check("removing a point returns the one before", store.removeItem(added) == kept.items[0].id)
            store.rename("My title")
            check("renaming is kept as yours", try store.library!.meetings().first { $0.id == entry.saved!.id }?.titleSource == "you")
            store.rename("")
            check("an emptied title goes back to automatic", try store.library!.meetings().first { $0.id == entry.saved!.id }?.titleSource == "")
        } else { check("a meeting to edit", false) }

        print("OpenBot calls")
        let apiFolder = home.appendingPathComponent("openbot")
        let client = OpenBotClient(folder: apiFolder)
        let pretend = CloudAgent(id: "agent-pretend-notes", name: "pretend-notes")
        let delivery = try await client.send(agent: pretend, text: "hello", messageID: "gist-1")
        let repeated = try await client.send(agent: pretend, text: "hello", messageID: "gist-1")
        check("a repeated message id is one delivery", delivery == repeated)
        let running = try await client.delivery(agent: pretend, id: delivery)
        try "the answer".write(to: home.appendingPathComponent("openbot-answers/gist-1"), atomically: true, encoding: .utf8)
        let done = try await client.delivery(agent: pretend, id: delivery)
        check("reads running, then the answer", running.status == "running" && done.status == "completed" && done.answer == "the answer")
        try "".write(to: home.appendingPathComponent("openbot-off"), atomically: true, encoding: .utf8)
        do { _ = try await client.send(agent: pretend, text: "x", messageID: "gist-2"); check("Local scripts off", false) }
        catch { check("explains that Local scripts is off", error is CloudRefusal && error.localizedDescription.contains("Local scripts")) }
        try manager.removeItem(at: home.appendingPathComponent("openbot-off"))
        check("odd identifiers are not put into addresses", (try? await client.delivery(agent: CloudAgent(id: "../x", name: ""), id: "d")) == nil)
        try manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: apiFolder.appendingPathComponent("token").path)
        check("refuses an access file readable by others", (try? await client.send(agent: pretend, text: "x", messageID: "gist-3")) == nil)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: apiFolder.appendingPathComponent("token").path)
        let url = try String(contentsOf: apiFolder.appendingPathComponent("url"), encoding: .utf8)
        try "http://example.com".write(to: apiFolder.appendingPathComponent("url"), atomically: false, encoding: .utf8)
        do { _ = try await client.send(agent: pretend, text: "x", messageID: "gist-4"); check("only this Mac", false) }
        catch { check("never calls another host", error is CloudRefusal) }
        try url.write(to: apiFolder.appendingPathComponent("url"), atomically: false, encoding: .utf8)
        do { _ = try await OpenBotClient(folder: home.appendingPathComponent("nowhere")).send(agent: pretend, text: "x", messageID: "gist-5"); check("OpenBot off", false) }
        catch { check("says when OpenBot is off", error.localizedDescription.contains("not running")) }
    } catch { check("agent tests: \(error)", false) }
}
