import Foundation
import SwiftUI

public struct VoiceDraftMergeResult: Equatable, Sendable {
    public let text: String
    public let newCursorUTF16Offset: Int?
    public let didChange: Bool

    public init(text: String, newCursorUTF16Offset: Int?, didChange: Bool) {
        self.text = text
        self.newCursorUTF16Offset = newCursorUTF16Offset
        self.didChange = didChange
    }
}

/// Pure draft text merger supporting unfocused append, focused UTF-16 selection replacement /
/// cursor insertion, Emoji-safe UTF-16 alignment, and symmetric ASCII [A-Za-z0-9] single-space rules.
public enum VoiceDraftTextMerger {
    public static func extractUTF16Range(
        in text: String,
        from selection: TextSelection?,
        fallbackOffset: Int?
    ) -> Range<Int>? {
        let totalUTF16 = text.utf16.count
        if let selection {
            switch selection.indices {
            case .selection(let range):
                let lower = clamp(text.utf16.distance(from: text.startIndex, to: range.lowerBound), to: 0...totalUTF16)
                let upper = clamp(text.utf16.distance(from: text.startIndex, to: range.upperBound), to: lower...totalUTF16)
                return lower..<upper
            case .multiSelection(let rangeSet):
                if let first = rangeSet.ranges.first {
                    let lower = clamp(text.utf16.distance(from: text.startIndex, to: first.lowerBound), to: 0...totalUTF16)
                    let upper = clamp(text.utf16.distance(from: text.startIndex, to: first.upperBound), to: lower...totalUTF16)
                    return lower..<upper
                }
            @unknown default:
                break
            }
        }
        if let fallbackOffset {
            let clamped = clamp(fallbackOffset, to: 0...totalUTF16)
            return clamped..<clamped
        }
        return nil
    }

    public static func makeTextSelection(in text: String, utf16Offset: Int) -> TextSelection {
        let idx = safeStringIndex(in: text, utf16Offset: utf16Offset)
        return TextSelection(insertionPoint: idx)
    }

    public static func merge(
        existing: String,
        transcript: String,
        isFocused: Bool,
        selectionUTF16Range: Range<Int>?
    ) -> VoiceDraftMergeResult {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return VoiceDraftMergeResult(text: existing, newCursorUTF16Offset: nil, didChange: false)
        }

        if isFocused {
            let totalUTF16 = existing.utf16.count
            let rawRange = selectionUTF16Range ?? (totalUTF16..<totalUTF16)
            let safeLower = clamp(rawRange.lowerBound, to: 0...totalUTF16)
            let safeUpper = clamp(rawRange.upperBound, to: safeLower...totalUTF16)

            let startIndex = safeStringIndex(in: existing, utf16Offset: safeLower)
            let endIndex = safeStringIndex(in: existing, utf16Offset: safeUpper)

            let prefix = String(existing[..<startIndex])
            let suffix = String(existing[endIndex...])

            let leadingSpace = needsSmartSpace(left: prefix, right: trimmed) ? " " : ""
            let trailingSpace = needsSmartSpace(left: trimmed, right: suffix) ? " " : ""

            let merged = prefix + leadingSpace + trimmed + trailingSpace + suffix
            let newCursorOffset = prefix.utf16.count + leadingSpace.utf16.count + trimmed.utf16.count
            return VoiceDraftMergeResult(
                text: merged,
                newCursorUTF16Offset: newCursorOffset,
                didChange: true
            )
        } else {
            let leadingSpace = needsSmartSpace(left: existing, right: trimmed) ? " " : ""
            let merged = existing + leadingSpace + trimmed
            return VoiceDraftMergeResult(
                text: merged,
                newCursorUTF16Offset: nil,
                didChange: true
            )
        }
    }

    private static func needsSmartSpace(left: String, right: String) -> Bool {
        guard let leftLast = left.last, let rightFirst = right.first else {
            return false
        }
        return isASCIIAlphanumeric(leftLast) && isASCIIAlphanumeric(rightFirst)
    }

    private static func isASCIIAlphanumeric(_ character: Character) -> Bool {
        guard character.unicodeScalars.count == 1,
              let scalar = character.unicodeScalars.first else {
            return false
        }
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39) // 0-9
            || (v >= 0x41 && v <= 0x5A) // A-Z
            || (v >= 0x61 && v <= 0x7A) // a-z
    }

    private static func safeStringIndex(in text: String, utf16Offset: Int) -> String.Index {
        let clamped = clamp(utf16Offset, to: 0...text.utf16.count)
        let utf16Index = text.utf16.index(text.utf16.startIndex, offsetBy: clamped)
        if let aligned = utf16Index.samePosition(in: text) {
            return aligned
        }
        // If offset lands inside a surrogate pair or grapheme cluster, align backwards to the nearest valid boundary
        var offset = clamped
        while offset > 0 {
            offset -= 1
            let candidate = text.utf16.index(text.utf16.startIndex, offsetBy: offset)
            if let aligned = candidate.samePosition(in: text) {
                return aligned
            }
        }
        return text.startIndex
    }

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
