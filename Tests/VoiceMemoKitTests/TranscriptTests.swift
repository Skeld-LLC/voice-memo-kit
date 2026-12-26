// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every text here is invented.
import Foundation
import Testing
@testable import VoiceMemoKit

private func transcript(_ rawText: String, _ segments: [(String, TimeInterval, TimeInterval)]) -> Transcript {
    Transcript(segments: segments.map { TranscriptSegment(text: $0.0, start: $0.1, duration: $0.2) }, rawText: rawText, engine: "stand-in", onDevice: true, locale: "en_US", audioSeconds: 7, processingSeconds: 0.1)
}

@Suite struct Paragraphs {
    @Test func aPauseStartsAParagraphAndTheWordsStayTheEngines() {
        let t = transcript("Tobias keeps the ledger. Post forty-one is dark.", [("Tobias keeps", 0, 1), ("the ledger.", 1, 1), ("Post forty-one", 5, 1), ("is dark.", 6, 1)])
        #expect(t.paragraphs == "Tobias keeps the ledger.\n\nPost forty-one is dark.")
        #expect(t.paragraphs(pause: 4) == t.rawText)
        #expect(transcript("Just text.", []).paragraphs == "Just text.")
    }

    @Test func aNumberGivenInTwoSegmentsIsNotPulledApart() {
        #expect(transcript("Post 41 is dark.", [("Post", 0, 1), ("4", 1, 0.2), ("1", 1.2, 0.2), ("is", 1.4, 1), ("dark", 2.4, 1)]).paragraphs == "Post 41 is dark.")
        #expect(transcript("Post 41 is dark.", [("Post", 0, 1), ("4", 1, 0.2), ("1", 4, 0.2), ("is", 4.4, 1), ("dark", 8, 1)]).paragraphs == "Post 41 is\n\ndark.")
    }

    @Test func japaneseGetsNoSpaces() {
        #expect(transcript("今日は霧。明日は雨。", [("今日は", 0, 1), ("霧", 1, 1), ("明日は", 5, 1), ("雨", 6, 1)]).paragraphs == "今日は霧。\n\n明日は雨。")
        #expect(Transcript.joined(["今日は霧。", "明日は雨。"]) == "今日は霧。明日は雨。")
        #expect(Transcript.joined([" one ", "", "two"]) == "one two")
    }

    @Test func aQuotationMarkGoesWithTheWordItOpens() {
        #expect(transcript("She said “lamp” twice.", [("She", 0, 1), ("said", 1, 1), ("lamp", 5, 1), ("twice", 6, 1)]).paragraphs == "She said\n\n“lamp” twice.")
    }

    @Test func aSegmentThatIsNotInTheTextCostsNothing() {
        let t = transcript("Tobias keeps the ledger. Post 41 is dark.", [("Tobias", 0, 1), ("keeps", 1, 1), ("the", 2, 0.2), ("ledger", 2.2, 1), ("Post", 6, 1), ("forty", 7, 0.3), ("one", 7.3, 0.3), ("is", 7.6, 0.3), ("dark", 12, 1)])
        #expect(t.paragraphs == "Tobias keeps the ledger.\n\nPost 41 is\n\ndark.")
    }
}

@Suite struct ReadingsByAppleSpeech {
    private let phrases = [
        Reading.Phrase(text: "Tobias keeps the ledger.", start: 0, end: 2, segments: [TranscriptSegment(text: "Tobias keeps the ledger.", start: 0, duration: 2)]),
        Reading.Phrase(text: " Post 41 is dark.", start: 6, end: 8, segments: [TranscriptSegment(text: " Post 41 is dark.", start: 6, duration: 2)]),
    ]

    @Test func phrasesBecomeOneText() throws {
        let t = try Reading(phrases: phrases, readTo: 9).transcript(engine: "stand-in", locale: "en_US", audioSeconds: 9, processingSeconds: 1)
        #expect(t.rawText == "Tobias keeps the ledger. Post 41 is dark." && t.gaps.isEmpty && t.onDevice)
        #expect(t.paragraphs == "Tobias keeps the ledger.\n\nPost 41 is dark.")
    }

    @Test func whatWasHeardBeforeAFailureIsKeptAndTheRestIsNamed() throws {
        let t = try Reading(phrases: phrases, readTo: 8, failure: "stopped").transcript(engine: "stand-in", locale: "en_US", audioSeconds: 20, processingSeconds: 1)
        #expect(t.unread == [Transcript.Gap(start: 8, duration: 12, reason: .failed("stopped"))])
        #expect(throws: TranscriptionError.failed("stopped")) { try Reading(failure: "stopped").transcript(engine: "", locale: "", audioSeconds: 20, processingSeconds: 1) }
        #expect(throws: TranscriptionError.noSpeech) { try Reading(readTo: 20).transcript(engine: "", locale: "", audioSeconds: 20, processingSeconds: 1) }
    }
}
