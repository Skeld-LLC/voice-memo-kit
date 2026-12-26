// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Reads a long recording piece by piece with an engine that only takes a short one, and joins the text in order.
///
/// A piece that fails is tried again. If it still fails, the rest is read all the same, and `Transcript.gaps` says which stretch has no text: one bad piece does
/// not cost the text of the others. An error that every piece would meet stops the reading, and the rest is one gap. The pieces are written to a temporary folder one at a time and deleted as soon as they are read.
public struct ChunkedTranscriber<Engine: Transcriber>: Transcriber {
    public let engine: Engine
    private let attempts: Int
    private let pieceSeconds: @Sendable (_ recording: URL, _ seconds: TimeInterval) -> TimeInterval?

    public var engineName: String { engine.engineName }
    public var keepsAudioOnDevice: Bool { engine.keepsAudioOnDevice }

    /// - Parameters:
    ///   - attempts: how many times one piece is tried.
    ///   - pieceSeconds: given the recording and its length, how long a piece should be; nil to give the engine the recording as it is.
    public init(_ engine: Engine, attempts: Int = 2, pieceSeconds: @escaping @Sendable (_ recording: URL, _ seconds: TimeInterval) -> TimeInterval?) {
        self.engine = engine; self.attempts = max(1, attempts); self.pieceSeconds = pieceSeconds
    }

    public func transcribe(audioAt url: URL, locale: Locale, progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) -> Transcript {
        let started = Date()
        guard let target = pieceSeconds(url, AudioChunker.duration(of: url)) else { return try await read(url, locale, progress) }
        let pieces: [AudioChunker.Piece]
        do { pieces = try AudioChunker.plan(url, targetSeconds: target) } catch {
            if let transcript = try await transcribeAroundDamage(audioAt: url, locale: locale, progress: progress) { return transcript }
            throw .audioUnreadable("\(error)")
        }
        let total = pieces.reduce(0) { $0 + $1.duration }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("pieces-\(UUID().uuidString)", isDirectory: true)
        do { try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true) } catch { throw .audioUnreadable("\(error)") }
        defer { try? FileManager.default.removeItem(at: scratch) }

        var texts: [String] = [], segments: [TranscriptSegment] = [], gaps: [Transcript.Gap] = []
        for (index, piece) in pieces.enumerated() {
            let file = scratch.appendingPathComponent(AudioChunker.name(index))
            defer { try? FileManager.default.removeItem(at: file) }
            do {
                do { try AudioChunker.write(piece, of: url, to: file) } catch { throw TranscriptionError.audioUnreadable("\(error)") }
                let part = try await read(file, locale) { step in
                    if case .reading(let seconds, _) = step { progress?(.reading(piece.start + min(seconds, piece.duration), of: total)) } else { progress?(step) }
                }
                texts.append(part.rawText)
                segments += part.segments.isEmpty ? [TranscriptSegment(text: part.rawText, start: piece.start, duration: piece.duration)]
                    : part.segments.map { TranscriptSegment(text: $0.text, start: $0.start + piece.start, duration: $0.duration, confidence: $0.confidence) }
                gaps += part.gaps.map { Transcript.Gap(start: $0.start + piece.start, duration: $0.duration, reason: $0.reason) }
            } catch let error as TranscriptionError {
                if error == .cancelled { throw .cancelled }
                if error.stopsTheWholeRecording {
                    if texts.isEmpty { throw error }
                    gaps.append(Transcript.Gap(start: piece.start, duration: total - piece.start, reason: error))
                    break
                }
                gaps.append(Transcript.Gap(start: piece.start, duration: piece.duration, reason: error))
            } catch { throw .failed("\(error)") }
            progress?(.reading(piece.start + piece.duration, of: total))
        }
        let text = Transcript.joined(texts)
        if text.isEmpty { throw gaps.first { $0.reason != .noSpeech }?.reason ?? .noSpeech }
        return Transcript(segments: segments, rawText: text, engine: engineName, onDevice: keepsAudioOnDevice, locale: locale.identifier, audioSeconds: total,
                          processingSeconds: Date().timeIntervalSince(started), gaps: gaps)
    }

    private func read(_ file: URL, _ locale: Locale, _ progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) -> Transcript {
        var attempt = 1
        while true {
            if Task.isCancelled { throw .cancelled }
            do { return try await engine.transcribe(audioAt: file, locale: locale, progress: progress) } catch {
                if Task.isCancelled { throw .cancelled }
                guard case .failed = error, attempt < attempts else { throw error }
                attempt += 1
            }
        }
    }
}
