# voice-memo-kit

A Swift package that records a voice memo to a file the app owns, turns it into text on the device, and checks a cleaned-up transcript against what was said. Swift 6, Apple frameworks only, no other packages.

It has two products:

| Product | What it does | Runs on |
|---|---|---|
| `VoiceMemoKit` | records, transcribes, reads long recordings in pieces | macOS 14 and iOS 17 or later; Apple's current speech engine needs macOS 26 or iOS 26 |
| `TranscriptCheck` | compares a clean-up with the raw transcript, and cuts a long text into pieces | the same, and Linux |

## What it does not do

- It has no screens and no wording. Errors and refusals are enums; the app words them, names its files and decides what to keep.
- It does not clean up a transcript. `TranscriptCheck` compares a version that a language model or a person made with the raw one.
- It reads a finished recording. It gives no text while the person is still speaking, and it does not tell speakers apart.
- It has no pause button. If a phone call ends a recording, the file is kept and the recording does not go on by itself.
- It does not encrypt, upload or back up a recording.
- `VoiceMemoKit` does not run on Linux or Windows.

## Install

Add it to your `Package.swift`, and take the products you need:

```swift
dependencies: [
    .package(url: "https://github.com/Skeld-LLC/voice-memo-kit", exact: "0.2.2"),
],
targets: [
    .target(name: "MyApp", dependencies: [
        .product(name: "VoiceMemoKit", package: "voice-memo-kit"),
        .product(name: "TranscriptCheck", package: "voice-memo-kit"),
    ]),
]
```

In Xcode: File, Add Package Dependencies, then the same address. `VoiceMemoKit` uses Apple's `SpeechAnalyzer`, so building it needs Xcode 26 or later, also for an app that supports older systems.

## Checking a clean-up

```swift
import TranscriptCheck

let raw = "ines lit the first lamp on talo row before the fog came in from the harbor"
let cleaned = "Ines lit the first lamp on Tallow Row, before the fog came in from the harbor."

let verdict = TranscriptCleanupCheck.judge(raw: raw, cleaned: cleaned)
print(verdict.acceptable)                                         // true
for edit in verdict.edits { print(edit.raw, "→", edit.cleaned) }  // talo → Tallow

let summary = TranscriptCleanupCheck.judge(raw: raw, cleaned: "Ines lights lamps in the fog.")
if let refusal = summary.refusal { print(refusal) }               // changedTooMuch
```

The comma and the capitals are not marked: only changed words are. Each edit also says where it is in the cleaned text (`location` and `length`, as in `NSRange`), so an app can show it and let the person undo it.

`TranscriptCleanupCheck.pieces(of: text, words: 1800)` cuts a long transcript into pieces that each fit one request to a language model.

## Recording and transcribing

```swift
import Foundation
import TranscriptCheck
import VoiceMemoKit

@available(macOS 26.0, iOS 26.0, *)                                   // for AppleSpeechTranscriber; use AppleOnDeviceTranscriber before that
@MainActor func memo(in recordings: URL) async throws {
    let recorder = VoiceRecorder(fileNamePrefix: "Voice memo")        // the app's own name for its files
    recorder.onEndedByTheSystem = { /* a phone call, a microphone unplugged: the file is kept, call stop() to take it */ }
    try await recorder.start(in: recordings)                          // the system asks for the microphone the first time
    // the person speaks
    guard let file = recorder.stop() else { return }

    let engine = AppleSpeechTranscriber()
    let transcript = try await engine.transcribe(audioAt: file, locale: Locale(identifier: "en_US")) { step in
        print(step)                                                   // .gettingLanguageModel(0.4) if it has to be downloaded, then .reading(30, of: 120)
    }
    print(transcript.paragraphs)                                      // a new paragraph where the speaker paused 1.5 s or more
    if !transcript.unread.isEmpty { /* say which stretch of the recording has no text */ }

    let tidied = transcript.rawText                                   // put the text from a language model or a person here
    let verdict = TranscriptCleanupCheck.judge(raw: transcript.rawText, cleaned: tidied)
    if let refusal = verdict.refusal { print(refusal) }               // the app says it its own way
}
```

## What the app has to set up

Without the first two, the system stops an app the moment it asks. The package looks first and throws `.setupMissing` with the name of the key instead.

| Setting | Needed for |
|---|---|
| `NSMicrophoneUsageDescription` in Info.plist | recording |
| `NSSpeechRecognitionUsageDescription` in Info.plist | `AppleOnDeviceTranscriber` only; `AppleSpeechTranscriber` asks for nothing |
| `com.apple.security.device.audio-input` entitlement | recording in a sandboxed Mac app |
| `audio` in `UIBackgroundModes` | an iPhone app that should go on recording while the phone is locked |

On an iPhone the recorder sets up the shared audio session for speech while it records. Pass another `AudioSession` to change that, or nil if the app manages the session itself.

## Where the audio goes

- **This package has no network code.** It hands the audio to the engine the app chose, and to nothing else.
- **`AppleOnDeviceTranscriber` always sets `requiresOnDeviceRecognition`,** Apple's setting to [prevent a request from sending audio over the network](https://developer.apple.com/documentation/speech/sfspeechrecognitionrequest/requiresondevicerecognition). A language with no on-device model fails with `onDeviceUnavailable`. It never falls back to Apple's servers.
- **`AppleSpeechTranscriber` uses `SpeechAnalyzer`.** Apple says that its new model [operates entirely on the device](https://developer.apple.com/videos/play/wwdc2025/277/), and that the dictation model, used where the new one is missing, uses [the same models as `SFSpeechRecognizer` on the device](https://developer.apple.com/documentation/speech/dictationtranscriber).
- For both engines this rests on Apple's word. We have not watched the network traffic.
- **The language's model is downloaded from Apple** by the system, if the device does not have it. `AppleSpeechTranscriber` starts that download by itself.
- **Another engine may send the audio away.** An engine says so before it runs (`keepsAudioOnDevice`), and every `Transcript` carries the engine's name and `onDevice`. Both are the engine's own statement; the package can't check an engine that somebody else wrote.
- **Copies on the disk:** reading in pieces, or around a damaged stretch, writes copies of the recording or of parts of it to the app's temporary folder and deletes them afterwards. If the app is ended in between, they stay there until the system clears that folder.

## How it behaves

- **A long recording is read whole, or the app is told what is missing.** With `ChunkedTranscriber`, a piece that fails is tried again; if it still fails, the rest is read all the same and `Transcript.gaps` names the stretch and the reason. An error that every piece would meet, such as no connection, stops the reading; the text so far is kept and the rest is named as one gap. If `AppleSpeechTranscriber` stops on the way it is tried again too; if it still stops, the rest is read in pieces of 20 seconds.
- **A damaged stretch in the middle of a compressed file costs that stretch,** and not the text after it. One case is not covered: `AppleOnDeviceTranscriber` gives a recording of 55 seconds or less to Apple as it is.
- **The text is the engine's own.** `paragraphs` adds breaks where the speaker paused, and changes nothing else.
- **A finished recording is never deleted or replaced.** Each has a name of its own. `discard()` deletes only the recording in progress, never one that `stop()` has handed over. If the system ends a recording, the file is kept.
- **A recording is linear PCM in a CAF file** (mono, 22.05 kHz, about 2.6 MB a minute). The format was chosen so that a recording cut short by a crash can still be opened, which an unfinished AAC file can't. No test here ends an app in the middle of a recording.
- **What counts as a changed word.** `TranscriptCleanupCheck` marks every place the words changed. A changed apostrophe, hyphen, number or sign ("$50", "-5", "5%", "C++") counts. Punctuation, capitals and paragraph breaks do not and are not marked, so "polish" for "Polish" is not marked either.
- **When a clean-up is refused.** It changed more than 12 percent of the words, or the length by more than 6 percent (`changedTooMuch`), or more than 15 words in any 40 (`changedOnePassageTooMuch`), which is how a lost or rewritten passage shows in a long memo. Two changed words are always allowed, so a name can be corrected in a memo of five words. The app can set other `Limits`.
- **A version refused as `changedTooMuch` has no marks.** The comparison stops as soon as that is known.

## Engines

- `AppleSpeechTranscriber`: Apple's `SpeechAnalyzer`. The one to use on macOS 26 and iOS 26. It takes a whole recording in one go and asks no permission question. A device or language without the newer model is read with the dictation model, and `Transcript.engine` says so. The system lets an app reserve only so many languages (`mostLanguages`); one more gives `.tooManyLanguages`, and `release` gives one of `languagesInUse` back.
- `AppleOnDeviceTranscriber`: `SFSpeechRecognizer`, for older systems. It stops after about a minute of audio without an error (measured on macOS 15.8: a 2:48 memo came back with its first 165 of 580 words), so a recording of more than 55 seconds is read in pieces of about 45.
- `ChunkedTranscriber(engine) { recording, seconds in 45 }`: wraps any engine that takes only a short recording, such as a cloud service with a size limit. The closure says how long a piece should be, or nil for no pieces.
- Anything else that implements `Transcriber`. The package comes with no other engine. [WhisperKit](https://github.com/argmaxinc/argmax-oss-swift) (MIT license, checked on Dec 26, 2026) runs Whisper models on the device and could be wrapped; we have not tried it.

How well Apple's engines read one invented memo, spoken by a Mac's own voice, is in [docs/MEASUREMENTS.md](docs/MEASUREMENTS.md).

## Tests

- `swift test` on Linux runs the tests of `TranscriptCheck`. They pass with Swift 6.0 and 6.2. `.github/workflows/check.yml` runs them where GitHub Actions is turned on.
- `swift test` on a Mac also runs the tests of `VoiceMemoKit`. They use stand-ins for the microphone and for an engine, and say so.
- `scripts/check.sh` on a Mac with macOS 26 or later: all tests, the iPhone build, and `scripts/try-engine.sh`, which tries Apple's engine on real sound (pauses, silence, damaged files, one language too many, canceling). The sound is made by the Mac's own voice. Run it before tagging a version.
- `scripts/measure.sh` on such a Mac: an invented memo is spoken by the Mac's own voice, read by Apple's engine and compared with what was said.

Not covered by any of these: a real microphone recording, a phone call during one, and a real voice. Check them in your app.

## Design and changes

Why it works this way, what was tried and dropped, and the known limits: [docs/DESIGN.md](docs/DESIGN.md). What changed in each version: [CHANGELOG.md](CHANGELOG.md).

## License

Copyright Skeld LLC.

This package is under the Mozilla Public License 2.0. The full text is in `LICENSE`.

It contains no third-party code, sound or data. The memo text in `Tools/Measure/spoken.txt` and all text in the tests are invented.
