// Logic of gist: local HTTP calls to Vexa, link checks, the control script and status.
// No UI here, so it can be tested on its own.
import Foundation

struct AppConfig {
    var home: URL
    var api: URL
    var sttSmall: URL
    var sttTurbo: URL
    var sttVaani: URL
    var sttApex: URL
    var openbot: URL            // folder where OpenBot keeps the address and token of its local scripts API
    var notesAgent: CloudAgent  // the one OpenBot agent that writes notes
    var notesAgentIssue: String? = nil  // set when the agent is missing or misconfigured
    var web: URL
    var dictionary: URL { home.appendingPathComponent("dictionary.json") }
    var guide: URL
    var docker: String

    static func load() -> AppConfig {
        let user = FileManager.default.homeDirectoryForCurrentUser
        var config = AppConfig(
            home: user.appendingPathComponent("vexa-local"),
            api: URL(string: "http://127.0.0.1:8056")!,
            sttSmall: URL(string: "http://127.0.0.1:8083")!,
            sttTurbo: URL(string: "http://127.0.0.1:8084")!,
            sttVaani: URL(string: "http://127.0.0.1:8087")!,
            sttApex: URL(string: "http://127.0.0.1:8097")!,
            openbot: user.appendingPathComponent("Library/Application Support/OpenBot/automation"),
            notesAgent: CloudAgent(id: "agent-e259ce58-407f-4533-bcf9-e09a3e2e31f1", name: "gist"),
            web: URL(string: "http://localhost:3001")!,
            guide: user.appendingPathComponent("OpenBot/Shared/vexa-local/README.md"),
            docker: "/Applications/Docker.app/Contents/Resources/bin/docker")
        #if TESTHOOKS
        // Test builds only: point the app at a pretend Vexa. The normal app ignores these.
        let env = ProcessInfo.processInfo.environment
        if let value = env["VEXA_MENU_HOME"] { config.home = URL(fileURLWithPath: value) }
        if let value = env["VEXA_MENU_API"], let url = URL(string: value) { config.api = url }
        if let value = env["VEXA_MENU_STT"], let url = URL(string: value) { config.sttSmall = url }
        if let value = env["VEXA_MENU_TURBO"], let url = URL(string: value) { config.sttTurbo = url }
        if let value = env["VEXA_MENU_VAANI"], let url = URL(string: value) { config.sttVaani = url }
        if let value = env["VEXA_MENU_APEX"], let url = URL(string: value) { config.sttApex = url }
        // A test build never touches the real OpenBot unless it is pointed there on purpose.
        config.openbot = URL(fileURLWithPath: env["VEXA_MENU_OPENBOT"] ?? config.home.appendingPathComponent("no-openbot").path)
        if let value = env["VEXA_MENU_AGENT"] { config.notesAgent = CloudAgent(id: value, name: env["VEXA_MENU_AGENT_NAME"] ?? value) }
        if let value = env["VEXA_MENU_WEB"], let url = URL(string: value) { config.web = url }
        if let value = env["VEXA_MENU_DOCKER"] { config.docker = value }
        #endif
        AppConfig.resolveNotesAgent(&config)
        return config
    }
    /// Applies the install-time notes agent choice. An absent file leaves the built-in
    /// default untouched; an empty or unreadable file disables notes with a readable reason.
    static func resolveNotesAgent(_ config: inout AppConfig, environment: [String: String] = ProcessInfo.processInfo.environment) {
        let env = environment
        config.notesAgentIssue = nil
        // An absent file keeps today's behaviour; a present but empty/broken file disables
        // notes with a readable reason instead of failing later with a 404.
        if let id = env["VEXA_NOTES_AGENT"] {
            let name = env["VEXA_NOTES_AGENT_NAME"] ?? id
            if id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                config.notesAgent = CloudAgent(id: "", name: "")
                config.notesAgentIssue = "Notes are off: no OpenBot notes agent is configured. Run install.sh again and give the agent id."
            } else {
                config.notesAgent = CloudAgent(id: id, name: name)
            }
        } else {
            let file = config.home.appendingPathComponent("notes-agent")
            if FileManager.default.fileExists(atPath: file.path) {
                do {
                    let data = try Data(contentsOf: file)
                    let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                    let id = (object?["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = (object?["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if id.isEmpty {
                        config.notesAgent = CloudAgent(id: "", name: "")
                        config.notesAgentIssue = "Notes are off: the notes agent file has no agent id. Run install.sh again and give the agent id."
                    } else {
                        config.notesAgent = CloudAgent(id: id, name: name.isEmpty ? id : name)
                    }
                } catch {
                    config.notesAgent = CloudAgent(id: "", name: "")
                    config.notesAgentIssue = "The notes agent file could not be read, so notes are off. Run install.sh again. \(error.localizedDescription)"
                }
            }
        }
    }
}

struct VexaError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

struct Meeting: Identifiable, Equatable {
    let id: Int
    let platform: String
    let nativeID: String
    let status: String
    let startTime: String?
    let endTime: String?
    let createdAt: String?

    static let activeStatuses: Set<String> = [
        "requested", "joining", "awaiting_admission", "active", "needs_human_help", "stopping",
    ]
    var isActive: Bool { Meeting.activeStatuses.contains(status) }

    static func platformName(_ platform: String) -> String {
        ["google_meet": "Google Meet", "teams": "MS Teams", "zoom": "Zoom", "jitsi": "Jitsi"][platform] ?? platform
    }
    var platformName: String { Meeting.platformName(platform) }
    var statusName: String {
        ["requested": "requested", "joining": "joining", "awaiting_admission": "waiting to be admitted",
         "active": "in meeting", "needs_human_help": "needs help in the meeting", "stopping": "leaving",
         "completed": "finished", "failed": "failed"][status] ?? status
    }
    var shortID: String { nativeID.count > 22 ? String(nativeID.prefix(20)) + "…" : nativeID }
    var date: Date? { parseTime(startTime ?? createdAt) }

    init?(json: [String: Any]) {
        guard let id = (json["id"] as? NSNumber)?.intValue else { return nil }
        self.id = id
        platform = json["platform"] as? String ?? "unknown"
        nativeID = json["native_meeting_id"] as? String ?? ""
        status = json["status"] as? String ?? "unknown"
        startTime = json["start_time"] as? String
        endTime = json["end_time"] as? String
        createdAt = json["created_at"] as? String
    }
}

/// Only a confirmed admitted bot animates the meeting indicator.
func isInMeeting(_ bots: [Meeting]) -> Bool { bots.contains { $0.status == "active" } }
func animateMeetingOutline(_ bots: [Meeting], reduceMotion: Bool) -> Bool { isInMeeting(bots) && !reduceMotion }
func sidebarMeetingButtonLabel(_ bots: [Meeting]) -> String { isInMeeting(bots) ? "gist is taking notes" : "Add gist to a meeting" }

/// One perimeter in eight seconds, matching the reference BorderBeam timing.
let beamCycleSeconds: Double = 8

/// The visible beam length on a path of this perimeter: at most 100 pt and at most a third of the path.
func beamLength(perimeter: Double) -> Double {
    guard perimeter.isFinite, perimeter > 0 else { return 0 }
    return min(100, perimeter / 3)
}

/// One dash and the gap that completes the perimeter; Core Animation moves this by `lineDashPhase`.
func beamDashPattern(perimeter: Double, length: Double) -> [Double] {
    guard perimeter.isFinite, perimeter > 0 else { return [0, 0] }
    let beam = min(max(length, 0), perimeter)
    return [beam, perimeter - beam]
}

/// Vexa times are UTC, with or without a zone suffix and with any number of fraction digits.
func parseTime(_ text: String?) -> Date? {
    guard var value = text, value.count >= 19 else { return nil }
    value = value.replacingOccurrences(of: " ", with: "T")
    value = value.replacingOccurrences(of: "\\.[0-9]+", with: "", options: .regularExpression)
    let tail = value.dropFirst(19)
    if !(tail.hasSuffix("Z") || tail.contains("+") || tail.contains("-")) { value += "Z" }
    return ISO8601DateFormatter().date(from: value)
}

struct Segment: Equatable {
    let start: Double?
    let absoluteStart: String?
    let speaker: String
    let text: String
    var key = ""        // Vexa's segment id
    var language = ""
}

func formatTranscript(_ segments: [Segment], timeZone: TimeZone = .current) -> String {
    let clock = DateFormatter()
    clock.locale = Locale(identifier: "en_US_POSIX")
    clock.timeZone = timeZone
    clock.dateFormat = "HH:mm:ss"
    return segments.map { segment in
        var stamp = ""
        if let date = parseTime(segment.absoluteStart) {
            stamp = clock.string(from: date)
        } else if let seconds = segment.start, seconds >= 0, seconds < 100_000_000 {
            stamp = String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
        }
        let name = segment.speaker.isEmpty ? "Unknown speaker" : segment.speaker
        return (stamp.isEmpty ? "" : "[\(stamp)] ") + "\(name): " + segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }.joined(separator: "\n")
}

/// What the Send Bot window shows. Unless the user picked a language, Vaani gets "English": in tests
/// that gave the best Hinglish (Hindi in Devanagari, English in Latin).
/// Vaani and Apex are both aimed at Hindi/Hinglish, so they start in English; the other models detect.
func defaultJoinLanguage(engine: Engine?) -> String { engine == .vaani || engine == .apex ? "en" : "auto" }

/// The language sent with the bot (nil means detect automatically). A preselected language follows the
/// engine that is really running, so a fallback engine never gets Vaani's "English".
func joinLanguage(selected: String, chosenByUser: Bool, running: Engine?) -> String? {
    let value = chosenByUser ? selected : defaultJoinLanguage(engine: running)
    return value == "auto" ? nil : value
}

/// Accepts https links to the meeting services Vexa supports, nothing else.
func checkMeetingLink(_ input: String) -> Result<String, VexaError> {
    var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return .failure(VexaError("Paste a meeting link.")) }
    if !text.contains("://") { text = "https://" + text }
    if text.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
        return .failure(VexaError("Paste only the link, without other text."))
    }
    guard let parts = URLComponents(string: text), let host = parts.host?.lowercased(), !host.isEmpty else {
        return .failure(VexaError("This is not a valid link."))
    }
    if parts.scheme?.lowercased() != "https" { return .failure(VexaError("The link must start with https://")) }
    if parts.user != nil || parts.password != nil || parts.port != nil {
        return .failure(VexaError("This kind of link is not accepted."))
    }
    let exact = ["meet.google.com", "teams.microsoft.com", "teams.live.com", "gov.teams.microsoft.us",
                 "dod.teams.microsoft.us", "meet.jit.si"]
    let zoom = ["zoom.us", "zoomgov.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    if !(exact.contains(host) || zoom) {
        return .failure(VexaError("Use a Meet, Teams, Zoom or Jitsi link."))
    }
    if parts.path.count < 2 { return .failure(VexaError("The link has no meeting code.")) }
    return .success(text)
}

final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class VexaClient {
    let config: AppConfig
    private let session: URLSession

    init(config: AppConfig) {
        self.config = config
        let settings = URLSessionConfiguration.ephemeral
        settings.connectionProxyDictionary = [:]
        settings.httpShouldSetCookies = false
        settings.urlCache = nil
        session = URLSession(configuration: settings, delegate: NoRedirect(), delegateQueue: nil)
    }

    /// Only ever talks to this Mac.
    func send(_ request: URLRequest) async throws -> (Int, Data) {
        guard let host = request.url?.host, host == "127.0.0.1" || host == "localhost" else {
            throw VexaError("Refused: the app only connects to this Mac.")
        }
        let (data, response) = try await session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }

    func status(of url: URL, timeout: TimeInterval = 3) async -> (code: Int, body: String) {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        guard let (code, data) = try? await send(request) else { return (0, "") }
        return (code, String(decoding: data.prefix(500), as: UTF8.self))
    }

    func key(_ name: String) throws -> String {
        let path = config.home.appendingPathComponent("keys/\(name).key").path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let mode = attributes[.posixPermissions] as? NSNumber else {
            throw VexaError("A key file is missing. See the guide.")
        }
        if mode.intValue & 0o077 != 0 { throw VexaError("A key file is readable by others; set it to mode 600.") }
        let value = (try String(contentsOfFile: path, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { throw VexaError("A key file is empty.") }
        return value
    }

    private func call(_ method: String, _ pathAndQuery: String, key name: String, body: [String: Any]? = nil) async throws -> (Int, [String: Any]) {
        guard let url = URL(string: config.api.absoluteString + pathAndQuery) else { throw VexaError("Bad request address.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 60
        request.setValue(try key(name), forHTTPHeaderField: "X-API-Key")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let code: Int, data: Data
        do { (code, data) = try await send(request) } catch let error as VexaError { throw error } catch {
            throw VexaError("Transcription did not answer. Is it running?")
        }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (code, object)
    }

    private func failure(_ code: Int, _ object: [String: Any]) -> VexaError {
        var detail = object["detail"] as? String ?? ""
        if detail.isEmpty, let value = object["detail"] { detail = String(describing: value) }
        return VexaError("The meeting service answered \(code)" + (detail.isEmpty ? "." : ": " + String(detail.prefix(400))))
    }

    func meetings() async throws -> [Meeting] {
        let (code, object) = try await call("GET", "/meetings?limit=100", key: "read")
        guard code == 200, let list = object["meetings"] as? [[String: Any]] else { throw failure(code, object) }
        return list.compactMap(Meeting.init(json:))
    }

    func transcript(meetingID: Int) async throws -> [Segment] {
        let (code, object) = try await call("GET", "/transcripts/by-id/\(meetingID)", key: "read")
        guard code == 200, let list = object["segments"] as? [[String: Any]] else { throw failure(code, object) }
        return list.map {
            Segment(start: (($0["start"] ?? $0["start_time"]) as? NSNumber)?.doubleValue,
                    absoluteStart: $0["absolute_start_time"] as? String,
                    speaker: $0["speaker"] as? String ?? "",
                    text: $0["text"] as? String ?? "",
                    key: $0["segment_id"] as? String ?? "",
                    language: $0["language"] as? String ?? "")
        }
    }

    static let botName = "gist"

    static func joinBody(link: String, language: String?) -> [String: Any] {
        var body: [String: Any] = ["meeting_url": link, "recording_enabled": false, "transcribe_enabled": true, "bot_name": botName]
        if let language { body["language"] = language }
        return body
    }

    /// Sends the bot. If Vexa reports that this meeting would be recorded, removes the bot again.
    func sendBot(link: String, language: String?) async throws -> Meeting? {
        let (code, object) = try await call("POST", "/bots", key: "control", body: VexaClient.joinBody(link: link, language: language))
        guard code == 200 || code == 201 else {
            if code == 409 { throw VexaError("gist is already on its way to this meeting.") }
            throw failure(code, object)
        }
        let meeting = Meeting(json: object)
        let data = object["data"] as? [String: Any]
        if (data?["recording_enabled"] as? Bool) == true || (object["recording_enabled"] as? Bool) == true {
            if let meeting { try await removeBot(meeting) }
            throw VexaError("Recording was reported as on, so gist was removed from the meeting.")
        }
        return meeting
    }

    static func botPath(platform: String, nativeID: String) throws -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        guard !platform.isEmpty, !nativeID.isEmpty, nativeID != ".", nativeID != "..", !nativeID.contains("/"),
              let first = platform.addingPercentEncoding(withAllowedCharacters: allowed.union(CharacterSet(charactersIn: "_"))),
              let second = nativeID.addingPercentEncoding(withAllowedCharacters: allowed) else {
            throw VexaError("This meeting id cannot be used.")
        }
        return "/bots/\(first)/\(second)"
    }

    func removeBot(_ meeting: Meeting) async throws {
        let path = try VexaClient.botPath(platform: meeting.platform, nativeID: meeting.nativeID)
        let (code, object) = try await call("DELETE", path, key: "control")
        guard (200..<300).contains(code) || code == 404 else { throw failure(code, object) }
    }
}

private final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func append(_ chunk: Data) { lock.lock(); data.append(chunk); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return String(decoding: data, as: UTF8.self) }
}

struct ScriptResult {
    let code: Int32
    let output: String
    var succeeded: Bool { code == 0 }
    var problem: String {
        let lines = output.split(separator: "\n").map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let errors = lines.filter { $0.contains("ERROR") || $0.contains("turbo:") || $0.contains("vaani:") || $0.contains("✗") }
        return (errors.isEmpty ? Array(lines.suffix(4)) : errors).joined(separator: "\n").replacingOccurrences(of: "Vexa", with: "gist")
    }
    var usedFallback: Bool { output.contains("using the Whisper small fallback") }
}

/// Runs a program with fixed arguments (no shell string), collecting its output.
func runProgram(_ path: String, _ arguments: [String], timeout: TimeInterval,
                onLine: ((String) -> Void)? = nil) async -> ScriptResult {
    await withCheckedContinuation { continuation in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "PATH": "/Applications/Docker.app/Contents/Resources/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG": "en_US.UTF-8",
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        let buffer = OutputBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            buffer.append(chunk)
            if let last = String(decoding: chunk, as: UTF8.self).split(separator: "\n").last { onLine?(String(last)) }
        }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        process.terminationHandler = { finished in
            watchdog.cancel()
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: ScriptResult(code: finished.terminationStatus, output: buffer.text))
            }
        }
        do {
            try process.run()
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        } catch {
            process.terminationHandler = nil
            pipe.fileHandleForReading.readabilityHandler = nil
            continuation.resume(returning: ScriptResult(code: 127, output: "ERROR: could not start \(path)"))
        }
    }
}

extension AppConfig {
    func script(_ arguments: [String], onLine: ((String) -> Void)? = nil) async -> ScriptResult {
        await runProgram("/bin/bash", [home.appendingPathComponent("vexa.sh").path] + arguments, timeout: 900, onLine: onLine)
    }
    var preferredEngine: String {
        let value = (try? String(contentsOf: home.appendingPathComponent("engine"), encoding: .utf8)) ?? ""
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return (name.isEmpty ? .vaani : Engine(rawValue: name) ?? .small).rawValue
    }
}

enum Engine: String, CaseIterable {
    case vaani, turbo, apex, small  // Vaani is the default
    var title: String {
        switch self {
        case .turbo: return "Whisper turbo"
        case .vaani: return "Vaani"
        case .apex: return "Apex"
        case .small: return "Whisper small"
        }
    }
    var note: String {
        switch self {
        case .vaani: return "Default. Experimental. For mixed speech send gist with “English”. Not for German."
        case .turbo: return "Also good for English-only meetings."
        case .apex: return "Hindi and Hinglish specialist. Experimental. Not for German."
        case .small: return "Slow; runs inside Docker. The custom dictionary does not apply."
        }
    }
}

struct Snapshot: Equatable {
    enum State: Equatable {
        case checking, dockerOff, stopped
        case notReady            // containers run but the service does not answer
        case running(Engine)
        case noSpeech            // service answers, speech-to-text does not
    }
    var state: State = .checking
    var preferred = "small"
    var webOn = false
    var bots: [Meeting] = []
    var botsKnown = true

    var title: String {
        switch state {
        case .checking: return "Checking…"
        case .dockerOff: return "Transcription is off (Docker is closed)"
        case .stopped: return "Transcription is off"
        case .notReady: return "Transcription is not ready"
        case .running(let engine): return engine == .small ? "Ready, using the slow fallback" : "Ready to transcribe"
        case .noSpeech: return "Speech recognition is down"
        }
    }
    var isUp: Bool {
        if case .running = state { return true }
        return state == .noSpeech
    }
}

extension VexaClient {
    func snapshot() async -> Snapshot {
        var result = Snapshot()
        result.preferred = config.preferredEngine
        let health = await status(of: config.api.appendingPathComponent("health"))
        if health.code != 200 {
            let list = await runProgram(config.docker, ["ps", "--filter", "name=vexa-lite", "--format", "{{.Names}}"], timeout: 8)
            if !list.succeeded { result.state = .dockerOff }
            else if list.output.split(separator: "\n").contains("vexa-lite") { result.state = .notReady }
            else { result.state = .stopped }
            return result
        }
        let turbo = await status(of: config.sttTurbo.appendingPathComponent("health"))
        if turbo.code == 200 && turbo.body.contains("whisper-large-v3-turbo") {
            result.state = .running(.turbo)
        } else {
            let vaani = await status(of: config.sttVaani.appendingPathComponent("health"))
            if vaani.code == 200 && vaani.body.contains("vaani-2.1-flash") {
                result.state = .running(.vaani)
            } else {
                let apex = await status(of: config.sttApex.appendingPathComponent("health"))
                if apex.code == 200 && apex.body.contains("whisper-hindi2hinglish-apex") {
                    result.state = .running(.apex)
                } else {
                    let small = await status(of: config.sttSmall.appendingPathComponent("health"))
                    result.state = small.code == 200 ? .running(.small) : .noSpeech
                }
            }
        }
        result.webOn = await status(of: config.web, timeout: 2).code != 0
        if let all = try? await meetings() { result.bots = all.filter(\.isActive) } else { result.botsKnown = false }
        return result
    }
}
