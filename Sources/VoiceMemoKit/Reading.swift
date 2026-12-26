// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// What one pass over a recording gave.
struct Reading: Sendable {
    struct Phrase: Sendable {
        var text: String
        var start: TimeInterval
        var end: TimeInterval
        var segments: [TranscriptSegment]
    }
    var phrases: [Phrase] = []
    /// How far into the recording it came, in seconds.
    var readTo: TimeInterval = 0
    /// Why it stopped early, in the system's words.
    var failure: String?

    func transcript(engine: String, locale: String, audioSeconds: TimeInterval, processingSeconds: TimeInterval) throws(TranscriptionError) -> Transcript {
        // The engine puts the space between two phrases into the text itself, where the language has one; `joined` adds it only if it is missing.
        let text = Transcript.joined(phrases.map(\.text))
        if text.isEmpty { throw failure.map { .failed($0) } ?? .noSpeech }
        let left = max(0, audioSeconds - readTo)
        let gaps = failure.map { left > 0 ? [Transcript.Gap(start: readTo, duration: left, reason: .failed($0))] : [] } ?? []
        return Transcript(segments: phrases.flatMap(\.segments), rawText: text, engine: engine, onDevice: true, locale: locale, audioSeconds: audioSeconds,
                          processingSeconds: processingSeconds, gaps: gaps)
    }
}
