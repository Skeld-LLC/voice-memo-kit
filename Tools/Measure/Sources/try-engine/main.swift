// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// try-engine <folder>: what the unit tests cannot show, because it needs Apple's engine and real sound. The sounds are made by scripts/try-engine.sh.
import AVFoundation
import Foundation
import Speech
import VoiceMemoKit

if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--join" {
    // --join <recording> <times> <out>: the same recording several times in a row, so that there is something long enough to cancel.
    let one = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[2])), sound = AVAudioPCMBuffer(pcmFormat: one.processingFormat, frameCapacity: AVAudioFrameCount(one.length))!
    try one.read(into: sound)
    let out = try AVAudioFile(forWriting: URL(fileURLWithPath: CommandLine.arguments[4]), settings: one.fileFormat.settings)
    for _ in 0..<(Int(CommandLine.arguments[3]) ?? 1) { try out.write(from: sound) }
    exit(0)
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let engine = AppleSpeechTranscriber(), english = Locale(identifier: "en_US")
var failures = 0

@MainActor func check(_ what: String, _ passed: Bool, _ detail: @autoclosure () -> String = "") {
    print("\(passed ? "PASS" : "FAIL") \(what)" + (passed ? "" : ": \(detail())"))
    if !passed { failures += 1 }
}
func read(_ name: String, _ locale: Locale = english) async -> Result<Transcript, TranscriptionError> {
    do { return .success(try await engine.transcribe(audioAt: folder.appendingPathComponent(name), locale: locale)) } catch { return .failure(error) }
}
func error(_ result: Result<Transcript, TranscriptionError>) -> TranscriptionError? { if case .failure(let error) = result { error } else { nil } }

_ = await read("word.caf")
let ready = await AppleSpeechTranscriber.readiness(for: english)
check("English is ready after a first use", ready == .ready, "\(ready)")

let paused = try? await read("pauses.caf").get()
check("three seconds of silence start a paragraph", paused?.paragraphs.components(separatedBy: "\n\n").count == 2, "\(paused?.paragraphs ?? "no text") \(paused?.segments.map { ($0.text, $0.start, $0.duration) } ?? [])")
check("the text is not changed by it", paused.map { $0.paragraphs.replacingOccurrences(of: "\n\n", with: " ") == $0.rawText } ?? false)
let m4a = try? await read("pauses.m4a").get()
check("an m4a is read as well", (m4a?.rawText.count ?? 0) > 40, m4a?.rawText ?? "no text")
let word = try? await read("word.caf").get()
check("a memo of a few words is read", word?.rawText.lowercased().contains("lamp") ?? false, word?.rawText ?? "no text")
let silence = await read("silence.caf")
check("silence is no speech", error(silence) == .noSpeech, "\(silence)")
for name in ["damaged.caf", "missing.caf"] {
    let result = await read(name)
    if case .audioUnreadable = error(result) { check("\(name) is unreadable", true) } else { check("\(name) is unreadable", false, "\(result)") }
}
let unknown = await read("word.caf", Locale(identifier: "tlh"))
check("a language it does not know is not supported", error(unknown) == .languageNotSupported("tlh"), "\(unknown)")

// A file with a hole in it: whatever the engine makes of the hole, the words before it are kept, and the ones after it are read or named as missing.
let hole = await read("hole.m4a")
if case .success(let t) = hole {
    let text = t.rawText.lowercased()
    check("a damaged stretch does not cost the words before it", text.contains("ledger"), t.rawText)
    check("what comes after it is read, or is named", text.contains("tonight") || !t.unread.isEmpty, "\(t.rawText) \(t.gaps)")
    print("     (\(t.gaps.isEmpty ? "all of it was read" : "\(t.gaps)"))")
} else { check("a damaged stretch does not cost the words before it", false, "\(hole)") }

// One language too many. Reserving a language does not download it; only the ones reserved here are given back.
let had = Set(await AppleSpeechTranscriber.languagesInUse.map { $0.identifier(.bcp47) })
var names = Set<String>(), spare: [Locale] = []
for locale in await SpeechTranscriber.supportedLocales where !had.contains(locale.identifier(.bcp47)) && names.insert(locale.identifier(.bcp47)).inserted {
    if await AppleSpeechTranscriber.readiness(for: locale) != .ready { spare.append(locale) }
}
var added: [Locale] = []
while await AppleSpeechTranscriber.languagesInUse.count < AppleSpeechTranscriber.mostLanguages, spare.count > 1 {
    let next = spare.removeFirst()
    if (try? await AssetInventory.reserve(locale: next)) == true { added.append(next) }
}
let inUse = await AppleSpeechTranscriber.languagesInUse
if let one = spare.last, inUse.count >= AppleSpeechTranscriber.mostLanguages {
    let result = await read("word.caf", one)
    if case .tooManyLanguages = error(result) { check("language \(inUse.count + 1) of \(inUse.count) is one too many", true) } else { check("language \(inUse.count + 1) of \(inUse.count) is one too many", false, "\(result)") }
} else { print("SKIP one language too many: this Mac allows \(AppleSpeechTranscriber.mostLanguages), and it does not have so many that are not downloaded yet") }
for locale in added { check("\(locale.identifier) is given back", await AppleSpeechTranscriber.release(locale)) }
let left = Set(await AppleSpeechTranscriber.languagesInUse.map { $0.identifier(.bcp47) })
check("the languages in use are the ones from before", left == had, "\(left) and not \(had)")

let began = Date()
let long = Task { await read("long.caf") }
try await Task.sleep(for: .milliseconds(500))
long.cancel()
let stopped = await long.value
check("cancelling stops it at once", error(stopped) == .cancelled && Date().timeIntervalSince(began) < 3, "\(stopped) after \(Date().timeIntervalSince(began)) s")
let again = await read("word.caf")
check("and the next recording is read as usual", (try? again.get()) != nil, "\(again)")

print(failures == 0 ? "all passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
