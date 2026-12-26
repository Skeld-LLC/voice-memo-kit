// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

extension TranscriptCleanupCheck {
    /// Cuts a long transcript into pieces of at most `words` words, so each piece fits one request. Nothing is added or left out: `pieces.joined()` is the text.
    ///
    /// A piece ends at a line break, else after a sentence, else between two words, and the white space there stays with the piece before the cut. A text with
    /// no words gives no pieces.
    public static func pieces(of text: String, words limit: Int = 1800) -> [String] {
        let limit = max(1, limit)
        /// How good a place to cut is. A better kind is taken if it leaves the piece at least half full, so a heading near the start does not become a piece of its own.
        enum Place: Int { case word, sentence, line }
        var out: [String] = []
        var start = text.startIndex
        var count = 0                                                       // words since `start`
        var places: [Place: (at: String.Index, count: Int)] = [:]           // the last place of each kind since `start`
        var gap: Place = .word                                              // what stands before the next word
        var inWord = false, wasAlone = false, afterSentence = false

        func cut(at place: (at: String.Index, count: Int)) {
            out.append(String(text[start..<place.at]))
            start = place.at; count -= place.count
            places = places.compactMapValues { $0.at > place.at ? ($0.at, $0.count - place.count) : nil }
        }

        for i in text.indices {
            let c = text[i]
            if c.isWhitespace || c == "\u{200B}" {
                if c.isNewline { gap = .line } else if gap != .line, afterSentence { gap = .sentence }
                inWord = false
                continue
            }
            let alone = c.unicodeScalars.first!.standsAlone
            if !inWord || alone || (wasAlone && (c.isLetter || c.isNumber)) {
                if inWord, alone, afterSentence { gap = .sentence }         // no space follows 。
                if count > 0 { places[gap] = (i, count) }
                if count == limit {
                    let good = [Place.line, .sentence].compactMap { places[$0] }
                    cut(at: good.first { $0.count * 2 >= limit } ?? good.first ?? places[.word] ?? (i, count))
                }
                count += 1; gap = .word
            }
            inWord = true; wasAlone = alone
            if ".?!…。！？".contains(c) { afterSentence = true }
            else if !"\"'”’»)]」』）".contains(c) { afterSentence = false }     // a closing quote or bracket still belongs to the sentence
        }
        if count > 0 { out.append(String(text[start...])) }
        return out
    }
}
