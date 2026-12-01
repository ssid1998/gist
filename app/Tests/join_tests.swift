// "Add gist" against the pretend Vexa and control script: model switch, failure, fallback and cancel.
import Foundation

@MainActor
private final class Run {
    var calls: [String] = []
    var statuses: [String] = []
    var cancelAfter: String?   // pretend the user presses Cancel once this script command has run
    var cancel = false
    var committed = false
    var sent: [String?] = []
    var error = ""
}

@MainActor
func joinTests(home: URL, config: AppConfig, log: String) async {
    print("add gist: model and language")
    let client = VexaClient(config: config)
    let files = FileManager.default
    func path(_ name: String) -> URL { home.appendingPathComponent(name) }
    func put(_ name: String, _ text: String = "") { try? text.write(to: path(name), atomically: true, encoding: .utf8) }
    func clear(_ names: String...) { for name in names { try? files.removeItem(at: path(name)) } }
    func ready(_ engine: String, up: Bool = true) {
        clear("fail-engine", "fallback-engine", "fallback", "containers", "docker-off", "fail-start")
        put("engine", engine); put("mode", up ? "up" : "down"); put("switch-seconds", "0")
    }
    func add(_ model: Engine, language: String = "auto", chosen: Bool = false, cancelAfter: String? = nil, cancelled: Bool = false) async -> (Bool?, Run) {
        let run = Run()
        run.cancelAfter = cancelAfter; run.cancel = cancelled
        let steps = JoinSteps(
            snapshot: { await client.snapshot() },
            control: { arguments in
                run.calls.append(arguments.joined(separator: " "))
                let result = await config.script(arguments)
                if run.cancelAfter == arguments.first { run.cancel = true; run.cancelAfter = nil }
                if !result.succeeded { throw VexaError(result.problem) }
                return result
            },
            send: { language in
                run.sent.append(language)
                if let meeting = try await client.sendBot(link: "https://meet.google.com/pretend-join", language: language) { try await client.removeBot(meeting) }
            },
            status: { run.statuses.append($0) },
            cancelled: { run.cancel },
            committed: { run.committed = true })
        do { return (try await runJoin(model: model, language: language, languageChosen: chosen, steps: steps), run) }
        catch { run.error = error.localizedDescription; return (nil, run) }
    }
    let notSwitched = "Model did not switch, so gist was not sent."

    ready("vaani")
    var (result, run) = await add(.vaani, language: "en")
    check("same model: no switch, privacy checked, sent with Vaani's English", result == true && run.calls == ["privacy"] && run.sent == ["en"] && run.committed)

    ready("vaani")
    (result, run) = await add(.turbo, language: "auto")
    check("switch works: one status, switched, then sent", result == true && run.calls == ["engine turbo", "privacy"] && run.statuses == ["Switching model…", "Adding gist…"] && config.preferredEngine == "turbo" && run.sent == [nil])

    ready("turbo")
    (result, run) = await add(.vaani, language: "hi", chosen: true)
    check("a picked language survives a switch", result == true && run.sent == ["hi"])

    ready("vaani"); put("fail-engine")
    (result, run) = await add(.turbo)
    check("switch fails: nothing sent, saved model unchanged", result == nil && run.error == notSwitched && run.sent.isEmpty && config.preferredEngine == "vaani")

    ready("vaani"); put("fallback-engine")
    (result, run) = await add(.turbo)
    check("fallback to small: nothing sent, choice kept as in Settings", result == nil && run.error == notSwitched && run.sent.isEmpty && config.preferredEngine == "turbo")
    clear("fallback-engine")
    (result, run) = await add(.turbo)
    check("retry switches again and sends", result == true && run.calls == ["engine turbo", "privacy"] && run.sent.count == 1)

    ready("vaani")
    (result, run) = await add(.turbo, cancelAfter: "engine")
    check("cancel during the switch: nothing sent, model put back", result == false && run.sent.isEmpty && run.calls == ["engine turbo", "engine vaani"] && config.preferredEngine == "vaani" && !run.committed)

    ready("vaani"); put("fail-engine")
    (result, run) = await add(.turbo, cancelAfter: "engine")
    check("cancel during a failing switch is a cancel, not an error", result == false && run.error.isEmpty && run.sent.isEmpty && config.preferredEngine == "vaani")

    ready("vaani")
    (result, run) = await add(.turbo, cancelled: true)
    check("cancel before anything starts changes nothing", result == false && run.calls.isEmpty && config.preferredEngine == "vaani")

    ready("vaani", up: false)
    (result, run) = await add(.turbo)
    check("transcription off: choice saved, started, sent", result == true && run.calls == ["engine turbo", "start"] && config.preferredEngine == "turbo" && run.sent.count == 1)

    ready("vaani", up: false); put("fallback-engine")
    (result, run) = await add(.vaani, language: "en")
    check("start falls back to small: nothing sent", result == nil && run.error == notSwitched && run.sent.isEmpty)

    ready("small"); put("fallback")
    (result, run) = await add(.small)
    check("small picked on purpose is sent", result == true && run.calls == ["privacy"] && run.sent == [nil])

    ready("vaani")
    let busy = try? await client.sendBot(link: "https://meet.google.com/pretend-busy", language: nil)
    let during = await client.snapshot()
    check("a meeting locks the model to the running one", modelLock(during) != nil && sheetModel(picked: .turbo, snapshot: during, preferred: "vaani") == .vaani)
    (result, run) = await add(.turbo)
    check("never switches during a meeting", result == nil && run.calls.isEmpty && run.sent.isEmpty && config.preferredEngine == "vaani")
    (result, run) = await add(.vaani)
    check("a second bot uses the running model without a switch", result == true && run.calls == ["privacy"])
    if let busy { try? await client.removeBot(busy) }

    let idle = await client.snapshot()
    check("the saved model is preselected until another is picked", modelLock(idle) == nil && sheetModel(picked: nil, snapshot: idle, preferred: "vaani") == .vaani
          && sheetModel(picked: .turbo, snapshot: idle, preferred: "vaani") == .turbo)
    check("only Vaani and Apex have a language hint", Engine.vaani.languageHint == "Hinglish? Choose English. Mostly Hindi? Choose Detect." && Engine.apex.languageHint == Engine.vaani.languageHint && Engine.turbo.languageHint == nil && Engine.small.languageHint == nil)
    check("every model says what it is for", Engine.allCases.map(\.label) == ["Vaani (best for Hindi & Hinglish)", "Whisper turbo (best for German)", "Apex (Hindi & Hinglish, experimental)", "Whisper small (backup, less accurate)"])
    ready("turbo"); clear("switch-seconds")
}
