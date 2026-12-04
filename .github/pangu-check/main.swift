import Foundation

struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func below(_ n: Int) -> Int {
        return Int(next() % UInt64(n))
    }
}

// An NSObject so NSAttributedString equality compares it by value; Mirror still sees `kind`.
final class QuoteKind: NSObject {
    let kind: String

    init(kind: String) {
        self.kind = kind
    }

    override func isEqual(_ object: Any?) -> Bool {
        return (object as? QuoteKind)?.kind == self.kind
    }

    override var hash: Int {
        return self.kind.hashValue
    }
}

let pieces: [String] = [
    "中", "文", "字", "か", "ア", "한", "가", "豈", "㐀",
    "a", "Z", "5", "x", "Q", "0",
    " ", "\n", "\r\n", "\t", "\u{3000}", "\u{A0}",
    "\u{301}", "\u{200D}", "\u{200C}", "\u{FE0F}", "\u{20E3}", "\u{E0100}",
    "\u{1100}", "\u{1161}", "\u{11A8}", "\u{0600}", "\u{0903}", "\u{094D}", "\u{0915}",
    "😀", "👍🏽", "🇨🇳", "👨‍👩‍👧", "𠀀", "，", "。", ".", "(", ")", "-", "@", "#", "/",
]

var rng = SplitMix64(state: 0x5EED)
func randomText() -> String {
    var text = ""
    for _ in 0 ..< rng.below(24) {
        text += pieces[rng.below(pieces.count)]
    }
    return text
}

func randomRanges(_ length: Int) -> [Range<Int>] {
    var ranges: [Range<Int>] = []
    for _ in 0 ..< rng.below(4) {
        let a = rng.below(length + 4) - 2
        let b = rng.below(length + 4) - 2
        ranges.append(min(a, b) ..< max(a, b))
    }
    return ranges
}

let keys: [NSAttributedString.Key] = [
    NSAttributedString.Key("Attribute__Monospace"),
    NSAttributedString.Key("Attribute__TextUrl"),
    NSAttributedString.Key("Attribute__Blockquote"),
    NSAttributedString.Key("Attribute__Bold"),
    NSAttributedString.Key("Attribute__Italic"),
]

func randomAttributed(_ text: String) -> NSAttributedString {
    let result = NSMutableAttributedString(string: text)
    let length = result.length
    guard length > 0 else {
        return result
    }
    for _ in 0 ..< rng.below(4) {
        let a = rng.below(length)
        let b = a + rng.below(length - a) + 1
        let key = keys[rng.below(keys.count)]
        let value: Any = key.rawValue == "Attribute__Blockquote" ? QuoteKind(kind: rng.below(2) == 0 ? "code" : "quote") : NSNumber(value: rng.below(3))
        result.addAttribute(key, value: value, range: NSRange(location: a, length: b - a))
    }
    return result
}

func fail(_ message: String) -> Never {
    print("MISMATCH: \(message)")
    exit(1)
}

let cases = Int(CommandLine.arguments.dropFirst().first ?? "") ?? 200000
for _ in 0 ..< cases {
    let text = randomText()
    let ranges = randomRanges(text.utf16.count)

    let old = OldPangu.transform(text, protectedUtf16Ranges: ranges)
    let new = NagramPangu.transform(text, protectedUtf16Ranges: ranges)
    if old.text != new.text || old.insertedUtf16Offsets != new.insertedUtf16Offsets {
        fail("string \(Array(text.unicodeScalars).map { String($0.value, radix: 16) }) ranges \(ranges): \(old.insertedUtf16Offsets) vs \(new.insertedUtf16Offsets)")
    }

    let attributed = randomAttributed(text)
    let oldAttributed = OldPangu.transform(attributed)
    let newAttributed = NagramPangu.transform(attributed)
    if !oldAttributed.isEqual(to: newAttributed) {
        fail("attributed \(attributed) -> \(oldAttributed) vs \(newAttributed)")
    }
    let oldExplicit = OldPangu.transform(attributed, protectedUtf16Ranges: ranges)
    let newExplicit = NagramPangu.transform(attributed, protectedUtf16Ranges: ranges)
    if !oldExplicit.isEqual(to: newExplicit) {
        fail("attributed with ranges \(ranges): \(oldExplicit) vs \(newExplicit)")
    }
}
print("equivalent on \(cases) random cases")

func message(_ parts: [String], length: Int) -> String {
    var text = ""
    var index = 0
    while text.utf16.count < length {
        text += parts[index % parts.count]
        index += 1
    }
    return text
}

let samples: [(String, String)] = [
    ("mixed 300", message(["今天用", "Swift", "写了", "300", "行代码，", "iOS 18", "上跑", "OK", "。"], length: 300)),
    ("mixed 4000", message(["今天用", "Swift", "写了", "300", "行代码，", "iOS 18", "上跑", "OK", "。"], length: 4000)),
    ("English 300", message(["The quick brown fox jumps over the lazy dog. "], length: 300)),
    ("Chinese 300", message(["这是一段没有任何英文的中文消息，"], length: 300)),
    ("emoji 300", message(["好的👍🏽", "收到😀", "🇨🇳"], length: 300)),
]

func measure(_ body: () -> Void) -> Double {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
}

let iterations = 2000
print("per call, \(iterations) calls each")
for (name, text) in samples {
    let attributed = NSAttributedString(string: text)
    var sink = 0
    let oldString = measure { for _ in 0 ..< iterations { sink &+= OldPangu.transform(text).insertedUtf16Offsets.count } }
    let newString = measure { for _ in 0 ..< iterations { sink &+= NagramPangu.transform(text).insertedUtf16Offsets.count } }
    let oldAttributed = measure { for _ in 0 ..< iterations { sink &+= OldPangu.transform(attributed).length } }
    let newAttributed = measure { for _ in 0 ..< iterations { sink &+= NagramPangu.transform(attributed).length } }
    func us(_ ms: Double) -> String { String(format: "%8.2f us", ms * 1000 / Double(iterations)) }
    print("\(name.padding(toLength: 12, withPad: " ", startingAt: 0)) String old \(us(oldString)) new \(us(newString)) x\(String(format: "%.1f", oldString / newString)) | attributed old \(us(oldAttributed)) new \(us(newAttributed)) x\(String(format: "%.1f", oldAttributed / newAttributed)) (\(sink % 2))")
}
