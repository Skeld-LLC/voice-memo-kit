// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation

/// Why a transcription did not give text. The app words these (VoiceMemoKit writes no wording of its own). The recording itself is not touched.
/// Where a case carries a `String` it is a detail for a log or a support question, in the system's or the engine's words.
public enum TranscriptionError: Error, Equatable, Sendable {
    /// The person has not allowed speech recognition.
    case notAuthorised
    /// The app's Info.plist has no entry for this key, and the system would stop the app for asking without it.
    case setupMissing(String)
    /// The engine does not know this language on any device.
    case languageNotSupported(String)
    /// The device has no on-device model for this language. There is no silent fallback to a network engine.
    case onDeviceUnavailable(String)
    /// The language's model has to be downloaded from Apple once, and that did not work (no connection, no space).
    case modelNotDownloaded(String)
    /// The system lets an app reserve only so many languages, and this one would be too many. `AppleSpeechTranscriber.release` gives one back.
    case tooManyLanguages(String)
    /// The engine cannot be used until something changes: the recognizer is busy, a cloud engine has no key or no connection. Trying the next piece is no use.
    case unavailable(String?)
    /// The recording cannot be opened, or a piece of it cannot be written to the temporary folder.
    case audioUnreadable(String)
    case noSpeech
    /// Reading failed. Trying again may work.
    case failed(String)
    /// The engine will not take this audio (too large, or a kind it does not read), and would say the same again. Another piece may be fine.
    case refused(String)
    case cancelled

    /// Whether the rest of the recording would fail the same way.
    var stopsTheWholeRecording: Bool {
        switch self {
        case .noSpeech, .failed, .refused, .audioUnreadable: false
        case .notAuthorised, .setupMissing, .languageNotSupported, .onDeviceUnavailable, .modelNotDownloaded, .tooManyLanguages, .unavailable, .cancelled: true
        }
    }
}

/// How far a transcription has come. Reported from any thread.
public enum TranscriptionProgress: Sendable, Equatable {
    /// The language's model is being downloaded from Apple, which happens once. 0 to 1.
    case gettingLanguageModel(Double)
    /// How many seconds of the recording have been read, out of how many.
    case reading(TimeInterval, of: TimeInterval)
}

/// A transcription engine. Engines are interchangeable, and each says before it runs whether the audio stays on the device.
public protocol Transcriber: Sendable {
    var engineName: String { get }
    /// Whether the audio stays on this device: the engine's own statement, which nothing here checks. If not, ask the person before calling `transcribe`.
    var keepsAudioOnDevice: Bool { get }
    /// Reads the recording. If the task is canceled it throws `.cancelled`.
    func transcribe(audioAt url: URL, locale: Locale, progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) -> Transcript
}

extension Transcriber {
    public func transcribe(audioAt url: URL, locale: Locale) async throws(TranscriptionError) -> Transcript { try await transcribe(audioAt: url, locale: locale, progress: nil) }
}

/// Something that is answered exactly once: by an engine that calls back, or at once when the task is canceled, whichever comes first.
final class OneAnswer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var answer: Result<Value, TranscriptionError>?
    private var waiting: CheckedContinuation<Result<Value, TranscriptionError>, Never>?
    private var stop: (@Sendable () -> Void)?

    /// The first answer counts; later ones are ignored.
    func give(_ result: Result<Value, TranscriptionError>) {
        let continuation: CheckedContinuation<Result<Value, TranscriptionError>, Never>? = lock.withLock {
            guard answer == nil else { return nil }
            answer = result; stop = nil
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(returning: result)
    }

    /// How to stop the engine's work. Called at once if the task was canceled before the work began.
    func whenCancelled(_ stop: @escaping @Sendable () -> Void) {
        let now = lock.withLock { () -> Bool in
            if case .failure(.cancelled) = answer { return true }
            if answer == nil { self.stop = stop }
            return false
        }
        if now { stop() }
    }

    func cancel() {
        let stop = lock.withLock { self.stop }
        give(.failure(.cancelled))
        stop?()
    }

    /// Runs `work`, which must lead to `give`, and waits for the answer or for the task to be canceled.
    func wait(_ work: () -> Void) async throws(TranscriptionError) -> Value {
        let result = await withTaskCancellationHandler {
            if !Task.isCancelled { work() }
            return await withCheckedContinuation { continuation in
                let already = lock.withLock { () -> Result<Value, TranscriptionError>? in
                    if answer == nil { waiting = continuation }
                    return answer
                }
                if let already { continuation.resume(returning: already) }
            }
        } onCancel: { cancel() }
        return try result.get()
    }
}
