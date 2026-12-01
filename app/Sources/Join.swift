// What "Add" does, apart from the sheet: make sure the chosen speech engine is the one running, then send
// the bot. No views here, so it can be tested against the pretend services.
import Foundation

extension Engine {
    /// The name wherever an engine is chosen, with what it is for.
    var label: String {
        switch self {
        case .vaani: return "Vaani (best for Hindi & Hinglish)"
        case .turbo: return "Whisper turbo (best for German)"
        case .apex: return "Apex (Hindi & Hinglish, experimental)"
        case .small: return "Whisper small (backup, less accurate)"
        }
    }
    /// Which language to pick; only the Hindi/Hinglish models need saying.
    var languageHint: String? {
        self == .vaani || self == .apex ? "Hinglish? Choose English. Mostly Hindi? Choose Detect." : nil
    }
}

/// Why the model cannot be changed now, if it cannot: switching restarts transcription.
func modelLock(_ snapshot: Snapshot) -> String? {
    if !snapshot.bots.isEmpty { return "Model is locked while gist is in a meeting." }
    if snapshot.isUp && !snapshot.botsKnown { return "Model is locked: cannot check for a meeting." }
    return nil
}

/// The model the sheet shows and Add uses: the saved choice until another is picked; during a meeting,
/// the one that is running.
func sheetModel(picked: Engine?, snapshot: Snapshot, preferred: String) -> Engine {
    let saved = Engine(rawValue: preferred) ?? .small
    if modelLock(snapshot) != nil {
        if case .running(let running) = snapshot.state { return running }
        return saved
    }
    return picked ?? saved
}

struct JoinSteps {
    var snapshot: @MainActor () async -> Snapshot
    var control: @MainActor ([String]) async throws -> ScriptResult   // the control script; throws if it fails
    var send: @MainActor (_ language: String?) async throws -> Void
    var status: @MainActor (String) -> Void
    var cancelled: @MainActor () -> Bool
    var committed: @MainActor () -> Void   // from here Cancel can no longer stop the bot
}

/// Returns true once the bot is sent, false if cancelled (a model changed on the way is changed back).
/// The bot is only sent when the chosen model is confirmed to be running.
@MainActor
func runJoin(model: Engine, language: String, languageChosen: Bool, steps: JoinSteps) async throws -> Bool {
    let notSwitched = GistError("Model did not switch, so gist was not sent.")
    var previous: String?   // the saved model before this run changed it
    func putBack() async {
        guard let previous else { return }
        steps.status("Switching back…")
        _ = try? await steps.control(["engine", previous])
    }
    var now = await steps.snapshot()
    do {
        if steps.cancelled() { return false }
        if modelLock(now) != nil {
            if now.state != .running(model) { throw GistError("gist is in a meeting, so the model cannot change.") }
        } else if model.rawValue != now.preferred || (now.isUp && now.state != .running(model)) {
            steps.status("Switching model…")
            if model.rawValue != now.preferred { previous = now.preferred }
            let result: ScriptResult
            do { result = try await steps.control(["engine", model.rawValue]) } catch { throw notSwitched }
            if result.usedFallback && model != .small { throw notSwitched }
        }
        if steps.cancelled() { await putBack(); return false }

        // transcription must run, with recording and the debug audio copy confirmed off
        let switching = previous != nil
        now = await steps.snapshot()
        if now.isUp {
            _ = try await steps.control(["privacy"])
        } else {
            steps.status(switching ? "Switching model…" : "Getting ready…")
            let result = try await steps.control(["start"])
            if result.usedFallback && model != .small { throw notSwitched }
        }
        now = await steps.snapshot()
        if now.state == .noSpeech { throw GistError("Speech recognition is not running, so gist was not sent.") }
        if !now.isUp { throw GistError("Transcription is not ready, so gist was not sent.") }
        if now.state != .running(model) { throw notSwitched }

        if steps.cancelled() { await putBack(); return false }
        steps.committed()
        steps.status("Adding gist…")
        try await steps.send(joinLanguage(selected: language, chosenByUser: languageChosen, running: model))
        return true
    } catch {
        if steps.cancelled() { await putBack(); return false }
        throw error
    }
}
