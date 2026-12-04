import Foundation

/// Some third-party keyboards insert visual line separators to keep a newline key beside `.send`.
/// Telegram expects LF in message text; the replacements are one UTF-16 unit so entity offsets stay stable.
public func nagramNormalizeTextInputLineBreaks(_ text: NSAttributedString) -> NSAttributedString {
    let string = text.string as NSString
    var locations: [Int] = []
    var index = 0
    while index < string.length {
        switch string.character(at: index) {
        case 0x000d:
            if index + 1 >= string.length || string.character(at: index + 1) != 0x000a {
                locations.append(index)
            }
        case 0x0085, 0x2028, 0x2029:
            locations.append(index)
        default:
            break
        }
        index += 1
    }
    guard !locations.isEmpty else {
        return text
    }

    let result = NSMutableAttributedString(attributedString: text)
    for location in locations.reversed() {
        result.replaceCharacters(in: NSRange(location: location, length: 1), with: "\n")
    }
    return result
}

public struct NagramPanguTransform: Equatable {
    public let text: String
    public let insertedUtf16Offsets: [Int]

    public init(text: String, insertedUtf16Offsets: [Int]) {
        self.text = text
        self.insertedUtf16Offsets = insertedUtf16Offsets
    }
}

public enum NagramPangu {
    private static let protectedAttributeKeyNames: Set<String> = [
        "Attribute__Monospace",
        "Attribute__TextMention",
        "Attribute__TextUrl",
        "Attribute__Date",
        "Attribute__CustomEmoji",
        "Attribute__OriginalText",
        "Attribute__Blockquote",
        "Attribute__CollapsedBlockquote",
    ]

    public static func transform(_ text: String) -> NagramPanguTransform {
        return self.transform(text, protectedUtf16Ranges: [])
    }

    public static func transform(_ text: String, protectedUtf16Ranges: [Range<Int>]) -> NagramPanguTransform {
        let utf16Count = text.utf16.count
        let insertedUtf16Offsets = self.insertionUtf16Offsets(text, utf16Count: utf16Count, protectedUtf16Ranges: protectedUtf16Ranges)
        if insertedUtf16Offsets.isEmpty {
            return NagramPanguTransform(text: text, insertedUtf16Offsets: [])
        }

        var units: [UInt16] = []
        units.reserveCapacity(utf16Count + insertedUtf16Offsets.count)
        var nextInsertion = 0
        for (offset, unit) in text.utf16.enumerated() {
            if nextInsertion < insertedUtf16Offsets.count && insertedUtf16Offsets[nextInsertion] == offset {
                units.append(0x20)
                nextInsertion += 1
            }
            units.append(unit)
        }
        return NagramPanguTransform(text: String(decoding: units, as: UTF16.self), insertedUtf16Offsets: insertedUtf16Offsets)
    }

    public static func transform(_ attributedText: NSAttributedString) -> NSAttributedString {
        return self.transform(attributedText, protectedUtf16Ranges: self.protectedUtf16Ranges(attributedText))
    }

    public static func transform(_ attributedText: NSAttributedString, protectedUtf16Ranges: [Range<Int>]) -> NSAttributedString {
        let transform = self.transform(attributedText.string, protectedUtf16Ranges: protectedUtf16Ranges)
        let insertedUtf16Offsets = transform.insertedUtf16Offsets
        guard !insertedUtf16Offsets.isEmpty else {
            return attributedText
        }

        // Splicing the spaces into a copy shifts the tail once per space; laying the shifted runs onto the final string does not.
        let result = NSMutableAttributedString(string: transform.text)
        result.beginEditing()
        attributedText.enumerateAttributes(in: NSRange(location: 0, length: attributedText.length), options: []) { attributes, range, _ in
            guard !attributes.isEmpty else {
                return
            }
            let shifted = self.transformRange(range.lowerBound ..< range.upperBound, insertedUtf16Offsets: insertedUtf16Offsets)
            result.setAttributes(attributes, range: NSRange(location: shifted.lowerBound, length: shifted.count))
        }
        for (index, offset) in insertedUtf16Offsets.enumerated() {
            let attributes = self.insertedSpaceAttributes(attributedText.attributes(at: offset - 1, effectiveRange: nil))
            result.setAttributes(attributes, range: NSRange(location: offset + index, length: 1))
        }
        result.endEditing()
        return result
    }

    public static func transformRange(_ range: Range<Int>, insertedUtf16Offsets: [Int]) -> Range<Int> {
        guard !insertedUtf16Offsets.isEmpty else {
            return range
        }

        let lowerBound = range.lowerBound + self.countOffsets(insertedUtf16Offsets, through: range.lowerBound)
        let upperBound = range.upperBound + self.countOffsets(insertedUtf16Offsets, through: range.upperBound - 1)
        return lowerBound ..< max(lowerBound, upperBound)
    }

    private static func countOffsets(_ offsets: [Int], through value: Int) -> Int {
        var low = 0
        var high = offsets.count
        while low < high {
            let middle = (low + high) / 2
            if offsets[middle] <= value {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }

    /// Map a display-string UTF-16 range back to the original string before pangu spaces were inserted.
    /// `insertedUtf16Offsets` uses the same convention as `transform` (original offsets, ascending).
    public static func reverseTransformRange(_ range: Range<Int>, insertedUtf16Offsets: [Int], originalLength: Int) -> Range<Int> {
        guard !insertedUtf16Offsets.isEmpty else {
            return range
        }

        // Display index of each inserted space is originalOffset + insertionIndex.
        let displayInsertPositions: [Int] = insertedUtf16Offsets.enumerated().map { index, originalOffset in
            return originalOffset + index
        }
        let displayInsertSet = Set(displayInsertPositions)
        let displayLength = originalLength + insertedUtf16Offsets.count

        func originalBoundary(fromDisplay displayIndex: Int, isEnd: Bool) -> Int {
            var index = min(max(displayIndex, 0), displayLength)
            if isEnd {
                while index > 0 && displayInsertSet.contains(index - 1) {
                    index -= 1
                }
            } else {
                while index < displayLength && displayInsertSet.contains(index) {
                    index += 1
                }
            }
            let insertsBefore = displayInsertPositions.filter { $0 < index }.count
            let original = index - insertsBefore
            return min(max(original, 0), originalLength)
        }

        let lowerBound = originalBoundary(fromDisplay: range.lowerBound, isEnd: false)
        let upperBound = originalBoundary(fromDisplay: range.upperBound, isEnd: true)
        return lowerBound ..< max(lowerBound, upperBound)
    }

    public static func reverseTransformRange(_ range: NSRange, insertedUtf16Offsets: [Int], originalLength: Int) -> NSRange {
        let swiftRange = reverseTransformRange(range.location ..< (range.location + range.length), insertedUtf16Offsets: insertedUtf16Offsets, originalLength: originalLength)
        return NSRange(location: swiftRange.lowerBound, length: swiftRange.upperBound - swiftRange.lowerBound)
    }

    private static func protectedUtf16Ranges(_ attributedText: NSAttributedString) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        attributedText.enumerateAttributes(in: NSRange(location: 0, length: attributedText.length), options: []) { attributes, range, _ in
            guard attributes.contains(where: { self.isProtectedAttribute(key: $0.key, value: $0.value) }) else {
                return
            }
            ranges.append(range.lowerBound ..< range.upperBound)
        }
        return ranges
    }

    private static func insertedSpaceAttributes(_ attributes: [NSAttributedString.Key: Any]) -> [NSAttributedString.Key: Any] {
        return attributes.filter { !self.isProtectedAttribute(key: $0.key, value: $0.value) }
    }

    private static func isProtectedAttribute(key: NSAttributedString.Key, value: Any) -> Bool {
        if key.rawValue == "Attribute__Blockquote" {
            return self.isCodeBlockQuoteAttribute(value)
        }
        return self.protectedAttributeKeyNames.contains(key.rawValue)
    }

    private static func isCodeBlockQuoteAttribute(_ value: Any) -> Bool {
        for child in Mirror(reflecting: value).children {
            if child.label == "kind" {
                return String(describing: child.value).hasPrefix("code")
            }
        }
        return false
    }

    private static func normalizedProtectedUtf16Ranges(_ ranges: [Range<Int>], textLength: Int) -> [Range<Int>] {
        let ranges = ranges.compactMap { range -> Range<Int>? in
            let lowerBound = max(0, min(textLength, range.lowerBound))
            let upperBound = max(lowerBound, min(textLength, range.upperBound))
            guard lowerBound < upperBound else {
                return nil
            }
            return lowerBound ..< upperBound
        }.sorted {
            if $0.lowerBound == $1.lowerBound {
                return $0.upperBound < $1.upperBound
            }
            return $0.lowerBound < $1.lowerBound
        }

        var merged: [Range<Int>] = []
        for range in ranges {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound ..< max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private enum ScriptClass {
        case other
        case cjk
        case westernAlphanumeric
    }

    // Every range is in the BMP outside the surrogates, so one UTF-16 unit is the whole scalar.
    private static func scriptClass(_ unit: UInt16) -> ScriptClass {
        if (unit >= 0x30 && unit <= 0x39) || (unit >= 0x41 && unit <= 0x5A) || (unit >= 0x61 && unit <= 0x7A) {
            return .westernAlphanumeric
        }
        if (unit >= 0x3040 && unit <= 0x30FF)
            || (unit >= 0x3400 && unit <= 0x4DBF)
            || (unit >= 0x4E00 && unit <= 0x9FFF)
            || (unit >= 0xAC00 && unit <= 0xD7AF)
            || (unit >= 0xF900 && unit <= 0xFAFF) {
            return .cjk
        }
        return .other
    }

    private static func insertionUtf16Offsets(_ text: String, utf16Count: Int, protectedUtf16Ranges: [Range<Int>]) -> [Int] {
        let utf16 = text.utf16
        var candidates: [(offset: Int, previous: String.Index, current: String.Index, next: String.Index)] = []
        var previousClass = ScriptClass.other
        var previousIndex = utf16.startIndex
        var index = utf16.startIndex
        var offset = 0
        while index != utf16.endIndex {
            let currentClass = self.scriptClass(utf16[index])
            let nextIndex = utf16.index(after: index)
            if (previousClass == .cjk && currentClass == .westernAlphanumeric) || (previousClass == .westernAlphanumeric && currentClass == .cjk) {
                candidates.append((offset, previousIndex, index, nextIndex))
            }
            previousClass = currentClass
            previousIndex = index
            index = nextIndex
            offset += 1
        }
        if candidates.isEmpty {
            return []
        }

        let protectedUtf16Ranges = self.normalizedProtectedUtf16Ranges(protectedUtf16Ranges, textLength: utf16Count)
        var result: [Int] = []
        var rangeIndex = 0
        for candidate in candidates {
            while rangeIndex < protectedUtf16Ranges.count && protectedUtf16Ranges[rangeIndex].upperBound <= candidate.offset {
                rangeIndex += 1
            }
            if rangeIndex < protectedUtf16Ranges.count && protectedUtf16Ranges[rangeIndex].lowerBound < candidate.offset {
                continue
            }
            // Spacing applies only between characters of one scalar each; a combining mark or a Hangul jamo joins its neighbour into a longer character.
            guard String.Index(candidate.previous, within: text) != nil, String.Index(candidate.current, within: text) != nil, String.Index(candidate.next, within: text) != nil else {
                continue
            }
            result.append(candidate.offset)
        }
        return result
    }
}
