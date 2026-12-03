import Foundation

/// Parses the global custom vocabulary string across newlines, ASCII comma, fullwidth comma, and ideographic comma.
public enum VoiceVocabularyParser {
    private static let delimiters: CharacterSet = {
        var set = CharacterSet.newlines
        set.insert(charactersIn: ",\u{FF0C}\u{3001}")
        return set
    }()

    public static func parse(_ raw: String) -> [String] {
        guard !raw.isEmpty else { return [] }
        var seen: Set<String> = []
        var result: [String] = []
        for component in raw.components(separatedBy: delimiters) {
            let trimmed = component.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}
