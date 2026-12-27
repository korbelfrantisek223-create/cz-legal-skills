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

    init(_ text: String) {
        let characters = Array(text)
        bytes.reserveCapacity(text.utf8.count)
        origins.reserveCapacity(text.utf8.count)
        var known: [Character: [UInt8]] = [:]
        var position = 0
        var pendingSpace: Int?
        var index = 0

        while index < characters.count {
            let character = characters[index]
            let start = position
            position += character.utf16.count
            index += 1

            if character.isWhitespace {
                pendingSpace = pendingSpace ?? start
                continue
            }
            // Slovo rozdělené na konci řádku: „ob-“ + „čanský“ je jedno slovo.
            if FoldedText.isHyphen(character), index < characters.count, characters[index].isNewline {
                var next = index
                while next < characters.count, characters[next].isWhitespace {
                    next += 1
                }
                let continues = next < characters.count && characters[next].isLowercase
                if continues, pendingSpace == nil, let last = bytes.last, FoldedText.isLetter(last) {
                    for skipped in index..<next {
                        position += characters[skipped].utf16.count
                    }
                    index = next
                    continue
                }
            }

            let folded: [UInt8]
            if let cached = known[character] {
                folded = cached
            } else {
                folded = FoldedText.fold(character)
                known[character] = folded
            }
            guard !folded.isEmpty else { continue }

            if let space = pendingSpace {
                // „§ 2079“ a „§2079“ je totéž.
                if !bytes.isEmpty, !bytes.suffix(2).elementsEqual(FoldedText.paragraph) {
                    bytes.append(0x20)
                    origins.append(space)
                }
                pendingSpace = nil
            }
            for byte in folded {
                bytes.append(byte)
                origins.append(start)
            }
        }
        sourceLength = position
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

    private static func isHyphen(_ character: Character) -> Bool {
        character == "-" || character == "\u{2010}" || character == "\u{AD}"
    }

    private static func fold(_ character: Character) -> [UInt8] {
        if let ascii = character.asciiValue {
            if ascii < 0x20 || ascii == 0x7F { return [] }
            if ascii >= 0x41, ascii <= 0x5A { return [ascii + 0x20] }
            return [ascii]
        }
        switch character {
        case "\u{AD}", "\u{2C7}", "\u{B4}", "\u{2DA}", "\u{A8}":
            // Měkký spojovník a samostatné háčky a čárky z některých PDF.
            return []
        case "–", "—", "‑", "‐":
            return [0x2D]
        case "„", "“", "”", "«", "»":
            return [0x22]
        case "‚", "‘", "’":
            return [0x27]
        default:
            let plain = String(character)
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
        /// Všechna slova, i v jiném pádě nebo dál od sebe.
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
        for stem in stems where occurrences(of: stem, in: bytes, atWordStart: true, limit: 1).isEmpty {
            return nil
        }
        return .words
    }

    /// Všechna místa v textu. Každý nález může mít víc částí (slova daleko od sebe).
    func hits(in bytes: [UInt8]) -> [[Range<Int>]] {
        let phrases = occurrences(of: phrase, in: bytes, atWordStart: phrase.count < 4, limit: .max)
        if !phrases.isEmpty {
            return phrases.map { [$0] }
        }
        var parts: [Range<Int>] = []
        for stem in stems {
            let found = occurrences(of: stem, in: bytes, atWordStart: true, limit: .max)
            if found.isEmpty { return [] }
            parts += found.map { extendedToWordEnd($0, in: bytes) }
        }
        parts.sort { $0.lowerBound < $1.lowerBound }
        return stems.count == 1 ? parts.map { [$0] } : [parts]
    }

    // MARK: Vnitřek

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
        let lead = source.rangeOfComposedCharacterSequences(
            for: NSRange(location: start, length: range.location - start)
        )
        let tail = source.rangeOfComposedCharacterSequences(
            for: NSRange(location: NSMaxRange(range), length: end - NSMaxRange(range))
        )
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

    private static func tidy(_ text: String) -> String {
        text
            .replacingOccurrences(of: "(?<=\\p{L})[-\u{AD}\u{2010}]\\s*\\n\\s*(?=\\p{Ll})", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }
}
