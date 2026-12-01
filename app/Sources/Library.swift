// gist's own store: meetings, transcripts, notes and search, in one SQLite file readable only by this
// user. It never writes to the local engine. The file and its original tables are the ones version 1 of the app made;
// newer facts live in extra tables, so nothing old is rewritten.
import CryptoKit
import Foundation
import SQLite3

struct SavedMeeting: Identifiable, Equatable {
    let id: Int64                // library id
    let gistID: Int
    let platform: String
    let nativeID: String
    let created: String
    let started: String?
    let savedAt: String
    let lineCount: Int
    let notesStatus: String?     // nil, "draft", "edited" or (from the old app) "reviewed"
    var title = ""               // short title, empty until the notes agent or the user gives one
    var titleSource = ""         // "agent" or "you"
    var ended: String?
    var speakers: [String] = []  // people who spoke, in order of first appearance

    var platformName: String { Meeting.platformName(platform) }
    var date: Date? { parseTime(started ?? created) }
}

struct SavedLine: Identifiable, Equatable {
    let number: Int              // 1-based position, shown as L1, L2 …
    let key: String              // gist's segment id: what notes refer to
    let speaker: String
    let language: String
    let start: Double?
    let absoluteStart: String?
    let text: String
    var id: Int { number }

    var clock: String {
        if let date = parseTime(absoluteStart) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "HH:mm:ss"
            return formatter.string(from: date)
        }
        guard let seconds = start, seconds >= 0, seconds < 100_000_000 else { return "" }
        return String(format: "%02d:%02d", Int(seconds) / 60, Int(seconds) % 60)
    }
}

enum ItemKind: String, CaseIterable {
    case decision, action, suggestion
    case question   // only in notes made by the old app
    var heading: String { ["decision": "Decisions", "action": "Actions", "suggestion": "Suggestions", "question": "Still open"][rawValue]! }
}

struct NoteItem: Identifiable, Equatable {
    var id = UUID().uuidString
    var kind: ItemKind
    var text: String
    var owner = ""
    var due = ""
    var refs: [String] = []      // segment keys
    var flags: [String] = []
    var origin = "model"         // "model" or "you"
    var keep = true              // kept for the old app's file format
}

struct NoteSet: Equatable {
    var status = "draft"         // "draft" (as written by the agent), "edited" or "reviewed" (old app)
    var engine: String
    var draftedAt: String
    var reviewedAt: String?
    var transcriptHash: String
    var summary: String
    var warnings: [String] = []
    var items: [NoteItem]
}

struct SearchHit: Identifiable, Equatable {
    let meetingID: Int64
    let isNote: Bool             // notes, summary or title
    let ref: String              // segment key (line) or note item id
    let lineNumber: Int?
    let speaker: String
    let text: String
    var id: String { "\(meetingID)-\(isNote)-\(ref)" }
}

func transcriptFingerprint(_ lines: [SavedLine]) -> String {
    let joined = lines.map { "\($0.key)\u{1f}\($0.speaker)\u{1f}\($0.text)" }.joined(separator: "\u{1e}")
    return SHA256.hash(data: Data(joined.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// Turns gist's transcript into numbered lines with stable keys.
func libraryLines(_ segments: [Segment]) -> [SavedLine] {
    var used = Set<String>()
    var result: [SavedLine] = []
    for segment in segments {
        let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { continue }
        var key = segment.key.isEmpty ? "t\(segment.start ?? Double(result.count))" : segment.key
        while used.contains(key) { key += "+" }
        used.insert(key)
        result.append(SavedLine(number: result.count + 1, key: key,
                                speaker: segment.speaker.isEmpty ? "Unknown speaker" : segment.speaker,
                                language: segment.language, start: segment.start,
                                absoluteStart: segment.absoluteStart, text: text))
    }
    return result
}

private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class MeetingLibrary {
    private var db: OpaquePointer?
    let url: URL

    init(folder: URL) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        url = folder.appendingPathComponent("library.db")
        if !manager.fileExists(atPath: url.path) {
            guard manager.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw GistError("The meeting library could not be created.")
            }
        }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw GistError("The meeting library could not be opened.")
        }
        sqlite3_busy_timeout(db, 3000)
        try run("PRAGMA secure_delete = ON")
        let version = try rows("PRAGMA user_version").first?.first as? Int64 ?? 0
        if version > 1 { throw GistError("This library was made by a newer version of the app.") }
        // Files made by version 1 named this column after the old engine; rename it in place.
        if try rows("PRAGMA table_info(meetings)").contains(where: { ($0[1] as? String) == "vexa_id" }) {
            try run("ALTER TABLE meetings RENAME COLUMN vexa_id TO gist_id")
        }
        for statement in [
            """
            CREATE TABLE IF NOT EXISTS meetings(id INTEGER PRIMARY KEY, gist_id INTEGER NOT NULL, platform TEXT NOT NULL,
              native_id TEXT NOT NULL, created TEXT NOT NULL, started TEXT, saved_at TEXT NOT NULL,
              UNIQUE(gist_id, platform, native_id, created))
            """,
            """
            CREATE TABLE IF NOT EXISTS lines(meeting INTEGER NOT NULL, number INTEGER NOT NULL, key TEXT NOT NULL,
              speaker TEXT NOT NULL, language TEXT NOT NULL, start REAL, absolute_start TEXT, text TEXT NOT NULL,
              PRIMARY KEY(meeting, number))
            """,
            """
            CREATE TABLE IF NOT EXISTS notes(meeting INTEGER PRIMARY KEY, status TEXT NOT NULL, engine TEXT NOT NULL,
              drafted_at TEXT NOT NULL, reviewed_at TEXT, transcript_hash TEXT NOT NULL, summary TEXT NOT NULL, warnings TEXT NOT NULL)
            """,
            """
            CREATE TABLE IF NOT EXISTS items(meeting INTEGER NOT NULL, position INTEGER NOT NULL, id TEXT NOT NULL,
              kind TEXT NOT NULL, text TEXT NOT NULL, owner TEXT NOT NULL, due TEXT NOT NULL, refs TEXT NOT NULL,
              flags TEXT NOT NULL, origin TEXT NOT NULL, keep INTEGER NOT NULL, PRIMARY KEY(meeting, id))
            """,
            // "M*" keeps Hindi vowel signs inside words
            """
            CREATE VIRTUAL TABLE IF NOT EXISTS search USING fts5(text, speaker, kind UNINDEXED, meeting UNINDEXED,
              ref UNINDEXED, tokenize = "unicode61 categories 'L* N* M* Co'")
            """,
            "CREATE TABLE IF NOT EXISTS meeting_info(meeting INTEGER PRIMARY KEY, title TEXT NOT NULL DEFAULT '', title_source TEXT NOT NULL DEFAULT '', ended TEXT)",
            "CREATE TABLE IF NOT EXISTS deleted(identity TEXT PRIMARY KEY, deleted_at TEXT NOT NULL)",
            "CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)",
            "PRAGMA user_version = 1",
        ] { try run(statement) }
        // The old app indexed only reviewed notes. Index every note once.
        if try rows("SELECT value FROM meta WHERE key='search'").first == nil {
            try transaction {
                for meeting in try rows("SELECT meeting FROM notes").compactMap({ $0[0] as? Int64 }) {
                    if let notes = try notes(meeting) { try index(notes, for: meeting) }
                }
                try run("INSERT INTO meta VALUES('search', '2')")
            }
        }
    }

    deinit { sqlite3_close(db) }

    // MARK: SQL helpers

    private func prepare(_ sql: String, _ values: [Any?]) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case let text as String: sqlite3_bind_text(statement, position, text, -1, transient)
            case let number as Int: sqlite3_bind_int64(statement, position, Int64(number))
            case let number as Int64: sqlite3_bind_int64(statement, position, number)
            case let number as Double: sqlite3_bind_double(statement, position, number)
            default: sqlite3_bind_null(statement, position)
            }
        }
        return statement
    }

    private func failure() -> GistError { GistError("Meeting library error: " + String(cString: sqlite3_errmsg(db))) }

    @discardableResult
    private func rows(_ sql: String, _ values: [Any?] = []) throws -> [[Any?]] {
        let statement = try prepare(sql, values)
        defer { sqlite3_finalize(statement) }
        var result: [[Any?]] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { return result }
            guard step == SQLITE_ROW else { throw failure() }
            result.append((0..<sqlite3_column_count(statement)).map { column -> Any? in
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: return sqlite3_column_int64(statement, column)
                case SQLITE_FLOAT: return sqlite3_column_double(statement, column)
                case SQLITE_NULL: return nil
                default: return String(cString: sqlite3_column_text(statement, column))
                }
            })
        }
    }

    private func run(_ sql: String, _ values: [Any?] = []) throws { try rows(sql, values) }

    private func transaction(_ work: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do { try work(); try run("COMMIT") } catch { try? run("ROLLBACK"); throw error }
    }

    private static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
    private static func encode(_ list: [String]) -> String {
        String(decoding: (try? JSONEncoder().encode(list)) ?? Data("[]".utf8), as: UTF8.self)
    }
    private static func decode(_ text: Any??) -> [String] {
        guard let text = text as? String else { return [] }
        return (try? JSONDecoder().decode([String].self, from: Data(text.utf8))) ?? []
    }

    // MARK: meetings

    func meetings() throws -> [SavedMeeting] {
        var speakers: [Int64: [String]] = [:]
        for row in try rows("SELECT meeting, speaker FROM lines WHERE speaker != 'Unknown speaker' GROUP BY meeting, speaker ORDER BY meeting, min(number)") {
            speakers[row[0] as! Int64, default: []].append(row[1] as! String)
        }
        return try rows("""
            SELECT m.id, m.gist_id, m.platform, m.native_id, m.created, m.started, m.saved_at,
              (SELECT count(*) FROM lines l WHERE l.meeting = m.id), n.status, i.title, i.title_source, i.ended
            FROM meetings m LEFT JOIN notes n ON n.meeting = m.id LEFT JOIN meeting_info i ON i.meeting = m.id
            ORDER BY coalesce(m.started, m.created) DESC, m.id DESC
            """).map {
            SavedMeeting(id: $0[0] as! Int64, gistID: Int($0[1] as! Int64), platform: $0[2] as! String,
                         nativeID: $0[3] as! String, created: $0[4] as! String, started: $0[5] as? String,
                         savedAt: $0[6] as! String, lineCount: Int($0[7] as! Int64), notesStatus: $0[8] as? String,
                         title: $0[9] as? String ?? "", titleSource: $0[10] as? String ?? "", ended: $0[11] as? String,
                         speakers: speakers[$0[0] as! Int64] ?? [])
        }
    }

    /// The saved entry for a gist meeting. Id, platform, code and creation time must all match,
    /// so a rebuilt gist that reuses numbers cannot overwrite an older meeting.
    func find(_ meeting: Meeting) throws -> Int64? {
        try rows("SELECT id FROM meetings WHERE gist_id=? AND platform=? AND native_id=? AND created=?",
                 [meeting.id, meeting.platform, meeting.nativeID, meeting.createdAt ?? ""]).first?[0] as? Int64
    }

    /// Saves or refreshes a transcript. Notes and titles are kept. An empty or shorter transcript never
    /// replaces a saved one. Returns the entry and whether anything changed.
    @discardableResult
    func save(_ meeting: Meeting, lines: [SavedLine]) throws -> (id: Int64, changed: Bool) {
        let existing = try find(meeting)
        if lines.isEmpty { throw GistError("There is no transcript text to save yet.") }
        if let existing {
            let before = try self.lines(existing)
            if lines.count < before.count {
                throw GistError("Fewer lines (\(lines.count)) arrived than are saved (\(before.count)). The saved copy was kept.")
            }
            let same = transcriptFingerprint(before) == transcriptFingerprint(lines)
            let ended = try rows("SELECT ended FROM meeting_info WHERE meeting=?", [existing]).first?[0] as? String
            if same && (meeting.endTime == nil || ended == meeting.endTime) { return (existing, false) }
        }
        var id: Int64 = existing ?? 0
        try transaction {
            if existing == nil {
                try run("INSERT INTO meetings(gist_id, platform, native_id, created, started, saved_at) VALUES(?,?,?,?,?,?)",
                        [meeting.id, meeting.platform, meeting.nativeID, meeting.createdAt ?? "", meeting.startTime, Self.now()])
                id = sqlite3_last_insert_rowid(db)
            } else {
                try run("UPDATE meetings SET started=coalesce(?, started), saved_at=? WHERE id=?", [meeting.startTime, Self.now(), id])
            }
            try run("INSERT OR IGNORE INTO meeting_info(meeting) VALUES(?)", [id])
            if let ended = meeting.endTime { try run("UPDATE meeting_info SET ended=? WHERE meeting=?", [ended, id]) }
            try run("DELETE FROM lines WHERE meeting=?", [id])
            try run("DELETE FROM search WHERE meeting=? AND kind='line'", [id])
            for line in lines {
                try run("INSERT INTO lines VALUES(?,?,?,?,?,?,?,?)",
                        [id, line.number, line.key, line.speaker, line.language, line.start, line.absoluteStart, line.text])
                try run("INSERT INTO search(text, speaker, kind, meeting, ref) VALUES(?,?,'line',?,?)",
                        [line.text, line.speaker, id, line.key])
            }
        }
        return (id, true)
    }

    func setTitle(_ title: String, source: String, for meeting: Int64) throws {
        try transaction {
            try run("INSERT OR IGNORE INTO meeting_info(meeting) VALUES(?)", [meeting])
            try run("UPDATE meeting_info SET title=?, title_source=? WHERE meeting=?", [title, source, meeting])
            try run("DELETE FROM search WHERE meeting=? AND kind='title'", [meeting])
            if !title.isEmpty {
                try run("INSERT INTO search(text, speaker, kind, meeting, ref) VALUES(?,'','title',?,'title')", [title, meeting])
            }
        }
    }

    func lines(_ meeting: Int64) throws -> [SavedLine] {
        try rows("SELECT number, key, speaker, language, start, absolute_start, text FROM lines WHERE meeting=? ORDER BY number", [meeting]).map {
            SavedLine(number: Int($0[0] as! Int64), key: $0[1] as! String, speaker: $0[2] as! String,
                      language: $0[3] as! String, start: $0[4] as? Double, absoluteStart: $0[5] as? String, text: $0[6] as! String)
        }
    }

    /// Deletes a meeting from gist and remembers it, so it is not copied from gist again.
    func delete(_ meeting: SavedMeeting) throws {
        try transaction {
            try run("INSERT OR REPLACE INTO deleted VALUES(?,?)", [meeting.identity, Self.now()])
            for table in ["search", "items", "notes", "lines", "meeting_info"] { try run("DELETE FROM \(table) WHERE meeting=?", [meeting.id]) }
            try run("DELETE FROM meetings WHERE id=?", [meeting.id])
        }
        try? run("INSERT INTO search(search) VALUES('optimize')")
    }

    func markDeleted(_ identity: String) throws { try run("INSERT OR REPLACE INTO deleted VALUES(?,?)", [identity, Self.now()]) }

    func deletedMeetings() throws -> Set<String> { Set(try rows("SELECT identity FROM deleted").compactMap { $0[0] as? String }) }

    // MARK: notes

    func notes(_ meeting: Int64) throws -> NoteSet? {
        guard let row = try rows("SELECT status, engine, drafted_at, reviewed_at, transcript_hash, summary, warnings FROM notes WHERE meeting=?", [meeting]).first else { return nil }
        let items = try rows("SELECT id, kind, text, owner, due, refs, flags, origin, keep FROM items WHERE meeting=? ORDER BY position", [meeting]).map {
            NoteItem(id: $0[0] as! String, kind: ItemKind(rawValue: $0[1] as! String) ?? .decision, text: $0[2] as! String,
                     owner: $0[3] as! String, due: $0[4] as! String, refs: Self.decode($0[5]), flags: Self.decode($0[6]),
                     origin: $0[7] as! String, keep: ($0[8] as! Int64) == 1)
        }
        return NoteSet(status: row[0] as! String, engine: row[1] as! String, draftedAt: row[2] as! String,
                       reviewedAt: row[3] as? String, transcriptHash: row[4] as! String, summary: row[5] as! String,
                       warnings: Self.decode(row[6]), items: items)
    }

    /// Stores a notes page. Everything on it is searchable.
    func store(_ notes: NoteSet, for meeting: Int64) throws {
        try transaction {
            try run("INSERT OR REPLACE INTO notes VALUES(?,?,?,?,?,?,?,?)",
                    [meeting, notes.status, notes.engine, notes.draftedAt, notes.reviewedAt, notes.transcriptHash,
                     notes.summary, Self.encode(notes.warnings)])
            try run("DELETE FROM items WHERE meeting=?", [meeting])
            for (position, item) in notes.items.enumerated() {
                try run("INSERT INTO items VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                        [meeting, position, item.id, item.kind.rawValue, item.text, item.owner, item.due,
                         Self.encode(item.refs), Self.encode(item.flags), item.origin, item.keep ? 1 : 0])
            }
            try index(notes, for: meeting)
        }
    }

    private func index(_ notes: NoteSet, for meeting: Int64) throws {
        try run("DELETE FROM search WHERE meeting=? AND kind='note'", [meeting])
        if !notes.summary.isEmpty {
            try run("INSERT INTO search(text, speaker, kind, meeting, ref) VALUES(?,'','note',?,'summary')", [notes.summary, meeting])
        }
        for item in notes.items where !item.text.isEmpty {
            try run("INSERT INTO search(text, speaker, kind, meeting, ref) VALUES(?,?,'note',?,?)",
                    [item.text, item.owner, meeting, item.id])
        }
    }

    // MARK: search

    /// Every word must appear (a word also matches longer words that start with it).
    func search(_ query: String, limit: Int = 100) throws -> [SearchHit] {
        let words = query.split { !($0.isLetter || $0.isNumber || $0.unicodeScalars.contains { $0.properties.generalCategory == .nonspacingMark || $0.properties.generalCategory == .spacingMark }) }
        if words.isEmpty { return [] }
        let match = words.prefix(10).map { "\"\($0)\"*" }.joined(separator: " AND ")
        return try rows("""
            SELECT s.meeting, s.kind, s.ref, l.number, s.speaker, s.text FROM search s
            LEFT JOIN lines l ON s.kind = 'line' AND l.meeting = s.meeting AND l.key = s.ref
            WHERE search MATCH ? ORDER BY (s.kind = 'title') DESC, (s.kind = 'note') DESC, bm25(search) LIMIT ?
            """, [match, limit]).map {
            SearchHit(meetingID: $0[0] as! Int64, isNote: ($0[1] as! String) != "line", ref: $0[2] as! String,
                      lineNumber: ($0[3] as? Int64).map(Int.init), speaker: $0[4] as? String ?? "", text: $0[5] as! String)
        }
    }

    /// A consistent copy of everything, readable only by this user.
    func backUp(to destination: URL) throws {
        let manager = FileManager.default
        if destination.standardizedFileURL == url.standardizedFileURL { throw GistError("Choose a different place for the backup.") }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".gist-backup-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: temporary) }
        try run("VACUUM INTO ?", [temporary.path])
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try manager.moveItem(at: temporary, to: destination)
        }
    }
}
