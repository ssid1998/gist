// Logic tests against the pretend gist. Run with Tests/run.sh.
import Foundation

var failures = 0
func check(_ label: String, _ ok: Bool) {
    print((ok ? "  ✓ " : "  ✗ ") + label)
    if !ok { failures += 1 }
}

func requests(_ path: String) -> [[String: Any]] {
    let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    return text.split(separator: "\n").compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
}

func accepted(_ link: String) -> Bool { if case .success = checkMeetingLink(link) { return true }; return false }

@main
struct Tests {
    static func main() async {
        let env = ProcessInfo.processInfo.environment
        let home = URL(fileURLWithPath: env["T_HOME"]!)
        let log = env["T_LOG"]!
        let base = "http://127.0.0.1:" + env["T_PORT"]!
        let config = AppConfig(home: home, api: URL(string: base)!, sttSmall: URL(string: base + "/small")!,
                               sttTurbo: URL(string: base + "/turbo")!, sttVaani: URL(string: base + "/vaani")!,
                               sttApex: URL(string: base + "/apex")!,
                               openbot: home.appendingPathComponent("no-openbot"),
                               notesAgent: CloudAgent(id: "agent-pretend-notes", name: "pretend-notes"), web: URL(string: "http://127.0.0.1:1")!,
                               guide: home, docker: home.appendingPathComponent("docker").path)
        let client = GistClient(config: config)

        print("notes agent setting")
        var notes = config
        notes.notesAgent = CloudAgent(id: "agent-built-in", name: "gist")
        let notesFile = home.appendingPathComponent("notes-agent")
        try? FileManager.default.removeItem(at: notesFile)
        AppConfig.resolveNotesAgent(&notes, environment: [:])
        check("no file keeps the built-in agent", notes.notesAgent.id == "agent-built-in" && notes.notesAgentIssue == nil)
        try? Data("{\"id\":\"agent-new\",\"name\":\"gist\"}".utf8).write(to: notesFile)
        AppConfig.resolveNotesAgent(&notes, environment: [:])
        check("the file selects the agent", notes.notesAgent.id == "agent-new" && notes.notesAgentIssue == nil)
        try? Data("{\"id\":\"\",\"name\":\"gist\"}".utf8).write(to: notesFile)
        AppConfig.resolveNotesAgent(&notes, environment: [:])
        check("an empty id disables notes with a reason", notes.notesAgent.id.isEmpty && (notes.notesAgentIssue?.contains("no agent id") ?? false))
        try? Data("not json".utf8).write(to: notesFile)
        AppConfig.resolveNotesAgent(&notes, environment: [:])
        check("an unreadable file disables notes with a reason", notes.notesAgent.id.isEmpty && notes.notesAgentIssue != nil)
        try? FileManager.default.removeItem(at: notesFile)
        AppConfig.resolveNotesAgent(&notes, environment: ["GIST_NOTES_AGENT": "agent-env"])
        check("the environment override wins", notes.notesAgent.id == "agent-env")

        print("meeting links")
        for link in ["https://meet.google.com/abc-defg-hij", "meet.google.com/abc-defg-hij",
                     "https://teams.microsoft.com/l/meetup-join/19%3ameeting_x%40thread.v2/0?context=%7b%7d",
                     "https://teams.live.com/meet/123456?p=abc", "https://us05web.zoom.us/j/12345678901?pwd=x",
                     "https://meet.jit.si/SomeRoom"] {
            check("accepts \(link.prefix(50))", accepted(link))
        }
        for link in ["", "http://meet.google.com/abc", "https://meet.google.com.evil.example/abc",
                     "https://evil.example/meet.google.com", "https://user@meet.google.com/abc",
                     "https://meet.google.com:8443/abc", "https://meet.google.com/", "https://127.0.0.1/abc",
                     "join https://meet.google.com/abc", "file:///etc/hosts", "https://notzoom.us/j/1"] {
            check("refuses '\(link)'", !accepted(link))
        }

        print("meeting outline state")
        func bot(_ status: String) -> Meeting { Meeting(json: ["id": 99, "platform": "teams", "native_meeting_id": "test", "status": status])! }
        check("idle and joining are static", !isInMeeting([]) && !isInMeeting([bot("joining")]) && !isInMeeting([bot("awaiting_admission")]))
        check("active meeting moves; ending stops", isInMeeting([bot("active")]) && !isInMeeting([bot("stopping")]) && !isInMeeting([bot("completed")]))
        check("any admitted bot keeps the outline moving", isInMeeting([bot("joining"), bot("active")]))
        check("Reduce Motion keeps active outline static", !animateMeetingOutline([bot("active")], reduceMotion: true) && animateMeetingOutline([bot("active")], reduceMotion: false))

        check("label changes during a meeting and restores after", sidebarMeetingButtonLabel([bot("active")]) == "gist is taking notes" && sidebarMeetingButtonLabel([bot("completed")]) == "Add gist to a meeting" && sidebarMeetingButtonLabel([]) == "Add gist to a meeting")

        check("beam is capped at 100 pt and a third of the path", beamLength(perimeter: 500) == 100 && abs(beamLength(perimeter: 240) - 80) < 0.0001 && beamLength(perimeter: 0) == 0)
        let pattern = beamDashPattern(perimeter: 500, length: 100)
        check("beam and gap complete exactly one perimeter", pattern == [100, 400] && abs(pattern[0] + pattern[1] - 500) < 0.0001)
        check("an oversized beam is clamped to the path", beamDashPattern(perimeter: 80, length: 200) == [80, 0])
        check("one cycle takes eight seconds", beamCycleSeconds == 8)

        print("join language")
        check("Vaani preselects English", defaultJoinLanguage(engine: .vaani) == "en" && joinLanguage(selected: "en", chosenByUser: false, running: .vaani) == "en")
        check("Apex preselects English too", defaultJoinLanguage(engine: .apex) == "en" && joinLanguage(selected: "en", chosenByUser: false, running: .apex) == "en")
        check("turbo, small or unknown stay automatic", [Engine.turbo, .small, nil].allSatisfy { defaultJoinLanguage(engine: $0) == "auto" })
        check("a fallback engine never gets Vaani's preselected English", joinLanguage(selected: "en", chosenByUser: false, running: .small) == nil)
        check("a preselection follows a switch to Vaani", joinLanguage(selected: "auto", chosenByUser: false, running: .vaani) == "en")
        check("the user's choice wins", joinLanguage(selected: "auto", chosenByUser: true, running: .vaani) == nil
              && joinLanguage(selected: "hi", chosenByUser: true, running: .vaani) == "hi" && joinLanguage(selected: "en", chosenByUser: true, running: .turbo) == "en")

        print("requests")
        let body = GistClient.joinBody(link: "https://meet.google.com/a", language: nil)
        check("join asks for no recording", body["recording_enabled"] as? Bool == false && body["transcribe_enabled"] as? Bool == true && body["language"] == nil)
        check("the bot is called gist", body["bot_name"] as? String == "gist")
        do {
            let list = try await client.meetings()
            check("lists meetings with the read key", list.count == 1 && requests(log).last?["key"] as? String == "read")
            let segments = try await client.transcript(meetingID: 1)
            check("formats transcript", formatTranscript(segments) == "[00:00] Pretend Speaker A: This is a pretend transcript line.\n[01:05] Pretend Speaker B: Das ist eine Testzeile.")
            let meeting = try await client.sendBot(link: "https://meet.google.com/new-pretend-two", language: "de")
            let sent = requests(log).last!
            let sentBody = sent["body"] as? [String: Any]
            check("sends the bot with the control key", sent["key"] as? String == "control" && sent["path"] as? String == "/bots"
                  && sentBody?["recording_enabled"] as? Bool == false && sentBody?["language"] as? String == "de")
            check("new bot shows as active", try await client.meetings().filter(\.isActive).count == 1)
            try await client.removeBot(meeting!)
            check("removes the bot", requests(log).contains { $0["method"] as? String == "DELETE" && $0["path"] as? String == "/bots/google_meet/new-pretend-two" })
            check("no active bot afterwards", try await client.meetings().filter(\.isActive).isEmpty)
        } catch { check("request flow: \(error.localizedDescription)", false) }

        do { _ = try await client.sendBot(link: "https://meet.google.com/refuse-me", language: nil); check("refusal is reported", false) }
        catch { check("refusal is reported with gist's reason", error.localizedDescription.contains("pretend refusal")) }

        do { _ = try await client.sendBot(link: "https://meet.google.com/recorded-one", language: nil); check("recording safeguard", false) }
        catch {
            check("a bot reported as recording is removed at once", error.localizedDescription.lowercased().contains("recording")
                  && requests(log).last?["method"] as? String == "DELETE" && requests(log).last?["path"] as? String == "/bots/google_meet/recorded-one")
        }

        check("bot path escapes odd ids", (try? GistClient.botPath(platform: "teams", nativeID: "19:meeting x?#@thread.v2")) == "/bots/teams/19%3Ameeting%20x%3F%23%40thread.v2")
        check("bot path refuses slashes", (try? GistClient.botPath(platform: "teams", nativeID: "../x")) == nil)
        do { _ = try await client.send(URLRequest(url: URL(string: "https://example.com")!)); check("only this Mac", false) }
        catch { check("refuses any other host", true) }
        let redirected = await client.status(of: URL(string: base + "/redirect")!)
        check("does not follow redirects", redirected.code == 302 && !requests(log).contains { $0["path"] as? String == "/stolen" })

        print("keys")
        let keyPath = home.appendingPathComponent("keys/read.key").path
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: keyPath)
        check("refuses a key readable by others", (try? client.key("read")) == nil)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: keyPath)
        check("reads a private key", (try? client.key("read")) == "read-key-test")

        print("control script and status")
        let ok = await config.script(["status"])
        check("runs the script with fixed arguments", ok.succeeded && ok.output.contains("pretend script: status"))
        let bad = await config.script(["fail"])
        check("reports script errors", !bad.succeeded && bad.problem == "ERROR: pretend failure")
        let tricky = await config.script(["x; touch /tmp/should-not-exist"])
        check("arguments are not run as shell code", tricky.output.contains("x; touch") && !FileManager.default.fileExists(atPath: "/tmp/should-not-exist"))
        check("reads engine preference", config.preferredEngine == "turbo")
        let up = await client.snapshot()
        check("status: running with turbo, web off", up.state == .running(.turbo) && !up.webOn && up.bots.isEmpty)
        try? "vaani".write(to: home.appendingPathComponent("engine"), atomically: true, encoding: .utf8)
        let vaani = await client.snapshot()
        check("status: running with Vaani", config.preferredEngine == "vaani" && vaani.state == .running(.vaani))
        try? "apex".write(to: home.appendingPathComponent("engine"), atomically: true, encoding: .utf8)
        let apex = await client.snapshot()
        check("status: running with Apex", config.preferredEngine == "apex" && apex.state == .running(.apex))
        try? "small".write(to: home.appendingPathComponent("engine"), atomically: true, encoding: .utf8)
        let neither = await client.snapshot()
        check("status: no speech service answering", neither.state == .noSpeech && config.preferredEngine == "small")
        try? "nonsense".write(to: home.appendingPathComponent("engine"), atomically: true, encoding: .utf8)
        check("an unknown engine setting means the fallback", config.preferredEngine == "small")
        try? FileManager.default.removeItem(at: home.appendingPathComponent("engine"))
        check("with no engine setting, Vaani is the default", config.preferredEngine == "vaani")
        try? "turbo".write(to: home.appendingPathComponent("engine"), atomically: true, encoding: .utf8)
        try? "down".write(to: home.appendingPathComponent("mode"), atomically: true, encoding: .utf8)
        let stopped = await client.snapshot()
        check("status: stopped", stopped.state == .stopped)
        try? "".write(to: home.appendingPathComponent("docker-off"), atomically: true, encoding: .utf8)
        let off = await client.snapshot()
        check("status: Docker off", off.state == .dockerOff)
        try? FileManager.default.removeItem(at: home.appendingPathComponent("docker-off"))
        try? "gist-lite".write(to: home.appendingPathComponent("containers"), atomically: true, encoding: .utf8)
        let notReady = await client.snapshot()
        check("status: containers up but not answering", notReady.state == .notReady)

        await libraryTests(home: home)
        dictionaryTests(home: home)
        await agentTests(home: home, base: base, config: config, log: log)
        await joinTests(home: home, config: config, log: log)

        print(failures == 0 ? "All logic tests passed." : "\(failures) test(s) FAILED.")
        exit(failures == 0 ? 0 : 1)
    }
}
