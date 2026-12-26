// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import Foundation
import Speech

/// Apple's current speech engine (`SpeechAnalyzer`), for macOS 26 and iOS 26 and later. Apple says that its model runs on the device, and this package sends the
/// audio nowhere. It takes a whole recording in one go, and the person is not asked for permission to use speech recognition.
///
/// Each language has a model that the system downloads from Apple once and shares between apps. `transcribe` gets it if it is missing and reports
/// `.gettingLanguageModel`; an app that wants to do so ahead of time calls `prepare`. A device or language without the newer model is read with the
/// one that dictation uses (`DictationTranscriber`), which `Transcript.engine` then says.
///
/// If the engine stops on the way it is tried again; if it still stops, the rest is read in pieces of 20 seconds, and `Transcript.gaps` names what could not be read.
@available(macOS 26.0, iOS 26.0, *)
public struct AppleSpeechTranscriber: Transcriber {
    public var engineName: String { "apple-speechanalyzer-on-device" }
    public var keepsAudioOnDevice: Bool { true }

    /// For measuring one model against the other on the same recording.
    private let dictationOnly: Bool

    public init() { dictationOnly = false }
    init(dictationOnly: Bool) { self.dictationOnly = dictationOnly }

    public enum Readiness: Sendable, Equatable {
        case ready
        /// The language's model has not been downloaded to this device yet.
        case needsLanguageModel
        case languageNotSupported
    }

    public static func readiness(for locale: Locale) async -> Readiness {
        guard let model = await Model.best(for: locale) else { return .languageNotSupported }
        // The inventory answers for this app only: a model that another app or the system already brought to the device is not "installed" until this app has used it.
        if await model.isOnThisDevice { return .ready }
        switch await AssetInventory.status(forModules: [model.module]) {
        case .installed: return .ready
        case .unsupported: return .languageNotSupported
        default: return .needsLanguageModel
        }
    }

    /// Downloads the language's model if this device does not have it.
    public static func prepare(for locale: Locale, progress: (@Sendable (TranscriptionProgress) -> Void)? = nil) async throws(TranscriptionError) {
        guard let model = await Model.best(for: locale) else { throw .languageNotSupported(locale.identifier) }
        try await install(model, progress)
    }

    private static func install(_ model: Model, _ progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) {
        do {
            guard let request = try await AssetInventory.assetInstallationRequest(supporting: [model.module]) else { return }      // already here
            progress?(.gettingLanguageModel(0))
            let watching = request.progress.observe(\.fractionCompleted) { now, _ in progress?(.gettingLanguageModel(now.fractionCompleted)) }
            defer { watching.invalidate() }
            try await request.downloadAndInstall()
        } catch {
            if Task.isCancelled || error is CancellationError { throw .cancelled }
            if (error as? SFSpeechError)?.code == .tooManyAssetLocalesAllocated { throw .tooManyLanguages("\(error)") }
            throw .modelNotDownloaded("\(error)")
        }
    }

    /// The languages this app has reserved. Using a language reserves it, and the system allows an app `mostLanguages` of them; one more gives `.tooManyLanguages`.
    public static var languagesInUse: [Locale] { get async { await AssetInventory.reservedLocales } }
    public static var mostLanguages: Int { AssetInventory.maximumReservedLocales }

    /// Gives a language back, so that another can take its place. The system may then remove its model from the device. False if the app had not reserved it.
    @discardableResult public static func release(_ locale: Locale) async -> Bool {
        let name = locale.identifier(.bcp47)
        guard let reserved = await languagesInUse.first(where: { $0.identifier(.bcp47) == name }) else { return false }
        return await AssetInventory.release(reservedLocale: reserved)
    }

    public func transcribe(audioAt url: URL, locale: Locale, progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) -> Transcript {
        guard let model = await Model.best(for: locale, dictationOnly: dictationOnly) else { throw .languageNotSupported(locale.identifier) }
        try await Self.install(model, progress)
        return try await CarryingOn(engine: InOneGo(engineName: model.engineName, dictationOnly: dictationOnly)).transcribe(audioAt: url, locale: locale, progress: progress)
    }

    /// Reads a recording from start to end, twice if it has to. If the engine stops early both times, what the better try heard is the text and the rest is a gap.
    private struct InOneGo: Transcriber {
        let engineName: String, dictationOnly: Bool
        var keepsAudioOnDevice: Bool { true }

        func transcribe(audioAt url: URL, locale: Locale, progress: (@Sendable (TranscriptionProgress) -> Void)?) async throws(TranscriptionError) -> Transcript {
            let started = Date()
            let seconds: TimeInterval
            do { let file = try AVAudioFile(forReading: url); seconds = Double(file.length) / file.processingFormat.sampleRate } catch { throw .audioUnreadable("\(error)") }
            var best = Reading()
            for _ in 1...2 {
                guard let model = await Model.best(for: locale, dictationOnly: dictationOnly) else { throw .languageNotSupported(locale.identifier) }       // one is good for one reading
                let reading = await AppleSpeechTranscriber.read(url, with: model, seconds: seconds, progress)
                if Task.isCancelled { throw .cancelled }
                if best.phrases.isEmpty || reading.readTo > best.readTo { best = reading }
                if best.failure == nil { break }
            }
            return try best.transcript(engine: engineName, locale: locale.identifier, audioSeconds: seconds, processingSeconds: Date().timeIntervalSince(started))
        }
    }

    /// One pass over the whole recording. It never throws: what was heard before a failure is worth keeping.
    private static func read(_ url: URL, with model: Model, seconds: TimeInterval, _ progress: (@Sendable (TranscriptionProgress) -> Void)?) async -> Reading {
        let analyzer = SpeechAnalyzer(modules: [model.module])
        let listening = Task {
            var phrases: [Reading.Phrase] = [], failure: String?
            do {
                try await model.listen { phrase in
                    phrases.append(phrase)
                    progress?(.reading(min(phrase.end, seconds), of: seconds))
                }
            } catch { failure = "\(error)" }
            return (phrases, failure)
        }
        var reading = Reading()
        await withTaskCancellationHandler {
            do {
                let last = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: url))
                if let last {
                    try await analyzer.finalizeAndFinish(through: last)
                    reading.readTo = last.seconds
                } else { await analyzer.cancelAndFinishNow() }
            } catch {
                reading.failure = "\(error)"
                await analyzer.cancelAndFinishNow()
            }
        } onCancel: { Task { await analyzer.cancelAndFinishNow() } }
        let (phrases, failure) = await listening.value
        reading.phrases = phrases
        reading.failure = reading.failure ?? failure
        if reading.failure != nil { reading.readTo = phrases.last?.end ?? 0 }
        else if reading.readTo < seconds - 1 { reading.failure = "the engine stopped at \(reading.readTo) of \(seconds) seconds" }
        return reading
    }

    /// The two models Apple offers, seen as one.
    private enum Model {
        case newer(SpeechTranscriber)
        case dictation(DictationTranscriber)

        static func best(for locale: Locale, dictationOnly: Bool = false) async -> Model? {
            if !dictationOnly, SpeechTranscriber.isAvailable, let known = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
                return .newer(SpeechTranscriber(locale: known, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence]))
            }
            if let known = await DictationTranscriber.supportedLocale(equivalentTo: locale) {
                return .dictation(DictationTranscriber(locale: known, contentHints: [], transcriptionOptions: [.punctuation], reportingOptions: [], attributeOptions: [.audioTimeRange, .transcriptionConfidence]))
            }
            return nil
        }

        var module: any SpeechModule { switch self { case .newer(let m): m; case .dictation(let m): m } }
        var engineName: String { switch self { case .newer: AppleSpeechTranscriber().engineName; case .dictation: "apple-dictationtranscriber-on-device" } }

        var isOnThisDevice: Bool {
            get async {
                let (wanted, here) = switch self {
                case .newer(let m): (m.selectedLocales, await SpeechTranscriber.installedLocales)
                case .dictation(let m): (m.selectedLocales, await DictationTranscriber.installedLocales)
                }
                let names = Set(here.map { $0.identifier(.bcp47) })
                return wanted.allSatisfy { names.contains($0.identifier(.bcp47)) }
            }
        }

        /// Hands over each phrase once the engine is sure of it, in order, until the recording ends.
        func listen(_ heard: (Reading.Phrase) -> Void) async throws {
            switch self {
            case .newer(let m): for try await result in m.results where result.isFinal { heard(Reading.Phrase(result.text, result.range)) }
            case .dictation(let m): for try await result in m.results where result.isFinal { heard(Reading.Phrase(result.text, result.range)) }
            }
        }
    }
}

@available(macOS 26.0, iOS 26.0, *)
extension Reading.Phrase {
    init(_ text: AttributedString, _ range: CMTimeRange) {
        self.text = String(text.characters)
        start = range.start.seconds; end = range.end.seconds
        segments = text.runs.compactMap { run in
            guard let time = run.audioTimeRange else { return nil }
            return TranscriptSegment(text: String(text[run.range].characters), start: time.start.seconds, duration: time.duration.seconds, confidence: run.transcriptionConfidence.map { Float($0) })
        }
        if segments.isEmpty { segments = [TranscriptSegment(text: self.text, start: start, duration: end - start)] }
    }
}
