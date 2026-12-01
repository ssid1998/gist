// What the main window shows and does: meetings are copied from Vexa as they happen, notes arrive by
// themselves, and edits are saved at once. No views here, so it can be tested on its own.
import Combine
import Foundation

struct MeetingEntry: Identifiable, Equatable {
    var saved: SavedMeeting?
    var live: Meeting?
    var id: String { saved?.identity ?? live!.identity }
    var isActive: Bool { live?.isActive ?? false }
    var platform: String { saved?.platformName ?? live?.platformName ?? "Meeting" }
    var start: Date? { saved.flatMap { parseTime($0.started ?? $0.created) } ?? live?.date }
    var end: Date? { isActive ? nil : parseTime(saved?.ended ?? live?.endTime) }

    /// The short title, or something sensible until one arrives.
    func shortTitle(speakers: [String]? = nil, timeZone: TimeZone = .current) -> String {
        if let title = saved?.title, !title.isEmpty { return title }
        let names = (speakers ?? saved?.speakers ?? []).filter { !GistText.isPlaceholder($0) }
        if !names.isEmpty {
            let first = names.prefix(2).map { $0.split(separator: " ").first.map(String.init) ?? $0 }
            if names.count > 2 { return "Meeting with " + first.joined(separator: ", ") + " and Others" }
            return "Meeting with " + first.joined(separator: " and ")
        }
        if isActive { return "Meeting in Progress" }
        guard let start else { return "Meeting" }
        return "Meeting at " + GistText.clock(start, timeZone: timeZone)
    }

    /// "MS Teams • 30 Nov 2026", the line under the title.
    func platformAndDay(timeZone: TimeZone = .current) -> String {
        [platform, start.map { GistText.day($0, timeZone: timeZone) }].compactMap { $0 }.joined(separator: " • ")
    }
}

enum GistText {
    static func isPlaceholder(_ speaker: String) -> Bool { speaker == "Unknown speaker" || speaker == "gist notetaker" || speaker == VexaClient.botName }
    private static func format(_ date: Date, _ pattern: String, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
    static func day(_ date: Date, timeZone: TimeZone = .current) -> String { format(date, "d MMM yyyy", timeZone) }
    static func clock(_ date: Date, timeZone: TimeZone = .current) -> String { format(date, "HH:mm", timeZone) }
    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h" + (minutes % 60 == 0 ? "" : " \(minutes % 60) min")
    }
    /// "15:35 – 15:42 • 7 min", with whatever is known.
    static func times(start: Date?, end: Date?, active: Bool, timeZone: TimeZone = .current) -> String {
        guard let start else { return "" }
        if active { return "Started \(clock(start, timeZone: timeZone)) • in progress" }
        guard let end, end >= start else { return "Started \(clock(start, timeZone: timeZone)) • end time unknown" }
        return "\(clock(start, timeZone: timeZone)) – \(clock(end, timeZone: timeZone)) • \(duration(end.timeIntervalSince(start)))"
    }
}

/// The notes page and transcript as Markdown.
func notesMarkdown(_ entry: MeetingEntry, notes: NoteSet, speakers: [String]) -> String {
    // the same order as the page header; blank lines keep each on its own line
    var out = ["# " + entry.shortTitle(speakers: speakers), "", entry.platformAndDay()]
    let people = speakers.filter { !GistText.isPlaceholder($0) }
    if !people.isEmpty { out += ["", "Attendees: " + people.joined(separator: ", ")] }
    let times = GistText.times(start: entry.start, end: entry.end, active: entry.isActive)
    if !times.isEmpty { out += ["", times] }
    let questions = notes.items.filter { $0.kind == .question && !$0.text.isEmpty }
    out += ["", "## Summary", notes.summary]
    if !questions.isEmpty { out += ["", "Still open:"] + questions.map { "- " + $0.text } }
    for kind in [ItemKind.decision, .action, .suggestion] {
        let list = notes.items.filter { $0.kind == kind && !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        if list.isEmpty { continue }
        out += ["", "## " + kind.heading + (kind == .suggestion ? " (ideas from the notes model, not said in the meeting)" : "")]
        out += list.map { item in
            let detail = [item.owner, item.due].filter { !$0.isEmpty }.joined(separator: ", ")
            return "- " + item.text.replacingOccurrences(of: "\n", with: " ") + (detail.isEmpty ? "" : " (\(detail))")
        }
    }
    return out.joined(separator: "\n") + "\n"
}

enum PageTab: String, CaseIterable { case notes = "Notes", transcript = "Transcript" }

@MainActor
final class GistStore: ObservableObject {
    static let finishedSettle: TimeInterval = 150  // stop re-reading an ended meeting after this long without change

    @Published var rows: [MeetingEntry] = []
    @Published var selection: String?
    @Published var lines: [SavedLine] = []
    @Published var notes: NoteSet?
    @Published var tab = PageTab.notes
    @Published var highlight: Int?
    @Published var query = "" { didSet { if query != oldValue { runSearch() } } }
    @Published var hits: [SearchHit] = []
    @Published var progress = NotesProgress.none
    @Published var problem = ""
    @Published var words: [DictionaryEntry] = []

    let config: AppConfig
    let client: VexaClient
    private(set) var library: MeetingLibrary?
    private(set) var agent: NotesAgent?
    private let now: () -> Date
    private var live: [Meeting] = []
    private var watched: [String: (hash: String, since: Date, fetched: Date)] = [:]
    private var syncing = false
    private var pendingFocus: String?

    init(config: AppConfig, client: VexaClient? = nil, channel: AgentChannel? = nil, now: @escaping () -> Date = { Date() }) {
        self.config = config
        self.client = client ?? VexaClient(config: config)
        self.now = now
        do {
            let library = try MeetingLibrary(folder: config.home.appendingPathComponent("library"))
            self.library = library
            if let issue = config.notesAgentIssue {
                problem = issue
                agent = nil
            } else if config.notesAgent.id.isEmpty {
                problem = "Notes are off: no OpenBot notes agent is configured. Run install.sh again and give the agent id."
                agent = nil
            } else {
                agent = NotesAgent(folder: config.home.appendingPathComponent("cloud-notes"), agent: config.notesAgent,
                                   channel: channel ?? OpenBotClient(folder: config.openbot), library: library,
                                   spellings: { [dictionary = config.dictionary] in (try? WordList.load(dictionary)) ?? [] }, now: now)
            }
        } catch { problem = error.localizedDescription }
        loadWords()
        reload()
    }

    var entry: MeetingEntry? { rows.first { $0.id == selection } }
    var speakers: [String] {
        var seen = Set<String>()
        return lines.map(\.speaker).filter { !GistText.isPlaceholder($0) && seen.insert($0).inserted }
    }

    // MARK: keeping meetings

    /// Copies new and changing transcripts from Vexa, then lets the notes agent do its part.
    /// `up` is nil while it is unknown whether Vexa runs.
    func sync(up: Bool?) async {
        if syncing { return }
        syncing = true
        defer { syncing = false }
        guard let library, let agent else { return }
        var known = up == false
        if up == true {
            do {
                live = try await client.meetings()
                known = true
                let deleted = try library.deletedMeetings()
                for meeting in live where !deleted.contains(meeting.identity) {
                    let seen = watched[meeting.identity]
                    if !meeting.isActive, let seen {
                        if now().timeIntervalSince(seen.since) >= GistStore.finishedSettle { continue }
                        if now().timeIntervalSince(seen.fetched) < 15 { continue }
                    }
                    guard let segments = try? await client.transcript(meetingID: meeting.id) else { continue }
                    let fresh = libraryLines(segments)
                    let hash = transcriptFingerprint(fresh)
                    watched[meeting.identity] = (hash, seen?.hash == hash ? seen!.since : now(), now())
                    // Deleted while the transcript was on its way?
                    let gone = try library.deletedMeetings().contains(meeting.identity)
                    if !fresh.isEmpty && !gone {
                        _ = try? library.save(meeting, lines: fresh)
                    }
                }
            } catch { known = false }
        } else if up == false {
            live = []
        }
        if known {
            let active = Set(live.filter(\.isActive).map(\.identity))
            agent.consider(((try? library.meetings()) ?? []).filter { !active.contains($0.identity) })
        }
        await agent.tick()
        reload()
    }

    /// Rebuilds the list and the open page from the store.
    func reload() {
        guard let library else { return }
        let saved = (try? library.meetings()) ?? []
        let deleted = (try? library.deletedMeetings()) ?? []
        var byIdentity = Dictionary(saved.map { ($0.identity, MeetingEntry(saved: $0)) }, uniquingKeysWith: { a, _ in a })
        for meeting in live where !deleted.contains(meeting.identity) {
            if byIdentity[meeting.identity] != nil {
                byIdentity[meeting.identity]!.live = meeting
            } else if meeting.isActive || (meeting.date.map { now().timeIntervalSince($0) < 12 * 3600 } ?? false) {
                byIdentity[meeting.identity] = MeetingEntry(live: meeting)
            }
        }
        // a meeting in progress leads, then newest first
        let sorted = byIdentity.values.sorted {
            ($0.isActive ? 1 : 0, $0.start ?? .distantPast, $0.id) > ($1.isActive ? 1 : 0, $1.start ?? .distantPast, $1.id)
        }
        if sorted != rows { rows = sorted }
        if let pending = pendingFocus,
           let row = rows.first(where: { $0.live?.identity == pending || $0.id == pending }) {
            pendingFocus = nil
            tab = .notes
            select(row.id)
            return
        }
        if selection == nil || !rows.contains(where: { $0.id == selection }) {
            select(rows.first?.id)
        } else {
            loadPage()
        }
    }

    /// Opens the meeting that was just added as soon as it appears in the list.
    func focus(live meeting: Meeting) {
        pendingFocus = meeting.identity
        focusPending()
    }

    private func focusPending() {
        guard let pending = pendingFocus,
              let row = rows.first(where: { $0.live?.identity == pending || $0.id == pending }) else { return }
        pendingFocus = nil
        tab = .notes
        select(row.id)
    }

    func select(_ id: String?) {
        if id != selection { highlight = nil }
        selection = id
        notes = nil
        lines = []
        loadPage()
    }

    private func loadPage() {
        guard let library, let meeting = entry?.saved else {
            if !lines.isEmpty { lines = [] }
            if notes != nil { notes = nil }
            if progress != .none { progress = .none }
            return
        }
        let fresh = (try? library.lines(meeting.id)) ?? []
        if fresh != lines { lines = fresh }
        let stored = try? library.notes(meeting.id)
        if stored != notes { notes = stored }
        let state = entry!.isActive ? .none : agent?.progress(for: meeting) ?? .none
        if state != progress { progress = state }
    }

    // MARK: editing the page

    /// Applies a change to the open notes page and saves it at once.
    func edit(_ change: (inout NoteSet) -> Void) {
        guard let library, let meeting = entry?.saved, var page = notes else { return }
        let before = page
        change(&page)
        if page == before { return }
        page.status = "edited"
        page.reviewedAt = nil
        notes = page
        do { try library.store(page, for: meeting.id) } catch { problem = error.localizedDescription }
    }

    func setText(_ item: String, _ field: WritableKeyPath<NoteItem, String>, _ value: String) {
        edit { page in
            if let index = page.items.firstIndex(where: { $0.id == item }) { page.items[index][keyPath: field] = value }
        }
    }

    /// Adds an empty point after another one (or at the end of its section) and returns its id.
    @discardableResult
    func addItem(_ kind: ItemKind, after: String? = nil) -> String {
        let item = NoteItem(kind: kind, text: "", origin: "you")
        edit { page in
            if let after, let index = page.items.firstIndex(where: { $0.id == after }) { page.items.insert(item, at: index + 1) }
            else { page.items.append(item) }
        }
        return item.id
    }

    /// Removes a point and returns the one before it in the same section.
    @discardableResult
    func removeItem(_ id: String) -> String? {
        guard let page = notes, let item = page.items.first(where: { $0.id == id }) else { return nil }
        let section = page.items.filter { $0.kind == item.kind }
        let before = section.firstIndex { $0.id == id }.flatMap { $0 > 0 ? section[$0 - 1].id : nil }
        edit { $0.items.removeAll { $0.id == id } }
        return before
    }

    func rename(_ title: String) {
        guard let library, let meeting = entry?.saved else { return }
        let clean = cleanTitle(title)
        if clean == meeting.title { return }
        // An emptied title goes back to the automatic one.
        do { try library.setTitle(clean, source: clean.isEmpty ? "" : "you", for: meeting.id) } catch { problem = error.localizedDescription }
        reload()
    }

    func retryNotes() {
        guard let meeting = entry?.saved else { return }
        agent?.retry(meeting)
        loadPage()
        Task { await agent?.tick(); reload() }
    }

    /// Removes a meeting from gist. Vexa's own database keeps its copy; gist will not copy it again.
    func delete(_ id: String) {
        guard let library, let target = rows.first(where: { $0.id == id }), !target.isActive else { return }
        do {
            if let saved = target.saved { try library.delete(saved) } else { try library.markDeleted(id) }
            agent?.forget(id)
        } catch { problem = error.localizedDescription }
        if selection == id { selection = nil }
        reload()
        runSearch()
    }

    // MARK: search

    func runSearch() {
        hits = (try? library?.search(query)) ?? []
    }

    func open(_ hit: SearchHit) {
        guard let target = rows.first(where: { $0.saved?.id == hit.meetingID }) else { return }
        select(target.id)
        if hit.isNote { tab = .notes } else { tab = .transcript; highlight = hit.lineNumber }
    }

    func show(line key: String) {
        guard let line = lines.first(where: { $0.key == key }) else { return }
        tab = .transcript
        highlight = line.number
    }

    // MARK: export

    var transcriptText: String {
        formatTranscript(lines.map { Segment(start: $0.start, absoluteStart: $0.absoluteStart, speaker: $0.speaker, text: $0.text) })
    }
    var markdown: String? {
        guard let entry, let notes else { return nil }
        return notesMarkdown(entry, notes: notes, speakers: speakers)
    }

    // MARK: dictionary

    func loadWords() {
        do { words = try WordList.load(config.dictionary) } catch { problem = "The dictionary file could not be read. \(error.localizedDescription)" }
    }

    func saveWords(_ entries: [DictionaryEntry]) {
        do {
            try WordList.save(entries, to: config.dictionary)
            words = WordList.cleaned(entries)
        } catch { problem = error.localizedDescription }
    }
}
