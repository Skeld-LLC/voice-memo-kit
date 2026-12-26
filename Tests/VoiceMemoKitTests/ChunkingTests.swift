// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import Foundation
import Testing
@testable import VoiceMemoKit

@Suite struct Chunking {
    @Test(arguments: [16_000, 22_050, 44_100, 11_025, 8_000]) func aLongRecordingIsCutInTheQuietNearEachTarget(rate: Double) throws {
        let folder = try TemporaryFolder()
        let url = try folder.sound(seconds: 300, rate: rate)
        #expect(abs(AudioChunker.duration(of: url) - 300) < 0.01)
        let pieces = try AudioChunker.plan(url, targetSeconds: 45)
        #expect(pieces.count >= 7 && pieces[0].start == 0)
        for piece in pieces.dropFirst() { #expect(piece.start.truncatingRemainder(dividingBy: 10) > 9.5, "a cut in the sound, at \(piece.start)") }
        for piece in pieces.dropLast() { #expect(piece.duration >= 37 && piece.duration <= 45.11) }
        #expect(zip(pieces, pieces.dropFirst()).allSatisfy { $0.frames.upperBound == $1.frames.lowerBound })
        #expect(pieces.last!.frames.upperBound == AVAudioFramePosition(300 * rate))
    }

    @Test func thePiecesPutTogetherAreTheWholeRecording() throws {
        let folder = try TemporaryFolder(), out = try TemporaryFolder()
        let url = try folder.sound(seconds: 130)
        let pieces = try AudioChunker.split(url, into: out.url, targetSeconds: 45)
        #expect(out.names == ["piece-0000.wav", "piece-0001.wav", "piece-0002.wav"])
        #expect(try pieces.reduce(0) { try $0 + AVAudioFile(forReading: $1.url).length } == 130 * 16_000)
    }

    @Test(arguments: [0, 0.1, 1, 5, 8, 15]) func aShortTargetWorksToo(target: Double) throws {
        let folder = try TemporaryFolder()
        let pieces = try AudioChunker.plan(try folder.sound(seconds: 40), targetSeconds: target)
        #expect(pieces.allSatisfy { $0.duration > 0.4 && $0.duration <= max(1, target) * 1.5 + 0.2 })
        #expect(abs(pieces.reduce(0) { $0 + $1.duration } - 40) < 0.001)
    }

    @Test func aShortRecordingIsOnePiece() throws {
        let folder = try TemporaryFolder()
        let url = try folder.sound(seconds: 20)
        #expect(try AudioChunker.plan(url, targetSeconds: 45).map(\.duration) == [20])
        #expect(try AudioChunker.plan(url, targetSeconds: .infinity).count == 1)
        #expect(AudioChunker.duration(of: URL(fileURLWithPath: "/nonexistent.caf")) == 0)
        #expect(throws: AudioChunker.Failure.self) { try AudioChunker.plan(URL(fileURLWithPath: "/nonexistent.caf"), targetSeconds: 45) }
    }
}

/// A STAND-IN engine: it hears nothing, and answers each piece with what the test says.
private final class StandInEngine: Transcriber, @unchecked Sendable {
    let engineName = "stand-in", keepsAudioOnDevice = true
    private let lock = NSLock()
    private var asked: [String: Int] = [:]
    private let answer: @Sendable (_ piece: Int, _ attempt: Int) async throws(TranscriptionError) -> [TranscriptSegment]
    init(_ answer: @escaping @Sendable (_ piece: Int, _ attempt: Int) async throws(TranscriptionError) -> [TranscriptSegment]) { self.answer = answer }
    var timesAsked: Int { lock.withLock { asked.values.reduce(0, +) } }

    func transcribe(audioAt url: URL, locale: Locale, progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) -> Transcript {
        let name = url.lastPathComponent, attempt = lock.withLock { asked[name, default: 0] += 1; return asked[name]! }
        let segments = try await answer(Int(name.filter(\.isNumber)) ?? -1, attempt)
        return Transcript(segments: segments, rawText: segments.map(\.text).joined(separator: " "), engine: engineName, onDevice: true, locale: locale.identifier, audioSeconds: 1, processingSeconds: 0)
    }
}

@Suite struct ReadingInPieces {
    private let locale = Locale(identifier: "en_US")
    private static func word(_ i: Int) -> [TranscriptSegment] { [TranscriptSegment(text: "word\(i)", start: 1, duration: 1)] }

    /// 130 seconds, read as three pieces.
    private func read(_ engine: StandInEngine, progress: (@Sendable (TranscriptionProgress) -> Void)? = nil) async throws -> Transcript {
        let folder = try TemporaryFolder()
        return try await ChunkedTranscriber(engine) { _, _ in 45 }.transcribe(audioAt: try folder.sound(seconds: 130), locale: locale, progress: progress)
    }

    @Test func theTextIsJoinedInOrderWithTheTimesOfTheWholeRecording() async throws {
        let seen = Seen()
        let t = try await read(StandInEngine { i, _ in Self.word(i) }) { seen.add($0) }
        #expect(t.rawText == "word0 word1 word2" && t.gaps.isEmpty && t.engine == "stand-in" && abs(t.audioSeconds - 130) < 0.01)
        #expect(t.segments[0].start == 1 && t.segments[1].start > 38 && t.segments[2].start > 76)
        #expect(t.paragraphs == "word0\n\nword1\n\nword2")
        let ends = seen.all.compactMap { if case .reading(let s, let total) = $0, abs(total - 130) < 0.01 { s } else { nil } }
        #expect(ends.count == 3 && ends == ends.sorted() && abs(ends[2] - 130) < 0.01)
    }

    @Test func aPieceThatFailsOnceIsTriedAgain() async throws {
        let engine = StandInEngine { (i, attempt) throws(TranscriptionError) in if i == 1, attempt == 1 { throw .failed("busy") }; return Self.word(i) }
        let t = try await read(engine)
        #expect(t.rawText == "word0 word1 word2" && t.gaps.isEmpty && engine.timesAsked == 4)
    }

    @Test func aPieceThatKeepsFailingCostsOnlyItself() async throws {
        let engine = StandInEngine { (i, _) throws(TranscriptionError) in if i == 1 { throw .failed("broken") }; return Self.word(i) }
        let t = try await read(engine)
        #expect(t.rawText == "word0 word2" && engine.timesAsked == 4)
        let gap = try #require(t.unread.first)
        #expect(t.unread.count == 1 && gap.reason == .failed("broken") && gap.start > 37 && gap.duration > 37)
    }

    @Test func aPieceTheEngineRefusesIsNotSentTwice() async throws {
        let engine = StandInEngine { (i, _) throws(TranscriptionError) in if i == 1 { throw .refused("too large") }; return Self.word(i) }
        let t = try await read(engine)
        #expect(t.rawText == "word0 word2" && engine.timesAsked == 3 && t.unread.map(\.reason) == [.refused("too large")])
    }

    @Test func aSilentPieceIsNamedButIsNotAFailure() async throws {
        let engine = StandInEngine { (i, _) throws(TranscriptionError) in if i == 1 { throw .noSpeech }; return Self.word(i) }
        let t = try await read(engine)
        #expect(t.rawText == "word0 word2" && t.gaps.map(\.reason) == [.noSpeech] && t.unread.isEmpty && engine.timesAsked == 3)
    }

    @Test func anEngineThatCannotGoOnIsNotAskedAgain() async throws {
        let engine = StandInEngine { (i, _) throws(TranscriptionError) in if i == 1 { throw .unavailable("no connection") }; return Self.word(i) }
        let t = try await read(engine)
        #expect(t.rawText == "word0" && engine.timesAsked == 2 && t.unread.count == 1)
        #expect(abs(t.unread[0].start + t.unread[0].duration - 130) < 0.01, "everything after it is named")
        await #expect(throws: TranscriptionError.notAuthorised) { try await read(StandInEngine { (_, _) throws(TranscriptionError) in throw .notAuthorised }) }
    }

    @Test func withNoTextAtAllTheReasonIsThrown() async throws {
        await #expect(throws: TranscriptionError.noSpeech) { try await read(StandInEngine { (_, _) throws(TranscriptionError) in throw .noSpeech }) }
        await #expect(throws: TranscriptionError.failed("broken")) { try await read(StandInEngine { (i, _) throws(TranscriptionError) in throw i == 0 ? .noSpeech : .failed("broken") }) }
        await #expect(throws: TranscriptionError.self) { try await ChunkedTranscriber(StandInEngine { i, _ in Self.word(i) }) { _, _ in 45 }.transcribe(audioAt: URL(fileURLWithPath: "/nonexistent.caf"), locale: locale) }
    }

    @Test func cancellingStopsBeforeTheNextPiece() async throws {
        let engine = StandInEngine { i, _ in try? await Task.sleep(nanoseconds: 50_000_000); return Self.word(i) }
        let reading = Task { try await read(engine) }
        while engine.timesAsked == 0 { await Task.yield() }
        reading.cancel()
        await #expect(throws: TranscriptionError.cancelled) { try await reading.value }
        #expect(engine.timesAsked == 1)
    }

    @Test func aRecordingTheEngineCanTakeWholeIsNotCut() async throws {
        let folder = try TemporaryFolder()
        let t = try await ChunkedTranscriber(StandInEngine { i, _ in Self.word(i) }) { _, seconds in seconds > 55 ? 45 : nil }.transcribe(audioAt: try folder.sound(seconds: 50), locale: locale)
        #expect(t.rawText == "word-1", "it was given the recording itself")
    }

    @Test func anEngineWithoutTimesStillGivesTheText() async throws {
        struct Plain: Transcriber {
            let engineName = "plain", keepsAudioOnDevice = false
            func transcribe(audioAt url: URL, locale: Locale, progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) -> Transcript {
                Transcript(segments: [], rawText: "Some words.", engine: engineName, onDevice: false, locale: locale.identifier, audioSeconds: 1, processingSeconds: 0)
            }
        }
        let folder = try TemporaryFolder()
        let engine = ChunkedTranscriber(Plain()) { _, _ in 45 }
        let t = try await engine.transcribe(audioAt: try folder.sound(seconds: 130), locale: locale)
        #expect(t.paragraphs == "Some words. Some words. Some words." && !t.onDevice && !engine.keepsAudioOnDevice)
    }
}

/// A STAND-IN engine that takes a recording of any length. The recordings of these tests have ten seconds of a tone at a time, each a little louder than the one
/// before, and it hears the first as "word0", the second as "word1". It stops at a word in `stopsAt`, wherever in a file that word is.
private final class LongStandInEngine: Transcriber, @unchecked Sendable {
    let engineName = "long stand-in", keepsAudioOnDevice = true
    private let stopsAt: Set<Int>, silent: ClosedRange<Int>?
    private let lock = NSLock()
    private var lengths: [TimeInterval] = []
    init(stopsAt: Set<Int>, silent: ClosedRange<Int>? = nil) { self.stopsAt = stopsAt; self.silent = silent }
    /// How long the recordings were that it was given, rounded.
    var given: [Int] { lock.withLock { lengths.map { Int($0.rounded()) } } }

    static func loudness(_ word: Int) -> Double { 0.04 * Double(word + 1) }

    func transcribe(audioAt url: URL, locale: Locale, progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) -> Transcript {
        let seconds = AudioChunker.duration(of: url)
        lock.withLock { lengths.append(seconds) }
        var reading = Reading()
        let (words, unreadable) = Self.words(in: url)
        reading.failure = unreadable
        for (word, start, end) in words where silent?.contains(word) != true {
            if stopsAt.contains(word) { reading.failure = "stopped"; break }
            let text = "word\(word)"
            reading.phrases.append(.init(text: text, start: start, end: end, segments: [TranscriptSegment(text: text, start: start, duration: end - start)]))
            progress?(.reading(end, of: seconds))
        }
        reading.readTo = reading.failure == nil ? seconds : reading.phrases.last?.end ?? 0
        return try reading.transcript(engine: engineName, locale: locale.identifier, audioSeconds: seconds, processingSeconds: 0)
    }

    /// The words up to the end of the file, or up to where it cannot be read.
    private static func words(in url: URL) -> ([(Int, TimeInterval, TimeInterval)], String?) {
        var words: [(Int, TimeInterval, TimeInterval)] = [], failure: String?
        do {
            let file = try AVAudioFile(forReading: url), tenth = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: tenth)!
            while file.framePosition < file.length {
                let start = Double(file.framePosition) / file.processingFormat.sampleRate
                try file.read(into: buffer, frameCount: tenth)
                let loudest = (0..<Int(buffer.frameLength)).map { abs(buffer.floatChannelData![0][$0]) }.max() ?? 0
                let word = Int((loudest / 0.04).rounded()) - 1
                guard word >= 0 else { continue }
                if words.last?.0 == word { words[words.count - 1].2 = start + 0.1 } else { words.append((word, start, start + 0.1)) }
            }
        } catch { failure = "\(error)" }
        return (words.filter { $0.2 - $0.1 > 1 }, failure)        // a tenth of a second with a cut in it is no word
    }
}

@Suite struct CarryingOnAfterAStop {
    private let locale = Locale(identifier: "en_US")

    /// 200 seconds: word0 to word19.
    private func read(_ engine: LongStandInEngine, seconds: Double = 200, progress: (@Sendable (TranscriptionProgress) -> Void)? = nil) async throws -> Transcript {
        let folder = try TemporaryFolder()
        let url = try folder.sound(seconds: seconds, loudness: LongStandInEngine.loudness)
        return try await CarryingOn(engine: engine).transcribe(audioAt: url, locale: locale, progress: progress)
    }
    private func words(_ t: Transcript) -> [Int] { t.rawText.split(separator: " ").compactMap { Int($0.dropFirst(4)) } }

    @Test func aRecordingReadToTheEndIsReadOnce() async throws {
        let engine = LongStandInEngine(stopsAt: [])
        let t = try await read(engine)
        #expect(words(t) == Array(0..<20) && t.gaps.isEmpty && engine.given == [200])
    }

    @Test func whatStopsTheEngineCostsOnePieceAndNotTheRest() async throws {
        let engine = LongStandInEngine(stopsAt: [7])
        let seen = Seen()
        let t = try await read(engine) { seen.add($0) }
        #expect(words(t) == Array(0..<7) + Array(9..<20) || words(t) == Array(0..<7) + Array(8..<20), "\(t.rawText)")
        let gap = try #require(t.gaps.first)
        #expect(t.gaps.count == 1 && gap.reason == .failed("stopped") && gap.start > 69 && gap.start <= 70 && gap.duration <= 20.1, "\(t.gaps)")
        for segment in t.segments { let word = Double(segment.text.dropFirst(4))!; #expect(abs(segment.start - word * 10) < 0.7 && abs(segment.duration - 9.5) < 0.7, "\(segment)") }
        #expect(t.engine == "long stand-in" && t.onDevice && abs(t.audioSeconds - 200) < 0.01)
        let ends = seen.all.compactMap { if case .reading(let s, let total) = $0, abs(total - 200) < 0.01 { s } else { nil } }
        #expect(ends.count == seen.all.count && ends == ends.sorted() && ends.last! <= 200)
    }

    @Test func severalStopsEachCostOnePiece() async throws {
        let t = try await read(LongStandInEngine(stopsAt: [0, 9, 19]))
        #expect(t.gaps.count == 3 && t.gaps.allSatisfy { $0.duration <= 20.1 && $0.reason == .failed("stopped") }, "\(t.gaps)")
        #expect(Set(words(t)).isSuperset(of: Set(2..<8).union(11..<18)) && words(t) == words(t).sorted())
        #expect(t.gaps[0].start == 0 && abs(t.gaps[2].start + t.gaps[2].duration - 200) < 0.01)
    }

    @Test func ifNothingMoreCanBeReadThatIsNamedOrThrown() async throws {
        let t = try await read(LongStandInEngine(stopsAt: Set(7..<20)))
        #expect(words(t) == Array(0..<7) && t.unread.map(\.reason) == [.failed("stopped")] && abs(t.unread[0].start + t.unread[0].duration - 200) < 0.01, "\(t.gaps)")
        await #expect(throws: TranscriptionError.failed("stopped")) { try await read(LongStandInEngine(stopsAt: Set(0..<20))) }
        await #expect(throws: TranscriptionError.noSpeech) { try await read(LongStandInEngine(stopsAt: [], silent: 0...19)) }
        let short = LongStandInEngine(stopsAt: [0])
        await #expect(throws: TranscriptionError.failed("stopped")) { try await read(short, seconds: 10) }
        #expect(short.given == [10], "a short recording is not cut to be read the same way again")
    }

    @Test(arguments: [100.0, 10]) func damageInTheFileCostsOnlyTheDamagedPart(seconds: Double) async throws {
        let folder = try TemporaryFolder()
        let url = try folder.damaged(try folder.sound(seconds: seconds, loudness: LongStandInEngine.loudness))
        #expect(throws: AudioChunker.Failure.self, "the file cannot be read straight through") { try AudioChunker.plan(url, targetSeconds: 45) }

        let damaged = try AudioChunker.copyWithoutDamage(url, to: folder.url.appendingPathComponent("copy.wav"))
        #expect(!damaged.isEmpty && damaged.allSatisfy { $0.start > seconds * 0.3 && $0.start + $0.duration < seconds * 0.7 }, "\(damaged)")
        #expect(abs(AudioChunker.duration(of: folder.url.appendingPathComponent("copy.wav")) - AudioChunker.duration(of: url)) < 0.001)

        for t in [try await CarryingOn(engine: LongStandInEngine(stopsAt: [])).transcribe(audioAt: url, locale: locale),
                  try await ChunkedTranscriber(LongStandInEngine(stopsAt: [])) { _, _ in 45 }.transcribe(audioAt: url, locale: locale)] {
            #expect(Set(words(t)).isSuperset(of: Set(0..<Int(seconds / 10)).subtracting(seconds > 10 ? [4, 5] : [])), "\(t.rawText)")
            #expect(t.unread.map(\.start) == damaged.map(\.start) && t.unread.allSatisfy { if case .audioUnreadable = $0.reason { true } else { false } }, "\(t.gaps)")
        }
        #expect(folder.names == ["copy.wav", "damaged.m4a", "memo.caf"])
    }

    @Test func aSoundFileIsNotTakenForADamagedOne() throws {
        let folder = try TemporaryFolder()
        let url = try folder.sound(seconds: 20), copy = folder.url.appendingPathComponent("copy.wav")
        #expect(try AudioChunker.copyWithoutDamage(url, to: copy).isEmpty)
        #expect(AudioChunker.duration(of: copy) == 20)
        #expect(throws: AudioChunker.Failure.self) { try AudioChunker.copyWithoutDamage(URL(fileURLWithPath: "/nonexistent.caf"), to: copy) }
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [TranscriptionProgress] = []
    func add(_ step: TranscriptionProgress) { lock.withLock { steps.append(step) } }
    var all: [TranscriptionProgress] { lock.withLock { steps } }
}

@Suite struct Answers {
    @Test func theFirstAnswerCounts() async throws {
        let answer = OneAnswer<Int>()
        #expect(try await answer.wait { answer.give(.success(1)); answer.give(.success(2)); answer.give(.failure(.noSpeech)) } == 1)
        let failing = OneAnswer<Int>()
        await #expect(throws: TranscriptionError.noSpeech) { try await failing.wait { failing.give(.failure(.noSpeech)) } }
    }

    @Test func cancellingAnswersAtOnceEvenIfTheEngineNeverDoes() async {
        let stopped = OneAnswer<Bool>(), started = OneAnswer<Bool>()
        let task = Task {
            let answer = OneAnswer<Int>()
            return try await answer.wait { answer.whenCancelled { stopped.give(.success(true)) }; started.give(.success(true)) }
        }
        _ = try? await started.wait {}
        task.cancel()
        await #expect(throws: TranscriptionError.cancelled) { try await task.value }
        #expect(try! await stopped.wait {} == true)
    }

    @Test func aTaskCancelledBeforehandNeverStartsTheEngine() async {
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            let answer = OneAnswer<Int>()
            return try await answer.wait { Issue.record("the engine was started") }
        }
        task.cancel()
        await #expect(throws: TranscriptionError.cancelled) { try await task.value }
    }

    @Test func theOldEnginesErrorsAreKnownByDomainAndNumber() {
        func reason(_ domain: String, _ code: Int, _ text: String = "") -> TranscriptionError { AppleOnDeviceTranscriber.reason(for: NSError(domain: domain, code: code, userInfo: [NSLocalizedDescriptionKey: text])) }
        #expect(reason("kAFAssistantErrorDomain", 1110) == .noSpeech)
        #expect(reason("kLSRErrorDomain", 301) == .cancelled && reason("kAFAssistantErrorDomain", 216) == .cancelled)
        guard case .failed = reason("NSCocoaErrorDomain", 216), case .failed = reason("kLSRErrorDomain", 102, "The cancel lever is stuck") else { Issue.record("a failure was taken for a cancellation"); return }
    }

    @Test func eachEngineSaysWhereTheAudioGoes() {
        #expect(AppleOnDeviceTranscriber().keepsAudioOnDevice && AppleOnDeviceTranscriber().engineName == "apple-sfspeech-on-device")
    }
}
