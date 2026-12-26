// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every text here is invented.
import Foundation
import Testing
import TranscriptCheck

private func marks(_ raw: String, _ cleaned: String) -> [String] {
    TranscriptCleanupCheck.edits(raw: raw, cleaned: cleaned).map { "\($0.raw)>\($0.cleaned)" }
}
private func refusal(_ raw: String, _ cleaned: String) -> TranscriptCleanupCheck.Refusal? { TranscriptCleanupCheck.judge(raw: raw, cleaned: cleaned).refusal }
/// `count` different invented words, so that nothing matches by accident.
private func words(_ count: Int, _ stem: String = "lamp") -> [String] { (0..<count).map { "\(stem)\($0)" } }

@Suite struct Judging {
    let raw = "ines calloway lit the first lamp on talo row before the fog came in from the harbor. tobias keeps the second ledger under the stairs"

    @Test func punctuationCapitalsAndParagraphsAreNotWordChanges() {
        let v = TranscriptCleanupCheck.judge(raw: raw, cleaned: "Ines Calloway lit the first lamp on talo row before the fog came in from the harbor.\n\nTobias keeps the second ledger under the stairs.")
        #expect(v.acceptable && v.edits.isEmpty && v.wordsChanged == 0 && v.rawWords == 25)
    }

    @Test func aCorrectedNameIsOneEditInTheRightPlace() throws {
        let cleaned = "Ines Calloway lit the first lamp on Tallow Row before the fog came in from the harbor. Tobias keeps the second ledger under the stairs."
        let v = TranscriptCleanupCheck.judge(raw: raw, cleaned: cleaned)
        let edit = try #require(v.edits.first)
        #expect(v.acceptable && v.edits.count == 1 && edit.raw == "talo" && edit.cleaned == "Tallow")
        #expect((cleaned as NSString).substring(with: NSRange(location: edit.location, length: edit.length)) == "Tallow")
    }

    @Test func aRewriteAnEmptyVersionOrNoTextIsRefused() {
        #expect(refusal(raw, "Ines lights lamps. Tobias hides a ledger.") == .changedTooMuch)
        #expect(refusal(raw, raw + " and then a long invented paragraph that was never said about the lamp room") == .changedTooMuch)
        #expect(refusal(raw, " ") == .cleanedIsEmpty)
        #expect(refusal("", "x") == .noText)
        let removal = TranscriptCleanupCheck.edits(raw: raw, cleaned: raw.replacingOccurrences(of: " the harbor", with: ""))
        #expect(removal.count == 1 && removal[0].length == 0 && removal[0].raw.contains("harbor"))
    }

    @Test func aShortMemoCanHaveAWordOrTwoCorrected() {
        #expect(refusal("call ines about talo row", "Call Ines about Tallow Row.") == nil)
        #expect(refusal("talo row", "Tallow Row") == nil)
        #expect(refusal("the lamp room is dark", "The lamproom is dark.") == nil)                      // two words joined
        #expect(refusal("post forty one is dark", "Post forty-one is dark.") == nil)
        #expect(refusal("call ines about talo row", "Burn the second ledger tonight.") == .changedTooMuch)
        #expect(refusal("call ines about talo row", "Call Ines about Talo Row before the fog comes in.") == .changedTooMuch)
    }

    @Test func aLostOrRewrittenPassageIsRefusedInAMemoOfAnyLength() {
        let raw = words(6000)
        func judged(_ cleaned: [String]) -> TranscriptCleanupCheck.Refusal? { refusal(raw.joined(separator: " "), cleaned.joined(separator: " ")) }
        #expect(judged(Array(raw[..<3000] + raw[3300...])) == .changedOnePassageTooMuch)               // 5 percent lost, all in one place
        #expect(judged(Array(raw[..<3000] + words(300, "fog") + raw[3300...])) == .changedOnePassageTooMuch)
        #expect(judged(Array(raw[..<3000] + words(300, "fog") + raw[3000...])) == .changedOnePassageTooMuch)
        #expect(judged(Array(raw[..<3000] + raw[3015...])) == nil)
        #expect(judged(Array(raw[..<3000] + raw[3016...])) == .changedOnePassageTooMuch)
        #expect(judged(raw.enumerated().map { $0.offset % 20 == 0 ? "fog\($0.offset)" : $0.element }) == nil)          // 5 percent, spread out
        #expect(judged(raw.enumerated().map { $0.offset % 8 == 0 ? "fog\($0.offset)" : $0.element }) == .changedTooMuch)
    }

    @Test func anAnswerWithLittleInCommonIsRefusedWithoutComparingItAll() {
        // Compared in full, two texts of 9,000 different words take 1.3 GB, and twice the length takes four times that. The last pair here has 18,000 words each.
        for (raw, cleaned) in [(18_000, 60), (60, 18_000), (18_000, 18_000)] {
            let v = TranscriptCleanupCheck.judge(raw: words(raw).joined(separator: " "), cleaned: words(cleaned, "fog").joined(separator: " "))
            #expect(v.refusal == .changedTooMuch && v.edits.isEmpty && v.rawWords == raw && v.wordsChanged > raw / 9)
        }
    }

    /// The early answer is the one that comparing every word and counting would give.
    @Test func stoppingEarlyNeverChangesTheAnswer() {
        var numbers = Numbers(state: 7)
        for _ in 0..<3000 {
            func text() -> [String] { (0..<Int.random(in: 1...14, using: &numbers)).map { _ in ["lamp", "row", "fog", "oil"].randomElement(using: &numbers)! } }
            let raw = text(), cleaned = text()
            let limits = TranscriptCleanupCheck.Limits(shareOfWords: Double(Int.random(in: 0...10, using: &numbers)) / 10, shareOfLength: Double(Int.random(in: 0...10, using: &numbers)) / 10,
                                                       alwaysAllowedWords: Int.random(in: 0...3, using: &numbers), changedInOnePassage: 40)
            var out = 0, into = 0
            for change in cleaned.difference(from: raw) { if case .remove = change { out += 1 } else { into += 1 } }
            func over(_ count: Int, _ share: Double) -> Bool { Double(count) > max(Double(limits.alwaysAllowedWords), share * Double(raw.count)) }
            let v = TranscriptCleanupCheck.judge(raw: raw.joined(separator: " "), cleaned: cleaned.joined(separator: " "), limits: limits)
            #expect((v.refusal == .changedTooMuch) == (over(max(out, into), limits.shareOfWords) || over(abs(raw.count - cleaned.count), limits.shareOfLength)), "\(raw) \(cleaned) \(limits)")
            #expect(v.refusal == nil ? v.wordsChanged == max(out, into) : v.wordsChanged <= max(out, into) && v.edits.isEmpty, "\(raw) \(cleaned) \(limits)")
        }
    }

    @Test func anAppCanSetItsOwnLimits() {
        let strict = TranscriptCleanupCheck.Limits(shareOfWords: 0, shareOfLength: 0, alwaysAllowedWords: 0)
        #expect(TranscriptCleanupCheck.judge(raw: "on talo row", cleaned: "On talo row.", limits: strict).refusal == nil)
        #expect(TranscriptCleanupCheck.judge(raw: "on talo row", cleaned: "On Tallow Row.", limits: strict).refusal == .changedTooMuch)
        let loose = TranscriptCleanupCheck.Limits(shareOfWords: .infinity, shareOfLength: .infinity, changedInOnePassage: 40)
        #expect(TranscriptCleanupCheck.judge(raw: "on talo row", cleaned: "Under the stairs.", limits: loose).refusal == nil)
    }
}

@Suite struct Marking {
    @Test(arguments: [
        ("were going to the lamp room", "we're going to the lamp room", "were>we're"),
        ("recover the ledger", "re-cover the ledger", "recover>re-cover"),
        ("it cost 3.5 pennies", "it cost 35 pennies", "3.5>35"),
        ("it cost $50 then", "it cost €50 then", "$50>€50"),
        ("it cost $50 then", "it cost 50 then", "$50>50"),
        ("it was -5 outside", "it was 5 outside", "-5>5"),
        ("it was \u{2212}5 outside", "it was 5 outside", "\u{2212}5>5"),
        ("he owes -$5 now", "he owes $5 now", "-$5>$5"),
        ("up 5% this year", "up 5 this year", "5%>5"),
        ("about .5 miles", "about 5 miles", ".5>5"),
        ("written in C++ there", "written in C there", "C++>C"),
        ("written in C# there", "written in C there", "C#>C"),
        ("so 5 + 3 lamps", "so 5 3 lamps", "+>"),
        ("so 5 - 3 lamps", "so 5 3 lamps", "->"),
        ("the lamplighters' ledger", "the lamplighters ledger", "lamplighters'>lamplighters"),
        ("I left 'cause it rained", "I left cause it rained", "'cause>cause"),
        ("nice work 🔥 there", "nice work there", "🔥>"),
        ("that is R&D work", "that is RD work", "R&D>RD"),
    ]) func aChangeOfMeaningIsMarked(raw: String, cleaned: String, mark: String) {
        #expect(marks(raw, cleaned) == [mark])
        #expect(marks(cleaned, raw).count == 1)
    }

    @Test(arguments: [
        ("It's here, and ’twas there", "it's here and 'twas there"),
        ("came in from the harbor.Tobias keeps it", "came in from the harbor. Tobias keeps it"),
        ("lit in 1984.Tobias keeps it", "lit in 1984. Tobias keeps it"),
        ("post forty-one", "post forty\u{2011}one"),
        ("post forty-one", "post forty\u{2010}one"),
        ("50 lamps lit", "50\u{202F}lamps\u{2009}lit"),
        ("well…then she left", "well... then she left"),
        ("well...then she left", "well, then she left"),
        ("the lamp,room and stairs", "the lamp, room and stairs"),
        ("the lamp -- she said", "the lamp—she said"),
        ("in the U.S. then", "in the US then"),
        ("at 5 p.m. sharp", "at 5 pm sharp"),
        ("from 10-20 lamps", "from 10–20 lamps"),
        ("about 50 % of it", "about 50% of it"),
        ("it cost $ 50 then", "it cost $50 then"),
        ("she said lamp and left", "she said ‘lamp’ and left"),
        ("I keep the lamplighters' ledger said Tobias", "'I keep the lamplighters' ledger,' said Tobias"),
        ("the lamp room", "the (lamp) \"room\""),
        ("the lamp room", "# the **lamp** _room_"),
        ("caf\u{E9} on the row", "cafe\u{301} on the row"),
        ("lamp\u{AD}lighter came", "lamplighter came"),
        ("bring lamps and oil", "- bring lamps and oil"),
    ]) func aChangeOfPunctuationIsNotMarked(raw: String, cleaned: String) {
        #expect(marks(raw, cleaned) == [])
        #expect(marks(cleaned, raw) == [])
    }

    @Test func textWithoutSpacesIsComparedByTheCharacter() {
        #expect(marks("今日は霧が出た。", "今日は雨が出た") == ["霧>雨"])
        #expect(TranscriptCleanupCheck.tokens("今日はLamp").map(\.text) == ["今", "日", "は", "Lamp"])
    }

    @Test func wordsAreFoundWhereTheyStand() {
        #expect(TranscriptCleanupCheck.tokens("a—b c").map(\.text) == ["a", "b", "c"])
        #expect(TranscriptCleanupCheck.normalised("We’RE") == "we're")
        let text = "🔥 “Fifty” costs 50 % — that's J.R.R.Tolkien's, no?"
        let found = TranscriptCleanupCheck.tokens(text)
        #expect(found.map(\.text) == ["🔥", "Fifty", "costs", "50 %", "that's", "J.R.R", "Tolkien's", "no"])
        #expect(found.allSatisfy { (text as NSString).substring(with: $0.range) == $0.text })
    }
}

@Suite struct Cutting {
    /// Whatever is cut, nothing is added, lost or longer than asked for.
    private func pieces(_ text: String, _ words: Int, sourceLocation: SourceLocation = #_sourceLocation) -> [String] {
        let pieces = TranscriptCleanupCheck.pieces(of: text, words: words)
        #expect(pieces.joined() == text, sourceLocation: sourceLocation)
        #expect(pieces.allSatisfy { !$0.allSatisfy(\.isWhitespace) }, sourceLocation: sourceLocation)
        return pieces
    }

    @Test func aLongTranscriptIsCutAtSentenceEnds() {
        let pieces = pieces(Array(repeating: "One two three four five.", count: 10).joined(separator: " "), 12)
        #expect(pieces.count == 5 && pieces.allSatisfy { $0.split(separator: " ").count == 10 })
    }

    @Test func aLineBreakIsTheFirstChoiceAndStaysWithThePieceBeforeIt() {
        #expect(pieces("a b\nc d\ne f", 4) == ["a b\nc d\n", "e f"])
        #expect(pieces("a b\r\n\r\nc. d e f", 4) == ["a b\r\n\r\n", "c. d e f"])
        #expect(pieces("Title\na b c d e. f g h i j", 8) == ["Title\na b c d e. ", "f g h i j"])          // not a piece holding one word
    }

    @Test func numbersNamesAndLinksAreNotCutThrough() {
        let text = Array(repeating: "It cost $3.50 at tallowrow.example, or 1,800 in all, said J.R.R. Tobias.", count: 60).joined(separator: " ")
        for limit in [1, 2, 7, 13, 100] { #expect(pieces(text, limit).allSatisfy { !$0.hasSuffix("$3.") && !$0.hasSuffix("1,") }) }
    }

    @Test func aTextWithNoSentencesIsCutBetweenWords() {
        let pieces = pieces(words(5000).joined(separator: " "), 1800)
        #expect(pieces.map { $0.split(separator: " ").count } == [1800, 1800, 1400])
    }

    @Test func blankLinesNeverMakeAnEmptyPiece() {
        #expect(pieces(words(9).joined(separator: " ") + "\n\n\n" + "after", 3).count == 4)
        #expect(pieces("\n\n a b", 1) == ["\n\n a ", "b"])
        #expect(TranscriptCleanupCheck.pieces(of: "") == [] && TranscriptCleanupCheck.pieces(of: " \n ") == [])
    }

    @Test func textWithoutSpacesIsCutAfterItsOwnFullStop() {
        #expect(pieces("今日は霧。明日は雨。", 6) == ["今日は霧。", "明日は雨。"])
    }

    @Test func aPieceCutFromALongMemoIsStillTheSameWords() {
        let text = Array(repeating: "It cost $3.50, or 5% of 1,800, at 5:30.", count: 400).joined(separator: " ")
        let rejoined = TranscriptCleanupCheck.pieces(of: text, words: 500).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n\n")
        #expect(TranscriptCleanupCheck.judge(raw: text, cleaned: rejoined).edits.isEmpty)
    }
}

/// The same "random" numbers on every run, so a failure can be run again.
private struct Numbers: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state ^ (state >> 29) }
}

@Suite struct AnyText {
    @Test func noTextBreaksTheCheckOrLosesACharacter() {
        var numbers = Numbers(state: 41)
        let bits = ["lamp", "Row", "5", "3.5", " ", " ", " ", "\n", "\r\n", ".", ",", "'", "’", "‘", "-", "–", "—", "…", "$", "%", "+", "=", "#", "*", "~", "<", "\"", "(", "。", "今", "霧", "🔥", "👩‍👧", "🇫🇷", "5️⃣", "e\u{301}", "\u{301}", "\u{200B}", "\u{AD}", "ก", "ำ"]
        for _ in 0..<3000 {
            let text = (0..<Int.random(in: 0...30, using: &numbers)).map { _ in bits.randomElement(using: &numbers)! }.joined()
            let found = TranscriptCleanupCheck.tokens(text)
            #expect(found.allSatisfy { !$0.key.isEmpty && (text as NSString).substring(with: $0.range) == $0.text }, "\(text.debugDescription)")
            #expect(zip(found, found.dropFirst()).allSatisfy { NSMaxRange($0.range) <= $1.range.location }, "\(text.debugDescription)")
            #expect(TranscriptCleanupCheck.edits(raw: text, cleaned: text).isEmpty)
            let pieces = TranscriptCleanupCheck.pieces(of: text, words: Int.random(in: 1...6, using: &numbers))
            #expect(pieces.isEmpty || pieces.joined() == text, "\(text.debugDescription)")
        }
    }
}
