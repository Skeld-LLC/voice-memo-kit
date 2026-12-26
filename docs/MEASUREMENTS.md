# Measurements

## Apple's speech engine, Dec 22, 2026

`scripts/measure.sh` on a Mac with macOS 27.3. An invented memo of 580 words, 2 min 47 s, spoken by the Mac's own voice (Samantha) and saved as `VoiceRecorder` saves one. Run twice with the same words both times.

| Model | Word errors | Time to read |
|---|---|---|
| `SpeechTranscriber`, which `AppleSpeechTranscriber` uses | 51 of 580 (8.8%) | 2.5 s |
| `DictationTranscriber`, used where the newer model is missing | 71 of 580 (12.2%) | 8.8 s |
| `SFSpeechRecognizer` in pieces of 45 s, the old engine | 12.1% | 12 s |
| OpenAI `gpt-4o-transcribe`, for comparison | 2.2% | 9 s |

The last two rows are older. They were measured on Dec 6, 2026 on macOS 15.8, with the same words, in an app of ours, and were not repeated here. The last one is a cloud service: that invented memo was sent to OpenAI. This package has no code for it.

- The count is stricter than a reader: "1st" for "first", "41" for "forty one" and "harbor" for "harbour" are errors in it. With numbers and that spelling counted as right, the new engine's text has 17 errors in 570 words (3.0%). The other rows were not recounted.
- What it really got wrong is mostly names (Ines became Inez, Iness and Enes, Wren became Ren) and a few words ("every wig" for "every wick", "a scene wariness finds" for "a scene where Ines finds").
- It also sets capitals and periods well. The dictation model runs sentences together.
- Clean, even, synthetic speech and one memo. A real voice in a real room will probably do worse, and was not measured.

## A damaged file, Dec 22, 2026

The same invented memo as an m4a (2:47), with 3,000 random bytes in the middle of the file. macOS 27.3, version 0.2.1. Before 0.2.1 such a file gave no text for anything after the damage, and none at all if nothing was final yet when the reading stopped.

| | Undamaged | Damaged |
|---|---|---|
| Words heard, of 580 said | 571 | 570 |
| Counted wrong | 44 (7.6%) | 44 (7.6%) |
| Read in | 2.4 s | 4.3 s |
| `gaps` | none | 0.88 s at 1:21, `.audioUnreadable` |

One word was lost, and no noise was heard as words.
