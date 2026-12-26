// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// measure <recording> <what was said.txt> [newest|dictation]: reads the recording with Apple's current engine and counts the words it got wrong.
import Foundation
@testable import VoiceMemoKit

let arguments = CommandLine.arguments
guard arguments.count >= 3, let said = try? String(contentsOfFile: arguments[2], encoding: .utf8) else { print("measure <recording> <what was said.txt> [newest|dictation]"); exit(2) }

/// Letters and digits only, lower case, "forty-one" as two words: the same count for every row in docs/MEASUREMENTS.md, so the numbers can be compared.
func words(_ text: String) -> [String] {
    text.lowercased().replacingOccurrences(of: "’", with: "'").split { !($0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "'") }.map(String.init)
}

/// The fewest words that must be put in, taken out or replaced to turn one into the other.
func distance(_ a: [String], _ b: [String]) -> Int {
    var row = Array(0...b.count)
    for (i, x) in a.enumerated() {
        var diagonal = row[0]
        row[0] = i + 1
        for (j, y) in b.enumerated() { (diagonal, row[j + 1]) = (row[j + 1], min(row[j + 1] + 1, row[j] + 1, diagonal + (x == y ? 0 : 1))) }
    }
    return row[b.count]
}

let english = Locale(identifier: "en_US")
let engine = AppleSpeechTranscriber(dictationOnly: arguments.count > 3 && arguments[3] == "dictation")
do {
    let t = try await engine.transcribe(audioAt: URL(fileURLWithPath: arguments[1]), locale: english) { step in
        if case .gettingLanguageModel(let share) = step { print(String(format: "getting the language model: %.0f%%", share * 100)) }
    }
    let spoken = words(said), heard = words(t.rawText), wrong = distance(spoken, heard)
    print("engine: \(t.engine), on this device: \(t.onDevice), segments: \(t.segments.count), gaps: \(t.gaps)")
    print("words said \(spoken.count), heard \(heard.count), wrong \(wrong), word error rate \(String(format: "%.1f%%", 100 * Double(wrong) / Double(max(spoken.count, 1))))")
    print(String(format: "audio %.1f s, read in %.1f s", t.audioSeconds, t.processingSeconds))
    print("last word at \(String(format: "%.1f", t.segments.last.map { $0.start + $0.duration } ?? 0)) s, paragraphs keep the text: \(words(t.paragraphs) == heard)")
    print("---\n\(t.paragraphs)")
} catch { print("FAILED: \(error)"); exit(1) }
