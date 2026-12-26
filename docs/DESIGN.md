# Design

Why the package works the way it does, what was considered and dropped, and what its limits are.

## Two products

`TranscriptCheck` needs no Apple framework. An app that only checks text does not link audio and speech, and the tests of that part run on Linux. `VoiceMemoKit` does not re-export it, so an app that wants both imports both.

## Two Apple engines, and the app chooses

- `AppleSpeechTranscriber` uses `SpeechAnalyzer` with `SpeechTranscriber`, and `DictationTranscriber` where a device or language lacks the newer model. It is given a whole recording at once and asks for no permission. How it did on one memo is in [MEASUREMENTS.md](MEASUREMENTS.md).
- `AppleOnDeviceTranscriber` uses `SFSpeechRecognizer`. It stays because the package supports macOS 14 and iOS 17, which do not have `SpeechAnalyzer`.
- There is no hidden switch between the two, because they ask different things of the person.
- The language's model is downloaded from Apple by the system. `transcribe` starts that by itself and reports it, so an app that does nothing about it still works.
- Apple lets an app reserve only so many languages. The package does not give one back by itself, because it can't know which one the person still needs.

## A long recording

- `ChunkedTranscriber` wraps any engine that takes only a short recording. Each cut is made in the quietest tenth of a second in the last eight seconds before the target length, so it lands in a pause where there is one.
- A piece that fails is tried twice in all. Then the rest is read, and `Transcript.gaps` names the stretch and the reason.
- An error that every piece would meet (no permission, no connection, a refused key) stops the reading at once, and what was read is kept.
- `TranscriptionError` tells the kinds apart: `.failed` may work the next time; `.refused` will not for this piece, so it is not sent twice; `.unavailable` will not for any piece until something changes.
- A silent piece is listed as `.noSpeech` but is not in `unread`. Apple's current engine reads in one go and passes over silence without saying so, so silence is listed only where a recording was read in pieces.
- If `AppleSpeechTranscriber` stops at the same place twice, the rest is read in pieces of 20 seconds. They are short because the first one begins where the trouble is and may be lost. Skipping a stretch and then reading on in one go was considered and dropped: it writes the rest of a long recording again for every stop. We know of no real recording on which Apple's engine stops this way. It has only been seen with the stand-in engine of the tests.

## A damaged file

macOS stops reading a compressed recording where its bytes are damaged, although it can read it again seconds later. So the engine is given a copy that is silent at the damaged places. The rest is read with the right times, and the places are named as `.audioUnreadable`. This is done only after a reading has failed. A file from this package's own recorder is not compressed, so it has no packets that can fail to decode.

## The text is never rebuilt

Paragraphs were once put together from single words with spaces between them. That made "41" into "4 1" and put spaces into Japanese. Now the text is the engine's, and the times of the words only say where a break goes. A break never lands inside a word or a number.

Cutting a long text for a language model follows the same rule. It cuts only where white space already is, or between characters in a language without spaces, and the pieces joined are the text, character for character. A text with no sentences is cut between words, so no piece is longer than asked for.

## What counts as a changed word

- Signs that carry meaning belong to the word: currency, minus, percent, a leading decimal point, "C++", "R&D", a "+" between numbers, and an emoji. So do the apostrophes of "'cause" and "lamplighters'".
- An apostrophe is a quotation mark only if the quotation is closed in the same paragraph. This can take "'cause the lamplighters' lamp" for a quotation, which leaves one apostrophe unmarked. The other choice, marking every single quotation mark that a clean-up adds, would bury the real changes.
- These are not changes: look-alike hyphens and spaces, dashes, ellipses, "U.S." for "US", "50 %" for "50%".
- Languages written without spaces are compared by the character.
- Capitals are not word changes. A raw transcript has few capitals, and marking them would mark every sentence.

## The limits of a clean-up

- At most 12 percent of the words may change, and the length by at most 6 percent. In one clean-up that we measured, of a transcript that needed real work, 42 of 572 words changed (7.3 percent).
- Those two limits alone failed at both ends: no word could be corrected in a memo of 8 words or fewer, and 360 lost words in a row passed in a memo of 6,000. So two changed words are always allowed, and at most 15 may change in any 40 in a row. In the clean-up we measured about 3 in 40 changed.
- An app can pass its own `Limits`.
- The check looks at the lengths first, and stops comparing once the changes are over the limit. Comparing everything first took 1.3 GB for two texts of 9,000 different words, and an answer from a language model can be any text of any length.

## The recorder

- `discard()` deletes only the recording in progress. After `stop()` the file is the app's.
- A file name is never used twice, and it is in the person's own time, not UTC.
- `stop()` during the microphone question calls the start off. A second `start` is refused with `.alreadyStarted`.
- An interruption ends the recording and keeps the file. Going on after a phone call was considered and left to the app, because it would have to be said on screen.
- If Info.plist has no text for the microphone, or for the older engine's speech recognition, the package throws `.setupMissing` instead of letting the system end the app.

## Tests use stand-ins, and say so

The recorder and the reading in pieces are tested with a stand-in microphone and a stand-in engine, behind small internal protocols. What only a device can show (a real recording, a phone call during one, a real voice) is not claimed by the tests.

## Known limits

- "polish" for "Polish" is not marked, because capitals are not word changes.
- Two changed words are always allowed, so a memo of one or two words can be replaced completely and still pass. Its changes are marked.
- A version refused as `.changedTooMuch` has no marks, and `wordsChanged` is then the least it can be.
- `keepsAudioOnDevice` and `onDevice` are the engine's own statement. `ChunkedTranscriber` takes `onDevice` from `keepsAudioOnDevice` when it reads in pieces, and does not look at what the engine says for a single piece.
- `AppleOnDeviceTranscriber` gives a recording of 55 seconds or less to Apple as it is, so the copy that is silent at damaged places is not made for it.
- Apple's engines were measured on one memo in a synthetic voice, in English. A real voice in a real room was not measured.
