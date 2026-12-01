// The meeting store, including a file made by the old app, and the dictionary. Made-up data.
import Foundation
import SQLite3

func meeting(_ id: Int, created: String = "2026-11-30T09:00:00", status: String = "completed", code: String = "abc-pretend",
             platform: String = "google_meet", ended: String? = "2026-11-30T09:07:00") -> Meeting {
    var json: [String: Any] = ["id": id, "platform": platform, "native_meeting_id": code, "status": status,
                               "start_time": created, "created_at": created]
    if let ended { json["end_time"] = ended }
    return Meeting(json: json)!
}

let pretendSegments: [Segment] = [
    ("s1", "Ann Example", "We approve the budget today."),
    ("s2", "Bea Beispiel", "I will send the offer by Monday."),
    ("s3", "Ann Example", "The weather is grey."),
    ("s4", "Bea Beispiel", "Book the room, or actually leave it."),
    ("s5", "Ann Example", "Das Hosting ist noch offen. सर्वर का खर्च तय नहीं है।"),
].enumerated().map { index, item in
    Segment(start: Double(index * 5), absoluteStart: nil, speaker: item.1, text: item.2, key: item.0, language: "en")
}

private func mode(_ path: String) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

private func sql(_ path: String, _ statements: String) {
    var db: OpaquePointer?
    sqlite3_open(path, &db)
    var message: UnsafeMutablePointer<CChar>?
    if sqlite3_exec(db, statements, nil, nil, &message) != SQLITE_OK { print(String(cString: message!)) }
    sqlite3_close(db)
}

@MainActor
func libraryTests(home: URL) async {
    do {
        print("meeting store")
        let folder = home.appendingPathComponent("library-test")
        try? FileManager.default.removeItem(at: folder)
        let library = try MeetingLibrary(folder: folder)
        check("store folder and file are private", mode(folder.path) == 0o700 && mode(library.url.path) == 0o600)
        let lines = libraryLines(pretendSegments)
        let first = try library.save(meeting(7), lines: lines)
        let id = first.id
        check("saves a transcript with numbered lines", try first.changed && library.lines(id).map(\.number) == [1, 2, 3, 4, 5])
        let again = try library.save(meeting(7), lines: lines)
        check("saving the same again changes nothing", try !again.changed && again.id == id && library.meetings().count == 1)
        let saved = try library.meetings()[0]
        check("speakers in order of first appearance, and the end time", saved.speakers == ["Ann Example", "Bea Beispiel"] && saved.ended == "2026-11-30T09:07:00")
        let reused = try library.save(meeting(7, created: "2027-01-05T10:00:00"), lines: lines).id
        check("a reused Vexa number with another date is a separate meeting", try reused != id && library.meetings().count == 2)
        check("an empty transcript never replaces a saved one", (try? library.save(meeting(7), lines: [])) == nil)
        let short = try? library.save(meeting(7), lines: Array(lines.prefix(2)))
        check("a shorter transcript never replaces a saved one", try short == nil && library.lines(id).count == 5)

        try library.setTitle("Budget and offer", source: "you", for: id)
        check("keeps a title", try library.meetings().first { $0.id == id }?.title == "Budget and offer")
        check("finds words in the title", try library.search("offer budg").contains { $0.ref == "title" && $0.meetingID == id })
        let notes = NoteSet(engine: "test", draftedAt: "", transcriptHash: "", summary: "The hosting question stayed open.",
                            items: [NoteItem(kind: .suggestion, text: "Compare two hosting offers")])
        try library.store(notes, for: id)
        check("finds summary and points", try library.search("question stayed").first?.ref == "summary" && library.search("compare offers").contains { $0.isNote })
        check("finds Hindi words", try library.search("सर्वर खर्च").contains { $0.lineNumber == 5 })
        check("stores a suggestion without a line", try library.notes(id)?.items.first?.kind == .suggestion)

        let target = try library.meetings().first { $0.id == reused }!
        try library.delete(target)
        check("deleting removes everything and remembers it", try library.meetings().count == 1 && library.lines(reused).isEmpty
              && library.deletedMeetings() == [target.identity])

        let copy = folder.appendingPathComponent("copy.db")
        try library.backUp(to: copy)
        check("backup is a private copy", mode(copy.path) == 0o600)

        print("a store made by the old app")
        let old = home.appendingPathComponent("old-library")
        try? FileManager.default.removeItem(at: old)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        sql(old.appendingPathComponent("library.db").path, """
            CREATE TABLE meetings(id INTEGER PRIMARY KEY, vexa_id INTEGER NOT NULL, platform TEXT NOT NULL,
              native_id TEXT NOT NULL, created TEXT NOT NULL, started TEXT, saved_at TEXT NOT NULL, UNIQUE(vexa_id, platform, native_id, created));
            CREATE TABLE lines(meeting INTEGER NOT NULL, number INTEGER NOT NULL, key TEXT NOT NULL,
              speaker TEXT NOT NULL, language TEXT NOT NULL, start REAL, absolute_start TEXT, text TEXT NOT NULL, PRIMARY KEY(meeting, number));
            CREATE TABLE notes(meeting INTEGER PRIMARY KEY, status TEXT NOT NULL, engine TEXT NOT NULL,
              drafted_at TEXT NOT NULL, reviewed_at TEXT, transcript_hash TEXT NOT NULL, summary TEXT NOT NULL, warnings TEXT NOT NULL);
            CREATE TABLE items(meeting INTEGER NOT NULL, position INTEGER NOT NULL, id TEXT NOT NULL,
              kind TEXT NOT NULL, text TEXT NOT NULL, owner TEXT NOT NULL, due TEXT NOT NULL, refs TEXT NOT NULL,
              flags TEXT NOT NULL, origin TEXT NOT NULL, keep INTEGER NOT NULL, PRIMARY KEY(meeting, id));
            CREATE VIRTUAL TABLE search USING fts5(text, speaker, kind UNINDEXED, meeting UNINDEXED, ref UNINDEXED, tokenize = "unicode61 categories 'L* N* M* Co'");
            PRAGMA user_version = 1;
            INSERT INTO meetings VALUES(1, 4, 'teams', '111', '2026-11-30T12:16:15', '2026-11-30T12:16:45', 'then');
            INSERT INTO lines VALUES(1, 1, 'k1', 'Old Speaker', 'en', 0, NULL, 'An old line.');
            INSERT INTO notes VALUES(1, 'reviewed', 'old engine', 'then', 'then', 'h', 'Old summary words', '[]');
            INSERT INTO items VALUES(1, 0, 'i1', 'question', 'Old open question', '', '', '["k1"]', '[]', 'model', 0);
            INSERT INTO items VALUES(1, 1, 'i2', 'decision', 'Old unticked decision', '', '', '[]', '[]', 'model', 0);
            """)
        let migrated = try MeetingLibrary(folder: old)
        let page = try migrated.notes(1)
        check("old meetings, lines and every old point are still there", try migrated.meetings().count == 1 && migrated.lines(1).count == 1
              && page?.items.map(\.text) == ["Old open question", "Old unticked decision"] && page?.status == "reviewed")
        check("old notes become searchable", try migrated.search("unticked").count == 1 && migrated.search("summary words").count == 1)
        check("the old app can still open the file", { () -> Bool in
            var db: OpaquePointer?; sqlite3_open(old.appendingPathComponent("library.db").path, &db); defer { sqlite3_close(db) }
            var statement: OpaquePointer?; sqlite3_prepare_v2(db, "PRAGMA user_version", -1, &statement, nil); defer { sqlite3_finalize(statement) }
            return sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_int(statement, 0) == 1
        }())

        print("titles, times and export")
        let berlin = TimeZone(identifier: "Europe/Berlin")!
        var entry = MeetingEntry(saved: try migrated.meetings()[0])
        check("fallback title names who spoke", entry.shortTitle(timeZone: berlin) == "Meeting with Old")
        check("three or more speakers", entry.shortTitle(speakers: ["Ann Lee", "Bo Chen", "Cy Roy"], timeZone: berlin) == "Meeting with Ann, Bo and Others")
        check("fallback without speakers gives the time", entry.shortTitle(speakers: [], timeZone: berlin) == "Meeting at 13:16")
        entry.saved!.title = "Release plan"
        check("title alone, platform and date under it", entry.shortTitle(timeZone: berlin) == "Release plan" && entry.platformAndDay(timeZone: berlin) == "MS Teams • 30 Nov 2026")
        check("start, end and duration", GistText.times(start: parseTime("2026-11-30T14:35:24"), end: parseTime("2026-11-30T14:42:09"), active: false, timeZone: berlin) == "15:35 – 15:42 • 7 min")
        check("long durations and unknown end", GistText.duration(5400) == "1 h 30 min" && GistText.times(start: Date(), end: nil, active: false).hasSuffix("end time unknown"))
        check("the bot is not listed as a speaker", GistText.isPlaceholder("gist notetaker") && GistText.isPlaceholder("gist") && GistText.isPlaceholder("Unknown speaker") && !GistText.isPlaceholder("Ann"))
        let markdown = notesMarkdown(entry, notes: page!, speakers: ["Old Speaker"])
        check("export has title, speakers, sections and no cloud warning", markdown.hasPrefix("# Release plan\n\nMS Teams • ") && markdown.contains("\n\nAttendees: Old Speaker\n\n")
              && markdown.contains("## Summary") && markdown.contains("Still open:") && markdown.contains("## Decisions") && !markdown.contains("cloud model"))
    } catch { check("meeting store: \(error)", false) }
}

func dictionaryTests(home: URL) {
    do {
        print("dictionary")
        let url = home.appendingPathComponent("dictionary.json")
        try? FileManager.default.removeItem(at: url)
        check("no file means no words", try WordList.load(url).isEmpty)
        try WordList.save([DictionaryEntry(word: "  Siddhanth ", heard: ["Sidhant", "Siddhanth", "s", "Sidhant"]), DictionaryEntry(word: "siddhanth"),
                           DictionaryEntry(word: ""), DictionaryEntry(word: "Qdrant")], to: url)
        let words = try WordList.load(url)
        check("trims, drops empties, repeats and useless spellings", words.map(\.word) == ["Siddhanth", "Qdrant"] && words[0].heard == ["Sidhant"])
        check("the file is private", mode(url.path) == 0o600)
        check("splits heard-as text", WordList.heardList("a one, b;  c ,,") == ["a one", "b", "c"])
        let other = home.appendingPathComponent("words.json")
        try #"{"version":1,"words":[{"canonical":"Qdrant","category":"person"},{"canonical":"Vantakula","aliases":["x"],"category":"person"},{"canonical":"EnviousWispr","category":"builtin"}]}"#.write(to: other, atomically: true, encoding: .utf8)
        let imported = try WordList.importable(from: other, existing: words)
        check("imports only new words of one's own", imported.map(\.word) == ["Vantakula"] && imported[0].heard.isEmpty)
        try "{}".write(to: other, atomically: true, encoding: .utf8)
        check("an unreadable list is reported", (try? WordList.importable(from: other, existing: [])) == nil)
    } catch { check("dictionary: \(error)", false) }
}
