// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import Foundation
import Testing
@testable import VoiceMemoKit

/// STAND-INS for the microphone, so the recorder's own rules can be tested. They record nothing. A real recording is checked in an app.
@MainActor private final class StandInSystem: RecordingSystem {
    var allowed = true
    var works = true
    /// Set to make the microphone question wait until `answer` is called.
    var asks = false
    private var question: CheckedContinuation<Void, Never>?
    private(set) var recorders: [StandInRecorder] = []
    private(set) var timesFinished = 0

    func microphoneIsAllowed() async throws(VoiceRecorder.Failure) -> Bool {
        if asks { await withCheckedContinuation { question = $0 } }
        return allowed
    }
    var isAsking: Bool { question != nil }
    func answer() { question?.resume(); question = nil }

    func record(to url: URL) throws -> any SoundRecorder {
        try Data("sound \(recorders.count)".utf8).write(to: url)            // the real one makes its file before it can fail
        guard works else { throw CocoaError(.fileWriteOutOfSpace) }
        recorders.append(StandInRecorder())
        return recorders.last!
    }
    func finished() { timesFinished += 1 }
}
@MainActor private final class StandInRecorder: SoundRecorder {
    var isRecording = true
    var currentTime: TimeInterval = 0
    var whenItEnds: (@MainActor () -> Void)?
    func stop() { isRecording = false; currentTime = 0 }                    // as the real one does
}

@MainActor @Suite struct Recording {
    private let system = StandInSystem()
    private let folder: TemporaryFolder
    private let recorder: VoiceRecorder
    private let evening = Date(timeIntervalSince1970: 1_798_010_100)        // 2026-12-23 07:15:00 UTC

    init() throws { folder = try TemporaryFolder(); recorder = VoiceRecorder(fileNamePrefix: "Voice memo", system: system) }

    @Test func aRecordingIsStartedStoppedAndHandedOver() async throws {
        try await recorder.start(in: folder.url.appendingPathComponent("Recordings"))
        #expect(recorder.isRecording && !recorder.endedByTheSystem && recorder.fileURL != nil)
        system.recorders[0].currentTime = 4
        #expect(recorder.elapsed == 4)
        let url = try #require(recorder.stop())
        #expect(FileManager.default.fileExists(atPath: url.path) && !recorder.isRecording && recorder.fileURL == nil && recorder.elapsed == 4)
        #expect(recorder.stop() == nil && system.timesFinished == 1)
    }

    @Test func aNameIsInThePersonsOwnTimeAndIsNeverUsedTwice() async throws {
        let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
        func name() -> URL { VoiceRecorder.freeName(in: folder.url, prefix: "Voice memo", now: evening, timeZone: pacific) }
        #expect(name().lastPathComponent == "Voice memo 2026-12-22 23-15-00.caf")
        for _ in 1...3 { try await recorder.start(in: folder.url, now: evening); recorder.stop() }
        #expect(folder.names.count == 3)
        #expect(try Set(folder.names.map { try String(contentsOf: folder.url.appendingPathComponent($0), encoding: .utf8) }).count == 3, "none replaced another")
    }

    @Test func discardOnlyEverDeletesTheRecordingInProgress() async throws {
        try await recorder.start(in: folder.url)
        recorder.stop()
        recorder.discard()
        #expect(folder.names.count == 1, "a finished memo is the app's")
        system.allowed = false
        await #expect(throws: VoiceRecorder.Failure.microphoneNotAllowed) { try await recorder.start(in: folder.url) }
        recorder.discard()
        #expect(folder.names.count == 1, "nor after a start that failed")
        system.allowed = true
        try await recorder.start(in: folder.url)
        #expect(folder.names.count == 2)
        recorder.discard()
        #expect(folder.names.count == 1 && !recorder.isRecording)
    }

    @Test func aFailedStartLeavesNoFileAndTheNextOneWorks() async throws {
        system.works = false
        await #expect(throws: VoiceRecorder.Failure.self) { try await recorder.start(in: folder.url) }
        #expect(folder.names.isEmpty && recorder.stop() == nil)
        await #expect(throws: VoiceRecorder.Failure.self) { try await recorder.start(in: URL(fileURLWithPath: "/dev/null/no")) }
        system.works = true
        try await recorder.start(in: folder.url)
        #expect(recorder.isRecording)
    }

    @Test func aSecondStartIsRefused() async throws {
        system.asks = true
        let first = Task { try await recorder.start(in: folder.url) }
        while !system.isAsking { await Task.yield() }
        await #expect(throws: VoiceRecorder.Failure.alreadyStarted) { try await recorder.start(in: folder.url) }
        system.answer()
        try await first.value
        #expect(system.recorders.count == 1 && folder.names.count == 1)
        await #expect(throws: VoiceRecorder.Failure.alreadyStarted) { try await recorder.start(in: folder.url) }
        #expect(recorder.isRecording)
    }

    @Test func stoppingDuringTheMicrophoneQuestionMeansNothingIsRecorded() async throws {
        system.asks = true
        let first = Task { try await recorder.start(in: folder.url) }
        while !system.isAsking { await Task.yield() }
        #expect(recorder.stop() == nil)
        system.answer()
        await #expect(throws: VoiceRecorder.Failure.stoppedBeforeItBegan) { try await first.value }
        #expect(system.recorders.isEmpty && folder.names.isEmpty && !recorder.isRecording)
    }

    @Test func theSystemEndingARecordingIsSaidAndTheFileKept() async throws {
        var told = 0
        recorder.onEndedByTheSystem = { told += 1 }
        try await recorder.start(in: folder.url)
        system.recorders[0].currentTime = 9
        system.recorders[0].whenItEnds?()                                   // a phone call
        system.recorders[0].whenItEnds?()
        #expect(told == 1 && recorder.endedByTheSystem && !recorder.isRecording && recorder.elapsed == 9)
        let url = try #require(recorder.stop())
        #expect(FileManager.default.fileExists(atPath: url.path) && !recorder.endedByTheSystem)
    }

    @Test func aRecordingThatStopsWithoutAWordIsNoticedToo() async throws {
        try await recorder.start(in: folder.url)
        system.recorders[0].isRecording = false
        #expect(recorder.endedByTheSystem && !recorder.isRecording && recorder.stop() != nil)
    }

    @Test func aLateWordFromAnEarlierRecordingDoesNotTouchTheNewOne() async throws {
        try await recorder.start(in: folder.url)
        let late = system.recorders[0].whenItEnds
        recorder.stop()
        try await recorder.start(in: folder.url)
        late?()
        #expect(recorder.isRecording && !recorder.endedByTheSystem)
    }
}
