// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import Foundation

/// Records one voice memo at a time to a file the app owns. Linear PCM in a CAF file, mono, 22.05 kHz: about 2.6 MB a minute. The format was chosen so that a
/// recording cut short by a crash can still be opened (an AAC .m4a is not readable until it is finished); no test here ends an app in the middle of a recording.
/// It is not converted afterwards; the file is the original.
///
/// The app's Info.plist needs `NSMicrophoneUsageDescription`. A sandboxed Mac app needs the `com.apple.security.device.audio-input` entitlement, and an iPhone app
/// that should go on recording while the phone is locked needs `audio` in `UIBackgroundModes`.
@MainActor
public final class VoiceRecorder {
    /// The app words these.
    public enum Failure: Error, Equatable {
        case microphoneNotAllowed
        /// The app's Info.plist has no entry for this key, and the system would stop the app for asking without it.
        case setupMissing(String)
        /// This recorder is already recording, or waiting for the person to answer the microphone question.
        case alreadyStarted
        /// `stop` or `discard` was called while the person was still being asked for the microphone. Nothing was recorded.
        case stoppedBeforeItBegan
        /// The detail is for a log, in the system's words.
        case couldNotStart(String)
    }

    private enum State {
        case idle
        /// Waiting for the person to answer the microphone question. The number tells this start from a later one.
        case starting(Int)
        /// Recording, or stopped by the system and not yet taken by the app.
        case recording(any SoundRecorder, URL)
    }
    private var state = State.idle
    private var starts = 0
    private var stoppedBySystem = false
    private var lastElapsed: TimeInterval = 0
    private let system: any RecordingSystem

    /// Each recording is named "<fileNamePrefix> <date and time>.caf". The prefix is the app's.
    public let fileNamePrefix: String
    /// Called once if the system stops the recording on its own: a phone call, a microphone unplugged, a full disk. The file up to that moment is kept; call `stop` to take it.
    public var onEndedByTheSystem: (@MainActor () -> Void)?
    /// The file being recorded, until `stop` or `discard`.
    public var fileURL: URL? { if case .recording(_, let url) = state { url } else { nil } }
    public var isRecording: Bool { if case .recording(let recorder, _) = state { !stoppedBySystem && recorder.isRecording } else { false } }
    /// Set if the system stopped the recording on its own; the file up to that moment is kept, and `stop` returns it.
    public var endedByTheSystem: Bool { if case .recording = state { !isRecording } else { false } }
    /// Seconds recorded.
    public var elapsed: TimeInterval {
        if case .recording(let recorder, _) = state { lastElapsed = max(lastElapsed, recorder.currentTime) }
        return lastElapsed
    }

    #if os(iOS)
    /// How the shared audio session is set up while recording.
    public struct AudioSession: Sendable {
        public var category: AVAudioSession.Category
        public var mode: AVAudioSession.Mode
        public var options: AVAudioSession.CategoryOptions
        public init(category: AVAudioSession.Category = .playAndRecord, mode: AVAudioSession.Mode = .spokenAudio, options: AVAudioSession.CategoryOptions = []) {
            self.category = category; self.mode = mode; self.options = options
        }
    }

    /// - Parameter audioSession: nil if the app sets up and activates the shared session itself.
    public convenience init(fileNamePrefix: String = "Recording", audioSession: AudioSession? = AudioSession()) {
        self.init(fileNamePrefix: fileNamePrefix, system: AppleRecordingSystem(session: audioSession))
    }
    #else
    public convenience init(fileNamePrefix: String = "Recording") { self.init(fileNamePrefix: fileNamePrefix, system: AppleRecordingSystem()) }
    #endif

    init(fileNamePrefix: String, system: any RecordingSystem) { self.fileNamePrefix = fileNamePrefix; self.system = system }

    public static func microphoneStatus() -> AVAudioApplication.recordPermission { AVAudioApplication.shared.recordPermission }

    /// Starts recording into `folder`. The system shows its own permission question the first time; the person's answer is theirs.
    public func start(in folder: URL, now: Date = Date()) async throws(Failure) {
        guard case .idle = state else { throw .alreadyStarted }
        starts += 1
        let start = starts
        state = .starting(start)
        let allowed: Result<Bool, Failure>
        do throws(Failure) { allowed = .success(try await system.microphoneIsAllowed()) } catch { allowed = .failure(error) }
        guard isStill(start) else { throw .stoppedBeforeItBegan }
        state = .idle                                                 // nothing below waits, so no other call can come in between
        guard try allowed.get() else { throw .microphoneNotAllowed }
        let url: URL
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            url = Self.freeName(in: folder, prefix: fileNamePrefix, now: now)
        } catch { throw .couldNotStart("\(error)") }
        do {
            let recorder = try system.record(to: url)
            stoppedBySystem = false; lastElapsed = 0
            state = .recording(recorder, url)
            recorder.whenItEnds = { [weak self, weak recorder] in
                // Only the recording in progress counts; an earlier one may still have something to say.
                guard let self, let recorder, case .recording(let current, _) = self.state, current === recorder, !self.stoppedBySystem else { return }
                _ = self.elapsed
                self.stoppedBySystem = true
                recorder.stop()
                self.onEndedByTheSystem?()
            }
        } catch {
            try? FileManager.default.removeItem(at: url)              // opening the recorder makes an empty file
            system.finished()
            throw error as? Failure ?? .couldNotStart("\(error)")
        }
    }

    /// Stops and returns the finished file, which is now the app's to keep. nil if nothing was being recorded. During the microphone question it calls the start off.
    @discardableResult
    public func stop() -> URL? {
        defer { state = .idle }
        guard case .recording(let recorder, let url) = state else { return nil }
        _ = elapsed
        recorder.whenItEnds = nil
        recorder.stop()
        system.finished()
        return url
    }

    /// Stops and deletes the recording in progress. Only for a recording the person chose to throw away. A file that `stop` has already returned is never touched.
    public func discard() {
        if let url = stop() { try? FileManager.default.removeItem(at: url) }
    }

    private func isStill(_ start: Int) -> Bool { if case .starting(start) = state { true } else { false } }

    /// "<prefix> 2026-12-22 23-15-00.caf" in the person's own time, with a number after it if that name is taken: a recording never replaces another.
    static func freeName(in folder: URL, prefix: String, now: Date, timeZone: TimeZone = .current) -> URL {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = timeZone; format.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let name = "\(prefix) \(format.string(from: now))"
        var url = folder.appendingPathComponent(name + ".caf"), number = 2
        while FileManager.default.fileExists(atPath: url.path) { url = folder.appendingPathComponent("\(name) \(number).caf"); number += 1 }
        return url
    }
}

/// The parts of the system a recording needs, so the recorder's own rules can be tested without a microphone.
@MainActor protocol RecordingSystem {
    /// Asks the person if they have not been asked.
    func microphoneIsAllowed() async throws(VoiceRecorder.Failure) -> Bool
    /// Makes the file and starts recording to it.
    func record(to url: URL) throws -> any SoundRecorder
    func finished()
}

@MainActor protocol SoundRecorder: AnyObject {
    var isRecording: Bool { get }
    var currentTime: TimeInterval { get }
    /// Called when the recording ends for any reason.
    var whenItEnds: (@MainActor () -> Void)? { get set }
    func stop()
}

private struct AppleRecordingSystem: RecordingSystem {
    #if os(iOS)
    let session: VoiceRecorder.AudioSession?
    #endif

    func microphoneIsAllowed() async throws(VoiceRecorder.Failure) -> Bool {
        if AVAudioApplication.shared.recordPermission == .granted { return true }
        let key = "NSMicrophoneUsageDescription"
        guard Bundle.main.object(forInfoDictionaryKey: key) != nil else { throw .setupMissing(key) }
        return await AVAudioApplication.requestRecordPermission()
    }

    func record(to url: URL) throws -> any SoundRecorder {
        #if os(iOS)
        if let session {
            try AVAudioSession.sharedInstance().setCategory(session.category, mode: session.mode, options: session.options)
            try AVAudioSession.sharedInstance().setActive(true)
        }
        #endif
        return try AppleSoundRecorder(url)
    }

    func finished() {
        #if os(iOS)
        // If this fails, another app's music does not start again by itself. The recording is not affected.
        if session != nil { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        #endif
    }
}

@MainActor private final class AppleSoundRecorder: NSObject, SoundRecorder, AVAudioRecorderDelegate {
    private let recorder: AVAudioRecorder
    var isRecording: Bool { recorder.isRecording }
    var currentTime: TimeInterval { recorder.currentTime }
    var whenItEnds: (@MainActor () -> Void)?

    init(_ url: URL) throws {
        recorder = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 22_050, AVNumberOfChannelsKey: 1,
                                                            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
        super.init()
        recorder.delegate = self
        guard recorder.prepareToRecord(), recorder.record() else { throw VoiceRecorder.Failure.couldNotStart("the recorder did not start") }
        #if os(iOS)
        // A phone call or an alarm pauses the recorder without telling its delegate.
        NotificationCenter.default.addObserver(self, selector: #selector(interrupted), name: AVAudioSession.interruptionNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(audioWasReset), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        #endif
    }

    func stop() { recorder.stop() }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) { end() }
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) { end() }
    private nonisolated func end() { Task { @MainActor in self.whenItEnds?() } }

    #if os(iOS)
    @objc private nonisolated func interrupted(_ note: Notification) {
        guard (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) == .began else { return }
        end()
    }
    @objc private nonisolated func audioWasReset(_ note: Notification) { end() }
    #endif
}
