// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension TranscriptCleanupCheck {
    /// A word: its comparison key, where it is (UTF-16 offsets, as `NSRange`), and its text without the punctuation at its edges.
    public struct Token: Sendable, Equatable { public var key: String; public var range: NSRange; public var text: String }

    /// Words as the speaker would count them.
    ///
    /// - A word ends at white space, at a dash, an ellipsis, a bracket or a double quote, at a comma, colon, semicolon, question or exclamation mark between
    ///   letters, and at the end of a sentence written without a space ("harbor.Tobias").
    /// - Its range and text leave out the punctuation at its edges, so a mark covers the word and never the comma or period beside it.
    /// - Signs that carry meaning belong to the word: "$50", "-5", "5%", ".5", "C++", "R&D", and a "+" or "=" standing alone. So do the apostrophes of
    ///   "'cause" and "lamplighters'", which are told apart from quotation marks by whether the quotation is closed.
    /// - Chinese, Japanese, Thai, Lao, Khmer and Burmese are written without spaces, so there each character counts as a word. An emoji is a word too.
    public static func tokens(_ text: String) -> [Token] { WordScanner(text).tokens() }

    /// What a word is compared by: lower case, one kind of apostrophe and hyphen, no invisible characters, and "U.S." the same as "US". Apostrophes, hyphens and
    /// the dots and commas inside numbers are KEPT, so "were" and "we're", "recover" and "re-cover", "3.5" and "35" are different words and a change between them is marked.
    public static func normalised(_ word: String) -> String {
        var key = String.UnicodeScalarView()
        for c in word.lowercased().unicodeScalars where !c.isIgnorable && !c.isSpace {
            if c.isApostrophe { key.append("'") } else if c.isHyphen || c == "\u{2013}" { key.append("-") } else { key.append(c) }
        }
        // Single letters with periods between them are one abbreviation, however it is written.
        let parts = key.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count > 1, parts.enumerated().allSatisfy({ i, part in (part.count == 1 && part.first!.isLetter) || (part.isEmpty && i == parts.count - 1) }) {
            key.removeAll { $0 == "." }
        }
        return String(key)
    }
}

/// Finds the words of one text. Two passes over its Unicode scalars: the words first, then which apostrophes at their edges are quotation marks.
private struct WordScanner {
    private let s: [Unicode.Scalar]
    /// UTF-16 offset of each scalar, and of the end.
    private let offsets: [Int]
    private let text: NSString

    init(_ text: String) {
        s = Array(text.unicodeScalars)
        var offsets: [Int] = [], at = 0
        offsets.reserveCapacity(s.count + 1)
        for c in s { offsets.append(at); at += c.utf16.count }
        offsets.append(at)
        self.offsets = offsets; self.text = text as NSString
    }

    private struct Span { var from: Int; var to: Int }                       // scalar indices, `to` excluded
    private enum Quote { case opens(Int), mayClose(Int), closes, newLine }    // the Int is a word's index

    func tokens() -> [TranscriptCleanupCheck.Token] {
        var words: [Span] = [], quotes: [Quote] = []
        var i = 0
        while i < s.count {
            if s[i].isNewline { quotes.append(.newLine); i += 1; continue }
            guard belongs(i) else {
                if s[i].isApostrophe, i > 0, !s[i - 1].isSpace, !isWordly(i + 1) { quotes.append(.closes) }      // ,' or .' closes a quotation
                i += 1
                continue
            }
            let from = i
            if s[i].isApostrophe { quotes.append(.opens(words.count)); i += 1 }
            if s[i].standsAlone {
                i += 1
                while i < s.count, s[i].isMark || s[i].isIgnorable || s[i].properties.isEmojiModifier || (s[i].isEmoji && s[i - 1] == "\u{200D}") { i += 1 }
            } else {
                while i < s.count, !s[i].standsAlone, belongs(i) { i += 1 }
            }
            if i < s.count, s[i].isApostrophe, !isWordly(i + 1) {
                quotes.append(s[i] == "\u{2018}" ? .closes : .mayClose(words.count)); i += 1
                words.append(Span(from: from, to: i - 1))
            } else {
                words.append(Span(from: from, to: i))
            }
        }
        takeInApostrophes(quotes, &words)
        return joinedSigns(words).map { span in
            let range = NSRange(location: offsets[span.from], length: offsets[span.to] - offsets[span.from])
            let raw = text.substring(with: range)
            return TranscriptCleanupCheck.Token(key: TranscriptCleanupCheck.normalised(raw), range: range, text: raw)
        }
    }

    private func at(_ i: Int) -> Unicode.Scalar? { s.indices.contains(i) ? s[i] : nil }
    /// A letter, digit or accent, or a sign that carries meaning.
    private func isWordly(_ i: Int) -> Bool { at(i).map { $0.isWordCharacter || $0.isMeaningfulSign || $0.isEmoji } ?? false }
    private func isDigit(_ i: Int) -> Bool { at(i)?.isDigit ?? false }
    private func isLetter(_ i: Int) -> Bool { at(i).map { $0.isWordCharacter && !$0.isDigit } ?? false }

    /// Whether the scalar at `i` is part of a word: always for letters and digits, and for the rest by what stands on either side.
    private func belongs(_ i: Int) -> Bool {
        let c = s[i]
        if c.isWordCharacter || c.isEmoji { return true }
        if c.isMeaningfulSign { return !(c == "=" && (at(i - 1) == "=" || at(i + 1) == "=")) }       // a row of = is a line drawn under a heading
        if c.isSpace { return false }
        if c.isIgnorable { return isWordly(i - 1) && isWordly(i + 1) }
        if c.isApostrophe { return isWordly(i + 1) }                          // at the end of a word it is looked at afterwards
        if c.isHyphen || c == "\u{2013}" {
            if at(i - 1).map({ $0.isHyphen }) ?? false || at(i + 1).map({ $0.isHyphen }) ?? false { return false }     // -- is a dash
            if c == "\u{2013}" { return isDigit(i - 1) && isDigit(i + 1) }                                            // 10–20, and otherwise a dash
            return isWordly(i - 1) ? isWordly(i + 1) : isNumberAhead(i + 1) || isOperator(i)                          // re-cover; -5, -$5
        }
        switch c {
        case ".":
            if at(i - 1) == "." || at(i + 1) == "." { return false }
            if !isWordly(i - 1) { return isDigit(i + 1) }                                                             // .5
            guard isWordly(i + 1) else { return false }
            guard at(i + 1)!.properties.isUppercase else { return true }
            // "U.S" is an abbreviation; "harbor.Tobias" and "J.Tolkien" are two words.
            return isLetter(i - 1) && !isWordly(i - 2) && !isWordly(i + 2)
        case ",", ":": return isDigit(i - 1) && isDigit(i + 1)
        case "/", "\\", "*", "_": return isWordly(i - 1) && isWordly(i + 1) || isOperator(i)
        case "#": return isWordly(i - 1) || (isWordly(i + 1) && at(i - 1) != "#")                                      // C#, #5
        case "~", "<", ">": return isWordly(i - 1) ? isWordly(i + 1) : isDigit(i + 1) && at(i - 1) != c                 // ~5, <5
        default: return false
        }
    }

    /// "-5", "-$5", "-.5".
    private func isNumberAhead(_ i: Int) -> Bool {
        guard let c = at(i) else { return false }
        return c.isDigit || ((c.isCurrency || c == ".") && isDigit(i + 1))
    }

    /// A minus, times or divided-by sign standing alone between two numbers: "5 - 3".
    private func isOperator(_ i: Int) -> Bool {
        guard at(i - 1)?.isSpace == true, at(i + 1)?.isSpace == true, !(at(i - 1)!.isNewline), !(at(i + 1)!.isNewline) else { return false }
        return (isDigit(i - 2) || at(i - 2)?.isPercent == true) && isNumberAhead(i + 2)
    }

    /// An apostrophe at the edge of a word is part of it ("'cause", "lamplighters'") unless it is one of a pair of quotation marks in the same paragraph.
    private func takeInApostrophes(_ quotes: [Quote], _ words: inout [Span]) {
        /// Of two that could close a quotation, the later one does: "'the lamplighters' ledger,' said Ines".
        func anotherCloserFollows(_ k: Int) -> Bool {
            guard k + 1 < quotes.count else { return false }
            switch quotes[k + 1] { case .closes, .mayClose: return true; case .opens, .newLine: return false }
        }
        var open: Int?
        for (k, quote) in quotes.enumerated() {
            switch quote {
            case .opens(let word): open = open ?? word                       // a second one inside a quotation stays an apostrophe
            case .mayClose(let word):
                if let first = open, !anotherCloserFollows(k) { words[first].from += 1; open = nil } else { words[word].to += 1 }
            case .closes: if let first = open { words[first].from += 1; open = nil }
            case .newLine: open = nil
            }
        }
    }

    /// "50 %" is "50%", and "$ 50" is "$50": the space is not something that was said.
    private func joinedSigns(_ words: [Span]) -> [Span] {
        var out: [Span] = []
        for word in words {
            if let last = out.last, last.to < word.from, s[last.to..<word.from].allSatisfy({ $0.isSpace && !$0.isNewline }) {
                let sign = word.to - word.from == 1 && s[word.from].isPercent && s[last.to - 1].isDigit
                let currency = last.to - last.from == 1 && s[last.from].isCurrency && s[word.from].isDigit
                if sign || currency { out[out.count - 1].to = word.to; continue }
            }
            out.append(word)
        }
        return out
    }
}

extension Unicode.Scalar {
    var isNewline: Bool { (0x0A...0x0D).contains(value) || value == 0x85 || value == 0x2028 || value == 0x2029 }
    /// Any white space, the narrow and no-break ones too, and the zero-width space.
    var isSpace: Bool { properties.isWhitespace || value == 0x200B }
    /// Characters with no width that only affect layout: soft hyphen, joiners, direction marks, variation selectors.
    var isIgnorable: Bool {
        switch value { case 0xAD, 0x200C...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFE00...0xFE0F, 0xFEFF: true; default: false }
    }
    var isMark: Bool {
        switch properties.generalCategory { case .nonspacingMark, .spacingMark, .enclosingMark: !isIgnorable; default: false }
    }
    var isLetter: Bool {
        switch properties.generalCategory { case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true; default: false }
    }
    var isDigit: Bool {
        switch properties.generalCategory { case .decimalNumber, .letterNumber, .otherNumber: true; default: false }
    }
    var isWordCharacter: Bool { (isLetter && value != 0x02BC) || isDigit || isMark }
    var isApostrophe: Bool { self == "'" || value == 0x2019 || value == 0x2018 || value == 0x02BC }
    /// The hyphens and minus signs that look alike.
    var isHyphen: Bool { self == "-" || value == 0x2010 || value == 0x2011 || value == 0x2212 }
    var isCurrency: Bool { properties.generalCategory == .currencySymbol }
    var isPercent: Bool { self == "%" || value == 0x2030 || value == 0xB0 }
    var isEmoji: Bool { properties.isEmojiPresentation }
    /// Signs that change what was said wherever they stand.
    var isMeaningfulSign: Bool {
        if isCurrency || isPercent { return true }
        switch self { case "+", "=", "&", "@", "§", "№", "±", "×", "÷", "≠", "≤", "≥", "≈", "√", "∞": return true; default: return false }
    }
    /// Scripts written without spaces between words, and emoji: each character is counted as a word.
    package var standsAlone: Bool {
        if isEmoji { return true }
        switch value {
        case 0x3005...0x3007, 0x3041...0x3096, 0x309D...0x309F, 0x30A1...0x30FA, 0x30FC...0x30FF, 0x31F0...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF,
             0x0E01...0x0E30, 0x0E32...0x0E33, 0x0E40...0x0E46, 0x0E50...0x0E59, 0x0E80...0x0EB0, 0x0EB2...0x0EB3, 0x0EBD...0x0EC6, 0x0ED0...0x0EDF, 0x1000...0x102A, 0x103F...0x1049, 0x1780...0x17B3: return true
        default: return false
        }
    }
}

