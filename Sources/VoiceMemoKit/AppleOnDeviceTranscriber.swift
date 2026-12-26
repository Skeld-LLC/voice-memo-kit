// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Speech

/// Apple's older speech recognition (`SFSpeechRecognizer`), for macOS 14 and 15 and iOS 17 and 18. On macOS 26 and iOS 26 use `AppleSpeechTranscriber`, which
/// got fewer words wrong when both read the same memo (docs/MEASUREMENTS.md).
///
/// It is kept on the device: `requiresOnDeviceRecognition` is always true, which is Apple's setting to prevent a request from sending audio over the network.
/// If the device has no on-device model for the language it fails plainly; there is no silent fallback to the network.
/// The person is asked to allow speech recognition, so the app's Info.plist needs `NSSpeechRecognitionUsageDescription`.
public struct AppleOnDeviceTranscriber: Transcriber {
    public var engineName: String { "apple-sfspeech-on-device" }
    public var keepsAudioOnDevice: Bool { true }

    public init() {}

    public static func authorisationStatus() -> SFSpeechRecognizerAuthorizationStatus { SFSpeechRecognizer.authorizationStatus() }

    /// Asks the system once; the system shows its own prompt (the person's decision, never made for them).
    public static func requestAuthorisation() async throws(TranscriptionError) -> SFSpeechRecognizerAuthorizationStatus {
        let key = "NSSpeechRecognitionUsageDescription"
        guard Bundle.main.object(forInfoDictionaryKey: key) != nil else { throw .setupMissing(key) }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    /// Whether this device can transcribe `locale` without a network.
    public static func supportsOnDevice(_ locale: Locale) -> Bool {
        SFSpeechRecognizer(locale: locale)?.supportsOnDeviceRecognition ?? false
    }

    /// This recognizer stops reading after about a minute of audio, without an error (measured on macOS 15.8: a 2:48 memo came back with its first
    /// 165 of 580 words). So a recording of more than 55 seconds is read in pieces of about 45 seconds, each cut in a pause.
    public static let chunkSeconds: TimeInterval = 45

    public func transcribe(audioAt url: URL, locale: Locale, progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) -> Transcript {
        try await ChunkedTranscriber(OnePiece()) { _, seconds in seconds > Self.chunkSeconds + 10 ? Self.chunkSeconds : nil }
            .transcribe(audioAt: url, locale: locale, progress: progress)
    }

    /// One recording of at most about a minute.
    private struct OnePiece: Transcriber {
        var engineName: String { AppleOnDeviceTranscriber().engineName }
        var keepsAudioOnDevice: Bool { true }

        func transcribe(audioAt url: URL, locale: Locale, progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) -> Transcript {
            var status = authorisationStatus()
            if status == .notDetermined { status = try await requestAuthorisation() }
            guard status == .authorized else { throw .notAuthorised }
            guard let recognizer = SFSpeechRecognizer(locale: locale) else { throw .languageNotSupported(locale.identifier) }
            guard recognizer.isAvailable else { throw .unavailable(nil) }
            guard recognizer.supportsOnDeviceRecognition else { throw .onDeviceUnavailable(locale.identifier) }
            recognizer.queue = OperationQueue()                       // not the main queue, which a tool without a run loop never empties

            let audioSeconds = AudioChunker.duration(of: url)
            let request = SFSpeechURLRecognitionRequest(url: url)
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = false
            request.addsPunctuation = true
            request.taskHint = .dictation

            let started = Date()
            let answer = OneAnswer<(text: String, segments: [TranscriptSegment])>()
            let heard = try await answer.wait {
                let task = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        let best = result.bestTranscription
                        answer.give(.success((best.formattedString, best.segments.map { TranscriptSegment(text: $0.substring, start: $0.timestamp, duration: $0.duration, confidence: $0.confidence) })))
                    } else if let error {
                        answer.give(.failure(Self.reason(for: error as NSError)))
                    }
                }
                nonisolated(unsafe) let running = task                // cancel() may be called from any thread
                answer.whenCancelled { running.cancel() }
            }
            if heard.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw .noSpeech }
            return Transcript(segments: heard.segments, rawText: heard.text, engine: engineName, onDevice: true, locale: locale.identifier,
                              audioSeconds: audioSeconds, processingSeconds: Date().timeIntervalSince(started))
        }

        private static func reason(for error: NSError) -> TranscriptionError { AppleOnDeviceTranscriber.reason(for: error) }
    }

    /// What the recognizer's own errors mean. A number means nothing without its domain, and the wording differs by language, so neither is used alone.
    static func reason(for error: NSError) -> TranscriptionError {
        switch (error.domain, error.code) {
        case ("kAFAssistantErrorDomain", 1110): .noSpeech
        case ("kAFAssistantErrorDomain", 216), ("kLSRErrorDomain", 301): .cancelled
        default: .failed("\(error.domain) \(error.code): \(error.localizedDescription)")
        }
    }
}
