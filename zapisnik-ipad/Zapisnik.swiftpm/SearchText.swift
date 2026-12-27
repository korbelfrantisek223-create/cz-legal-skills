import Foundation

/// Text převedený do podoby, ve které se hledá: malá písmena bez diakritiky,
/// jedna mezera místo zalomení řádku, spojená rozdělená slova.
struct FoldedText {
    /// Výsledný text v UTF-8.
    var bytes: [UInt8] = []
    /// Ke každému bajtu místo v původním textu (UTF-16, jako v NSString).
    var origins: [Int] = []
    /// Délka původního textu v UTF-16.
    var sourceLength = 0

    /// Jde po jednotlivých znacích Unicode, ne po písmenech: je to řádově rychlejší
    /// a samostatná diakritika se stejně zahazuje.
    init(_ text: String) {
        let scalars = Array(text.unicodeScalars)
        bytes.reserveCapacity(scalars.count + 16)
        origins.reserveCapacity(scalars.count + 16)
        var known: [Unicode.Scalar: [UInt8]] = [:]
        var position = 0
        var pendingSpace = -1
        var index = 0

        while index < scalars.count {
            let scalar = scalars[index]
            let start = position
            position += scalar.value > 0xFFFF ? 2 : 1
            index += 1

            if FoldedText.isSpace(scalar) {
                if pendingSpace < 0 { pendingSpace = start }
                continue
            }
            // Slovo rozdělené na konci řádku: „ob-“ + „čanský“ je jedno slovo.
            if FoldedText.isHyphen(scalar), index < scalars.count, FoldedText.isNewline(scalars[index]) {
                var next = index
                while next < scalars.count, FoldedText.isSpace(scalars[next]) {
                    next += 1
                }
                let continues = next < scalars.count && scalars[next].properties.isLowercase
                if continues, pendingSpace < 0, let last = bytes.last, FoldedText.isLetter(last) {
                    // Všechny druhy mezer zabírají v UTF-16 jedno místo.
                    position += next - index
                    index = next
                    continue
                }
            }

            let value = scalar.value
            if value > 0x20, value < 0x7F {
                appendSpace(&pendingSpace)
                bytes.append(UInt8(value >= 0x41 && value <= 0x5A ? value + 0x20 : value))
                origins.append(start)
                continue
            }
            let folded: [UInt8]
            if let cached = known[scalar] {
                folded = cached
            } else {
                folded = FoldedText.fold(scalar)
                known[scalar] = folded
            }
            guard !folded.isEmpty else { continue }
            appendSpace(&pendingSpace)
            for byte in folded {
                bytes.append(byte)
                origins.append(start)
            }
        }
        sourceLength = position
    }

    private mutating func appendSpace(_ pending: inout Int) {
        guard pending >= 0 else { return }
        // „§ 2079“ a „§2079“ je totéž.
        let count = bytes.count
        let followsParagraph = count >= 2
            && bytes[count - 2] == FoldedText.paragraph[0] && bytes[count - 1] == FoldedText.paragraph[1]
        if count > 0, !followsParagraph {
            bytes.append(0x20)
            origins.append(pending)
        }
        pending = -1
    }

    /// Úsek nalezený v převedeném textu jako úsek původního textu.
    func sourceRange(of range: Range<Int>) -> NSRange {
        guard !range.isEmpty, bytes.indices.contains(range.lowerBound) else {
            return NSRange(location: 0, length: 0)
        }
        let start = origins[range.lowerBound]
        let last = origins[range.upperBound - 1]
        var next = range.upperBound
        while next < origins.count, origins[next] == last {
            next += 1
        }
        let end = next < origins.count ? origins[next] : sourceLength
        return NSRange(location: start, length: end - start)
    }

    static let paragraph: [UInt8] = Array("§".utf8)

    static func isLetter(_ byte: UInt8) -> Bool {
        byte >= 0x61 && byte <= 0x7A
    }

    static func isDigit(_ byte: UInt8) -> Bool {
        byte >= 0x30 && byte <= 0x39
    }

    static func isWordPart(_ byte: UInt8) -> Bool {
        isLetter(byte) || isDigit(byte)
    }

    private static func isHyphen(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "-" || scalar == "\u{2010}" || scalar == "\u{AD}"
    }

    private static func isNewline(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A...0x0D, 0x85, 0x2028, 0x2029: return true
        default: return false
        }
    }

    private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x20, 0x09...0x0D, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true
        default: return false
        }
    }

    private static func fold(_ scalar: Unicode.Scalar) -> [UInt8] {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .control, .format:
            return []
        default:
            break
        }
        switch scalar {
        case "\u{2C7}", "\u{B4}", "\u{2DA}", "\u{A8}":
            // Samostatné háčky a čárky z některých PDF.
            return []
        case "–", "—", "\u{2010}", "\u{2011}":
            return [0x2D]
        case "„", "“", "”", "«", "»":
            return [0x22]
        case "‚", "‘", "’":
            return [0x27]
        default:
            let plain = String(Character(scalar))
                .decomposedStringWithCompatibilityMapping
                .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            return Array(plain.utf8)
        }
    }
}

/// Co se hledá.
struct SearchQuery: Equatable {
    /// Jak moc nález odpovídá.
    enum Match: Int, Comparable {
        /// Přesně napsaná slova.
        case phrase
        /// Slova za sebou, ale v jiném pádě.
        case forms
        /// Všechna slova, ale dál od sebe.
        case words

        static func < (left: Match, right: Match) -> Bool {
            left.rawValue < right.rawValue
        }
    }

    let text: String
    private let phrase: [UInt8]
    private let stems: [[UInt8]]

    init?(_ text: String) {
        let phrase = FoldedText(text).bytes
        guard phrase.filter({ $0 != 0x20 }).count >= 2 else { return nil }
        self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.phrase = phrase
        stems = phrase.split(separator: 0x20).map { SearchQuery.stem(Array($0)) }
    }

    /// Jestli text odpovídá, bez zjišťování všech míst.
    func match(in bytes: [UInt8]) -> Match? {
        if !occurrences(of: phrase, in: bytes, atWordStart: phrase.count < 4, limit: 1).isEmpty {
            return .phrase
        }
        if !sequences(in: bytes, limit: 1).isEmpty {
            return .forms
        }
        for stem in stems where occurrences(of: stem, in: bytes, atWordStart: true, limit: 1).isEmpty {
            return nil
        }
        return .words
    }

    /// Všechna místa v textu. Každý nález může mít víc částí (slova daleko od sebe).
    func hits(in bytes: [UInt8]) -> [[Range<Int>]] {
        let phrases = occurrences(of: phrase, in: bytes, atWordStart: phrase.count < 4, limit: .max)
        let whole = SearchQuery.merged(phrases + sequences(in: bytes, limit: .max))
        if !whole.isEmpty {
            return whole.map { [$0] }
        }
        var parts: [Range<Int>] = []
        for stem in stems {
            let found = occurrences(of: stem, in: bytes, atWordStart: true, limit: .max)
            if found.isEmpty { return [] }
            parts += found.map { extendedToWordEnd($0, in: bytes) }
        }
        return [SearchQuery.merged(parts)]
    }

    // MARK: Vnitřek

    /// Místa, kde stojí všechna slova hned za sebou, v jakémkoli pádě.
    private func sequences(in bytes: [UInt8], limit: Int) -> [Range<Int>] {
        guard let first = stems.first else { return [] }
        var result: [Range<Int>] = []
        for start in occurrences(of: first, in: bytes, atWordStart: true, limit: .max) {
            var end = extendedToWordEnd(start, in: bytes).upperBound
            var fits = true
            for stem in stems.dropFirst() {
                let from = end + 1
                let to = from + stem.count
                guard to <= bytes.count, bytes[end] == 0x20, bytes[from..<to].elementsEqual(stem) else {
                    fits = false
                    break
                }
                let word = extendedToWordEnd(from..<to, in: bytes)
                // Číslo nemá pády: „odst. 1“ není „odst. 12“.
                if let last = stem.last, FoldedText.isDigit(last), word.upperBound != to {
                    fits = false
                    break
                }
                end = word.upperBound
            }
            if fits {
                result.append(start.lowerBound..<end)
                if result.count >= limit { break }
            }
        }
        return result
    }

    /// Seřadí úseky a překrývající se spojí.
    private static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound < last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }

    private func occurrences(
        of needle: [UInt8],
        in bytes: [UInt8],
        atWordStart: Bool,
        limit: Int
    ) -> [Range<Int>] {
        guard let first = needle.first, let last = needle.last, bytes.count >= needle.count else { return [] }
        var result: [Range<Int>] = []
        bytes.withUnsafeBytes { hay in
            needle.withUnsafeBytes { pin in
                guard let base = hay.baseAddress, let pattern = pin.baseAddress else { return }
                var from = 0
                while result.count < limit, from + needle.count <= hay.count,
                      let found = memmem(base + from, hay.count - from, pattern, needle.count) {
                    let start = UnsafeRawPointer(found) - base
                    let end = start + needle.count
                    let before = start > 0 ? hay[start - 1] : 0x20
                    let after = end < hay.count ? hay[end] : 0x20
                    // „§ 207“ nesmí najít „§ 2079“.
                    let splitsNumber = (FoldedText.isDigit(first) && FoldedText.isDigit(before))
                        || (FoldedText.isDigit(last) && FoldedText.isDigit(after))
                    let splitsWord = atWordStart
                        && FoldedText.isWordPart(first) && FoldedText.isWordPart(before)
                    if splitsNumber || splitsWord {
                        from = start + 1
                    } else {
                        result.append(start..<end)
                        from = end
                    }
                }
            }
        }
        return result
    }

    private func extendedToWordEnd(_ range: Range<Int>, in bytes: [UInt8]) -> Range<Int> {
        var end = range.upperBound
        while end < bytes.count, FoldedText.isWordPart(bytes[end]) {
            end += 1
        }
        return range.lowerBound..<end
    }

    private static let endings: [[UInt8]] = [
        "eho", "emu", "ych", "ymi", "imi", "ami", "ach", "ich", "ech", "ove", "ovi", "ou",
        "em", "um", "am", "im", "ym", "a", "e", "i", "o", "u", "y"
    ].map { Array($0.utf8) }

    /// Odřízne koncovku, aby „náhrada“ našla i „náhradu“ a „náhrady“.
    private static func stem(_ word: [UInt8]) -> [UInt8] {
        guard word.allSatisfy(FoldedText.isLetter) else { return word }
        for ending in endings where word.count - ending.count >= 4 && word.suffix(ending.count).elementsEqual(ending) {
            return Array(word.dropLast(ending.count))
        }
        return word
    }
}

/// Ukázka textu kolem nálezu.
struct Snippet: Hashable {
    let before: String
    let match: String
    let after: String

    init(text: String, range: NSRange) {
        let source = text as NSString
        let start = max(0, range.location - 70)
        let end = min(source.length, NSMaxRange(range) + 130)
        let lead = Snippet.wholeCharacters(NSRange(location: start, length: range.location - start), in: source)
        let tail = Snippet.wholeCharacters(NSRange(location: NSMaxRange(range), length: end - NSMaxRange(range)), in: source)
        var before = Snippet.tidy(source.substring(with: lead))
        // Ukázka nezačíná uprostřed slova.
        if lead.location > 0, let space = before.firstIndex(of: " ") {
            before = "…" + String(before[before.index(after: space)...])
        }
        var after = Snippet.tidy(source.substring(with: tail))
        if NSMaxRange(tail) < source.length, let space = after.lastIndex(of: " ") {
            after = String(after[..<space]) + "…"
        }
        self.before = before
        self.match = Snippet.tidy(source.substring(with: range))
        self.after = after
    }

    /// Nerozdělí písmeno od jeho diakritiky.
    private static func wholeCharacters(_ range: NSRange, in source: NSString) -> NSRange {
        range.length == 0 ? range : source.rangeOfComposedCharacterSequences(for: range)
    }

    private static func tidy(_ text: String) -> String {
        text
            .replacingOccurrences(of: "(?<=\\p{L})[-\u{AD}\u{2010}]\\s*\\n\\s*(?=\\p{Ll})", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }
}
