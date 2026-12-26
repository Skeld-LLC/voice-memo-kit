// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import TranscriptCheck

/// One stretch of recognized speech with where it sits in the audio.
public struct TranscriptSegment: Sendable, Equatable {
    public var text: String
    public var start: TimeInterval
    public var duration: TimeInterval
    /// How sure the engine was, 0 to 1. nil when it does not say.
    public var confidence: Float?
    public init(text: String, start: TimeInterval, duration: TimeInterval, confidence: Float? = nil) {
        self.text = text; self.start = start; self.duration = duration; self.confidence = confidence
    }
}

/// A raw transcript: exactly what the engine heard, before any clean-up.
public struct Transcript: Sendable, Equatable {
    /// A stretch of the recording with no text, and why: `.noSpeech` for a silent one, anything else for one the engine could not read.
    public struct Gap: Sendable, Equatable {
        public var start: TimeInterval
        public var duration: TimeInterval
        public var reason: TranscriptionError
        public init(start: TimeInterval, duration: TimeInterval, reason: TranscriptionError) { self.start = start; self.duration = duration; self.reason = reason }
    }

    /// Where the engine's words sit in the audio, in order. Empty if the engine gives no times.
    public var segments: [TranscriptSegment]
    /// The engine's own text, with its punctuation.
    public var rawText: String
    /// Which engine made it, for example "apple-speechanalyzer-on-device".
    public var engine: String
    /// Whether the audio stayed on this device, as the engine says. Nothing here checks an engine that somebody else wrote.
    public var onDevice: Bool
    public var locale: String
    public var audioSeconds: TimeInterval
    public var processingSeconds: TimeInterval
    /// The stretches that gave no text, in order. A silent one is listed only where a recording was read in pieces and a whole piece was silent. An engine that
    /// reads in one go (`AppleSpeechTranscriber`) passes over silence without a word; the times of the segments show it.
    public var gaps: [Gap]
    /// The stretches the engine could not read. If there are any, the text is not the whole recording, and the app should say so.
    public var unread: [Gap] { gaps.filter { $0.reason != .noSpeech } }

    public init(segments: [TranscriptSegment], rawText: String, engine: String, onDevice: Bool, locale: String, audioSeconds: TimeInterval, processingSeconds: TimeInterval, gaps: [Gap] = []) {
        self.segments = segments; self.rawText = rawText; self.engine = engine; self.onDevice = onDevice; self.locale = locale
        self.audioSeconds = audioSeconds; self.processingSeconds = processingSeconds; self.gaps = gaps
    }

    /// Readable paragraphs: a new paragraph where the speaker paused for a second and a half or more.
    public var paragraphs: String { paragraphs(pause: 1.5) }

    /// The engine's own text (`rawText`), with a paragraph break wherever the segments show a pause of at least `pause` seconds. The times are used only to
    /// find the breaks; not a character of the text is rebuilt from the segments, which are often cut inside a number ("4", "1") or have no spaces (Japanese).
    public func paragraphs(pause: TimeInterval) -> String {
        var out = ""
        var paragraph = rawText.startIndex, cursor = rawText.startIndex        // where this paragraph starts, and where the last segment found ends
        var lastEnd: TimeInterval?
        var missed = 0
        for segment in segments {
            let words = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { continue }
            let paused = lastEnd.map { segment.start - $0 >= pause } ?? false
            lastEnd = segment.start + segment.duration
            // A segment stands right after the one before it. One that is not in the text is passed over, and the next is looked for a little further on.
            let reach = rawText.index(cursor, offsetBy: missed + words.count + 20, limitedBy: rawText.endIndex) ?? rawText.endIndex
            guard let found = rawText.range(of: words, range: cursor..<reach) else { missed += words.count + 1; continue }
            var start = found.lowerBound
            while start > cursor, "\"'“‘«„(（「『[¿¡".contains(rawText[rawText.index(before: start)]) { start = rawText.index(before: start) }
            if paused, start > paragraph, Self.isBetweenWords(start, in: rawText) {
                out += rawText[paragraph..<start].trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n"
                paragraph = start
            }
            cursor = found.upperBound; missed = 0
        }
        return out + (out.isEmpty ? String(rawText[paragraph...]) : rawText[paragraph...].trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func isBetweenWords(_ i: String.Index, in text: String) -> Bool {
        let before = text[text.index(before: i)]
        return before.isWhitespace || before.isWrittenWithoutSpaces || text[i].isWrittenWithoutSpaces
    }

    /// Texts read one after another, as one: with a space between two of them where the language has one.
    static func joined(_ texts: [String]) -> String {
        texts.reduce(into: "") { out, text in
            let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let next = text.first else { return }
            if let last = out.last, !last.isWrittenWithoutSpaces, !next.isWrittenWithoutSpaces { out += " " }
            out += text
        }
    }
}

extension Character {
    /// Chinese, Japanese, Thai and the like, and their punctuation.
    var isWrittenWithoutSpaces: Bool { unicodeScalars.first!.standsAlone && !unicodeScalars.first!.properties.isEmojiPresentation || "。、！？「」『』（）・".contains(self) }
}
