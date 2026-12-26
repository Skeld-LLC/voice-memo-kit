# Changelog

0.2.2 is the first public version. The versions before it were used only inside our own apps and can't be downloaded. Their entries stay because the reasons behind the code are in them. More of those reasons are in [docs/DESIGN.md](docs/DESIGN.md).

## 0.2.2 (Dec 26, 2026)

- The first public version, under the Mozilla Public License 2.0.
- The code is the same as in 0.2.1, apart from the license notice at the top of each file and the wording of some comments. No test was changed or removed.
- README: how to install the package, what it does not do, where the audio goes, an example that needs no Mac, and the license. The other example now names the systems it needs; without that it did not compile for an app that supports older ones.
- Comments and README no longer say more than is known about a recording cut short by a crash, or about Apple's engines and the network.
- New: this file and `docs/DESIGN.md`.
- The test workflow covers pull requests too.

## 0.2.1 (Dec 22, 2026)

Fixes for 0.2.0.

- **Changed for apps: one more error.** Apple lets an app reserve only so many languages. One too many came out as "the model was not downloaded", which sends the person to look for a connection. It is now `TranscriptionError.tooManyLanguages`, and an app can list its languages (`languagesInUse`) and give one back (`release`). An app that lists every `TranscriptionError` has one more to word.
- **An engine that stops at the same place twice no longer costs everything after it.** `AppleSpeechTranscriber` read a recording twice and then gave up. Now the rest is read in pieces of 20 seconds, each tried twice.
- **A compressed recording with damaged bytes in the middle gives its text.** Before, nothing after the damage was read, and at times nothing before it either. Now the engine is given a copy that is silent at the damaged places, and those places are named as `.audioUnreadable`.
- **`judge` looks at the lengths first and stops once the changes are over the limit.** Before, it compared both texts word by word first, which took 1.3 GB for two texts of 9,000 different words. The answer is the same for every text. A version refused as `.changedTooMuch` no longer has marks, and `wordsChanged` is then the least it can be.
- Tests with a stand-in engine and with random texts for these, and `scripts/try-engine.sh` for Apple's engine on a Mac.

## 0.2.0 (Dec 22, 2026)

Fixes for 0.1.0. It breaks the interface of 0.1.0: names, error cases, and one more requirement on an engine.

- **Apple's current engine.** `AppleSpeechTranscriber` uses `SpeechAnalyzer`, for macOS 26 and iOS 26. `AppleOnDeviceTranscriber` stays for older systems.
- **One bad piece no longer costs the rest of a recording.** `ChunkedTranscriber` tries a piece that fails once more, reads the rest all the same, and names the stretch in `Transcript.gaps`.
- **Errors say what to do next.** `.failed` may work the next time, `.refused` will not for this piece, `.unavailable` will not for any piece until something changes.
- **`paragraphs` no longer rebuilds the text from single words.** That made "41" into "4 1" and put spaces into Japanese.
- **Signs count as part of a word:** currency, minus, percent, "C++", "R&D", an emoji, and the apostrophes of "'cause" and "lamplighters'". Languages written without spaces are compared by the character.
- **New limits for a clean-up.** Two changed words are always allowed, and at most 15 words may change in any 40 in a row. Before, no word could be corrected in a memo of 8 words or fewer, and 360 lost words in a row passed in a memo of 6,000. An app can pass its own `Limits`.
- **Cutting a long text adds nothing and loses nothing.** `pieces(of:)` put a space after every period, so "$3.50" became "$3. 50".
- **The recorder:** `discard()` deletes only the recording in progress, a file name is never used twice and is in the person's own time, a second `start` is refused, `stop()` during the microphone question calls the start off, and an interruption ends the recording and keeps the file. If a text is missing from Info.plist the package throws `.setupMissing`.
- **Two products.** `TranscriptCheck` needs no Apple framework, and its tests run on Linux.

## 0.1.0 (Dec 13, 2026)

- The first version: the recorder, the transcription on the device, the reading in pieces and the clean-up check, until then part of an app of ours.
