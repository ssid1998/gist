// The custom dictionary: names and words the speech engine should know, and "heard as → write as"
// corrections. One private JSON file, read by the speech adapter on this Mac and given to the notes agent.
import Foundation

struct DictionaryEntry: Codable, Equatable, Identifiable {
    var id = UUID().uuidString
    var word: String
    var heard: [String] = []     // spellings the engine tends to produce; each is replaced by `word`

    enum CodingKeys: String, CodingKey { case word, heard }
    init(word: String, heard: [String] = []) { self.word = word; self.heard = heard }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        word = try values.decode(String.self, forKey: .word)
        heard = try values.decodeIfPresent([String].self, forKey: .heard) ?? []
    }
}

struct DictionaryFile: Codable, Equatable {
    var version = 1
    var entries: [DictionaryEntry] = []
}

enum WordList {
    static let maxEntries = 500

    /// "Siddhant, Sidhanth" → ["Siddhant", "Sidhanth"]
    static func heardList(_ text: String) -> [String] {
        text.split(whereSeparator: { ",;\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Trims, drops empty words and repeats, and never lets a word be "corrected" to itself.
    static func cleaned(_ entries: [DictionaryEntry]) -> [DictionaryEntry] {
        var seen = Set<String>(), result: [DictionaryEntry] = []
        for entry in entries {
            let word = String(entry.word.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces).prefix(80))
            if word.isEmpty || !seen.insert(word.lowercased()).inserted { continue }
            var heard: [String] = []
            for item in entry.heard.map({ String($0.trimmingCharacters(in: .whitespaces).prefix(80)) }) {
                if item.count >= 2 && item != word && !heard.contains(item) { heard.append(item) }
            }
            var clean = entry
            clean.word = word
            clean.heard = Array(heard.prefix(12))
            result.append(clean)
        }
        return Array(result.prefix(maxEntries))
    }

    static func load(_ url: URL) throws -> [DictionaryEntry] {
        if !FileManager.default.fileExists(atPath: url.path) { return [] }
        return try JSONDecoder().decode(DictionaryFile.self, from: Data(contentsOf: url)).entries
    }

    static func save(_ entries: [DictionaryEntry], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try writePrivately(encoder.encode(DictionaryFile(entries: cleaned(entries))), to: url)
    }

    /// Words (not corrections) from EnviousWispr's word list, which is only read.
    static func importable(from url: URL, existing: [DictionaryEntry]) throws -> [DictionaryEntry] {
        guard let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let words = object["words"] as? [[String: Any]] else { throw VexaError("That word list could not be read.") }
        var known = Set(existing.map { $0.word.lowercased() })
        return words.compactMap { item in
            guard let word = (item["canonical"] as? String)?.trimmingCharacters(in: .whitespaces), !word.isEmpty,
                  (item["category"] as? String)?.lowercased() != "builtin", known.insert(word.lowercased()).inserted else { return nil }
            return DictionaryEntry(word: word)
        }
    }
}

/// Writes a file readable only by this user, replacing the old one in one step.
func writePrivately(_ data: Data, to url: URL) throws {
    let temporary = url.deletingLastPathComponent().appendingPathComponent("." + UUID().uuidString)
    guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
        throw VexaError("A file could not be written.")
    }
    if rename(temporary.path, url.path) != 0 {
        try? FileManager.default.removeItem(at: temporary)
        throw VexaError("A file could not be saved.")
    }
}
