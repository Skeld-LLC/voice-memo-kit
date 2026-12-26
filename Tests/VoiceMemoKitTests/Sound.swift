// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every sound here is invented.
import AVFoundation
import Foundation
@testable import VoiceMemoKit

/// A folder for one test, deleted when the test is over.
final class TemporaryFolder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("vmk-\(UUID().uuidString)", isDirectory: true)
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    var names: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }

    /// `seconds` of a tone that falls silent for `gap` seconds at the end of every `every` seconds. `loudness` can differ for each of those stretches.
    func sound(seconds: Double, rate: Double = 16_000, silentEvery every: Double = 10, gap: Double = 0.5, loudness: (Int) -> Double = { _ in 0.4 }) throws -> URL {
        let out = url.appendingPathComponent("memo.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let file = try AVAudioFile(forWriting: out, settings: format.settings)
        let frames = AVAudioFrameCount(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0..<Int(frames) {
            let t = Double(i) / rate
            buffer.floatChannelData![0][i] = t.truncatingRemainder(dividingBy: every) >= every - gap ? 0 : Float(loudness(Int(t / every)) * sin(2 * .pi * 220 * t))
        }
        try file.write(from: buffer)
        return out
    }

    /// The same recording as an m4a, with noise in the middle of its sound: 3,000 bytes, or a tenth of it if that is less.
    func damaged(_ sound: URL) throws -> URL {
        let out = url.appendingPathComponent("damaged.m4a")
        do {
            let file = try AVAudioFile(forReading: sound), buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buffer)
            try AVAudioFile(forWriting: out, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: file.processingFormat.sampleRate, AVNumberOfChannelsKey: 1]).write(from: buffer)
        }
        // An m4a is a row of boxes, each with its size and its name in front. The sound is the one called "mdat"; a short file is mostly empty space before it.
        var file = try Data(contentsOf: out)
        let name = file.range(of: Data("mdat".utf8))!, size = file[name.lowerBound - 4..<name.lowerBound].reduce(0) { $0 << 8 | Int($1) }
        let sound = name.upperBound..<(size == 0 ? file.count : name.lowerBound - 4 + size)          // 0 is "to the end of the file"
        let count = min(3000, sound.count / 10), start = sound.lowerBound + (sound.count - count) / 2
        var noise: UInt64 = 41
        file.replaceSubrange(start..<start + count, with: (0..<count).map { _ in noise = noise &* 6364136223846793005 &+ 1442695040888963407; return UInt8(truncatingIfNeeded: noise >> 40) })
        try file.write(to: out)
        return out
    }
}
