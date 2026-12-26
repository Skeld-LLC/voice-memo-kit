// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Checking and marking a transcript clean-up. This is only comparison: it never writes a word. Given the transcript as the engine heard it
/// and a cleaned version from somewhere else (a language model, a person), it finds every place the WORDS changed, so each can be shown and undone, and it refuses a cleaned
/// version that changed too much of what was said (a summary, a rewrite, a lost passage, added material). Punctuation, capitals and paragraph breaks are not word
/// changes; they are what a clean-up is for.
public enum TranscriptCleanupCheck {
    /// One place the words changed: where it is in the cleaned text (UTF-16 offsets, as `NSRange`), what was said there and what the cleaned text has.
    /// A removal has length 0 and sits where the words were.
    public struct Edit: Sendable, Equatable, Codable {
        public var location: Int
        public var length: Int
        public var raw: String
        public var cleaned: String
        public init(location: Int, length: Int, raw: String, cleaned: String) { self.location = location; self.length = length; self.raw = raw; self.cleaned = cleaned }
    }

    /// Why a cleaned version is not a clean-up. The app words these.
    public enum Refusal: Sendable, Equatable {
        /// The transcript has no words.
        case noText
        /// The cleaned version has no words.
        case cleanedIsEmpty
        /// It changed more of the words, or its length by more, than `Limits` allow.
        case changedTooMuch
        /// Taken as a whole it changed little, but one passage was rewritten, lost or added.
        case changedOnePassageTooMuch
    }

    /// How much a clean-up may change before it is refused. The app may set its own.
    public struct Limits: Sendable, Equatable {
        /// The largest share of the spoken words that may change: fixing misheard words and names is a few percent; more is a rewrite.
        public var shareOfWords: Double
        /// How much shorter or longer (in words) the cleaned text may be, as a share of what was said.
        public var shareOfLength: Double
        /// This many changed words are always allowed, so a misheard name can be corrected in a memo of a few words.
        public var alwaysAllowedWords: Int
        /// In any `passageWords` words in a row, at most this many may change, so a lost or rewritten passage is refused in a memo of any length.
        public var changedInOnePassage: Int
        public var passageWords: Int

        public init(shareOfWords: Double = 0.12, shareOfLength: Double = 0.06, alwaysAllowedWords: Int = 2, changedInOnePassage: Int = 15, passageWords: Int = 40) {
            self.shareOfWords = shareOfWords; self.shareOfLength = shareOfLength; self.alwaysAllowedWords = alwaysAllowedWords
            self.changedInOnePassage = changedInOnePassage; self.passageWords = passageWords
        }
        public static let standard = Limits()
    }

    public struct Verdict: Sendable, Equatable {
        public var refusal: Refusal?
        public var acceptable: Bool { refusal == nil }
        /// Empty if the version was refused as `.changedTooMuch`: the comparison stops as soon as that is known.
        public var edits: [Edit]
        /// If the version was refused as `.changedTooMuch`, it changed at least this many.
        public var wordsChanged: Int
        public var rawWords: Int
    }

    /// Every place the words differ, as edits in the cleaned text. Adjacent differences are one edit.
    /// Two long texts with little in common take a lot of time and memory to compare. `judge` does not start on such a pair.
    public static func edits(raw: String, cleaned: String) -> [Edit] { Comparison(tokens(raw), tokens(cleaned), cleaned).edits }

    /// Decides whether a cleaned version is a clean-up or something else, and returns its marks. Nothing is stored here.
    public static func judge(raw: String, cleaned: String, limits: Limits = .standard) -> Verdict {
        let rawWords = tokens(raw), cleanedWords = tokens(cleaned)
        guard !rawWords.isEmpty else { return Verdict(refusal: .noText, edits: [], wordsChanged: 0, rawWords: 0) }
        guard !cleanedWords.isEmpty else { return Verdict(refusal: .cleanedIsEmpty, edits: [], wordsChanged: 0, rawWords: rawWords.count) }
        func allowed(_ share: Double) -> Double { max(Double(limits.alwaysAllowedWords), share * Double(rawWords.count)) }

        // The cheap questions first: a model's answer can be any text of any length.
        let longer = abs(cleanedWords.count - rawWords.count)
        if Double(longer) > allowed(limits.shareOfLength) { return Verdict(refusal: .changedTooMuch, edits: [], wordsChanged: longer, rawWords: rawWords.count) }
        // Words taken out and words put in differ by `longer`, so the larger of the two is over the limit exactly when their sum is over this.
        let most = min(Double(rawWords.count + cleanedWords.count), 2 * allowed(limits.shareOfWords) - Double(longer))
        if differ(rawWords, cleanedWords, byMoreThan: Int(most.rounded(.down))) {
            return Verdict(refusal: .changedTooMuch, edits: [], wordsChanged: max(longer, Int(allowed(limits.shareOfWords)) + 1), rawWords: rawWords.count)
        }

        let found = Comparison(rawWords, cleanedWords, cleaned)
        let inOnePassage = max(mostTrue(in: found.isRemoved, window: limits.passageWords), mostTrue(in: found.isInserted, window: limits.passageWords))
        return Verdict(refusal: inOnePassage > max(limits.changedInOnePassage, limits.alwaysAllowedWords) ? .changedOnePassageTooMuch : nil, edits: found.edits,
                       wordsChanged: max(found.isRemoved.count(where: { $0 }), found.isInserted.count(where: { $0 })), rawWords: rawWords.count)
    }

    /// Whether it takes more than `most` words taken out and put in to make one text from the other. This is the search that `difference(from:)` does (Myers, 1986),
    /// but it stops at `most` and does not remember the way there, so its memory grows with `most` and not with its square.
    private static func differ(_ raw: [Token], _ cleaned: [Token], byMoreThan most: Int) -> Bool {
        guard most >= 0 else { return true }
        var reached = Array(repeating: 0, count: 2 * most + 3)            // for each count of words taken out less words put in, how many raw words are behind us
        for changes in 0...most {
            for ahead in stride(from: -changes, through: changes, by: 2) {
                let at = ahead + most + 1
                var i = ahead == -changes || (ahead != changes && reached[at - 1] < reached[at + 1]) ? reached[at + 1] : reached[at - 1] + 1
                while i < raw.count, i - ahead < cleaned.count, raw[i].key == cleaned[i - ahead].key { i += 1 }
                if i >= raw.count, i - ahead >= cleaned.count { return false }
                reached[at] = i
            }
        }
        return true
    }

    /// The most `true` values in any `window` neighbors.
    private static func mostTrue(in flags: [Bool], window: Int) -> Int {
        var most = 0, now = 0
        for i in flags.indices {
            if flags[i] { now += 1 }
            if i >= window, flags[i - window] { now -= 1 }
            most = max(most, now)
        }
        return most
    }

    /// The two texts as words, and which words of each have no partner in the other.
    private struct Comparison {
        let raw: [Token], cleaned: [Token]
        private(set) var isRemoved: [Bool], isInserted: [Bool]
        private let cleanedText: NSString

        init(_ raw: [Token], _ cleaned: [Token], _ cleanedText: String) {
            self.raw = raw; self.cleaned = cleaned; self.cleanedText = cleanedText as NSString
            isRemoved = Array(repeating: false, count: raw.count); isInserted = Array(repeating: false, count: cleaned.count)
            for change in cleaned.map(\.key).difference(from: raw.map(\.key)) {
                switch change { case .remove(let at, _, _): isRemoved[at] = true; case .insert(let at, _, _): isInserted[at] = true }
            }
        }

        var edits: [Edit] {
            var edits: [Edit] = []
            var i = 0, j = 0
            while i < raw.count || j < cleaned.count {
                let from = i, cleanedFrom = j
                while i < raw.count, isRemoved[i] { i += 1 }
                while j < cleaned.count, isInserted[j] { j += 1 }
                if from == i, cleanedFrom == j { i += 1; j += 1; continue }          // the same word in both
                let range: NSRange
                if cleanedFrom < j {
                    let start = cleaned[cleanedFrom].range.location
                    range = NSRange(location: start, length: NSMaxRange(cleaned[j - 1].range) - start)
                } else {
                    range = NSRange(location: j < cleaned.count ? cleaned[j].range.location : cleanedText.length, length: 0)      // words that were taken out: the mark sits where they were
                }
                edits.append(Edit(location: range.location, length: range.length, raw: raw[from..<i].map(\.text).joined(separator: " "), cleaned: cleanedText.substring(with: range)))
            }
            return edits
        }
    }
}
