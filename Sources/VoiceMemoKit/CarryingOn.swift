// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import Foundation

/// For an engine that reads a recording of any length in one go, and may stop on the way. If the file is damaged there, the engine reads a copy that is silent at
/// the damaged places. If not, the rest is read in short pieces, so that what stopped the engine costs one piece and not everything after it; what it heard before
/// is kept. The pieces are short because the first one begins where the trouble is.
struct CarryingOn<Engine: Transcriber>: Transcriber {
    let engine: Engine
    var pieceSeconds: TimeInterval = 20

    var engineName: String { engine.engineName }
    var keepsAudioOnDevice: Bool { engine.keepsAudioOnDevice }

    func transcribe(audioAt url: URL, locale: Locale, progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) -> Transcript {
        let started = Date()
        let seconds = AudioChunker.duration(of: url)
        var before: Transcript?, stopped = Transcript.Gap(start: 0, duration: seconds, reason: .noSpeech)
        do {
            let transcript = try await engine.transcribe(audioAt: url, locale: locale, progress: progress)
            guard let last = transcript.gaps.last, case .failed = last.reason, last.start.isFinite else { return transcript }
            before = transcript; stopped = last
        } catch {
            guard case .failed = error else { throw error }
            stopped.reason = error
        }
        if let transcript = try await transcribeAroundDamage(audioAt: url, locale: locale, progress: progress) { return transcript }
        // If nothing was heard in a recording no longer than a piece, it would only be read the same way again.
        if before == nil, seconds <= pieceSeconds { throw stopped.reason }

        let from = stopped.start
        var after: Transcript?
        do {
            after = try await rest(of: url, from: from, locale) { step in
                if case .reading(let now, _) = step { progress?(.reading(min(from + now, seconds), of: seconds)) } else { progress?(step) }
            }
        } catch {
            if error == .cancelled || before == nil { throw error }
            stopped.reason = error           // no text in the rest: silence, or a stretch it cannot read
        }
        let gaps = (before?.gaps.dropLast() ?? []) + (after?.moved(by: from).gaps ?? [stopped])
        return Transcript(segments: (before?.segments ?? []) + (after?.moved(by: from).segments ?? []), rawText: Transcript.joined([before, after].compactMap { $0?.rawText }),
                          engine: engineName, onDevice: keepsAudioOnDevice, locale: locale.identifier, audioSeconds: seconds, processingSeconds: Date().timeIntervalSince(started), gaps: gaps)
    }

    private func rest(of url: URL, from: TimeInterval, _ locale: Locale, _ progress: @escaping @Sendable (TranscriptionProgress) -> Void) async throws(TranscriptionError) -> Transcript {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("rest-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: file) }
        do { try AudioChunker.write(try AudioChunker.rest(of: url, from: from), of: url, to: file) } catch { throw .audioUnreadable("\(error)") }
        let target = pieceSeconds
        return try await ChunkedTranscriber(engine, attempts: 1) { _, _ in target }.transcribe(audioAt: file, locale: locale, progress: progress)
    }
}

extension Transcriber {
    /// Reads a copy of the recording that is silent where the file is damaged, and names those stretches as `.audioUnreadable`.
    /// nil if the file is not damaged, or if no copy can be made. (The copy is not damaged, so this comes round once.)
    func transcribeAroundDamage(audioAt url: URL, locale: Locale, progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) -> Transcript? {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("copy-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: copy) }
        guard let damaged = try? AudioChunker.copyWithoutDamage(url, to: copy), !damaged.isEmpty else { return nil }
        let reason = TranscriptionError.audioUnreadable("the file is damaged here")
        do {
            var transcript = try await transcribe(audioAt: copy, locale: locale, progress: progress)
            transcript.gaps = (transcript.gaps + damaged.map { Transcript.Gap(start: $0.start, duration: $0.duration, reason: reason) }).sorted { $0.start < $1.start }
            return transcript
        } catch { throw error == .noSpeech ? reason : error }
    }
}

extension Transcript {
    /// The same, with every time `seconds` later.
    func moved(by seconds: TimeInterval) -> Transcript {
        var moved = self
        for i in segments.indices { moved.segments[i].start += seconds }
        for i in gaps.indices { moved.gaps[i].start += seconds }
        return moved
    }
}
