// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import AVFoundation
import Foundation

/// Cuts a recording into pieces of about `targetSeconds`, each cut in the quietest tenth of a second in the last eight seconds before the target, so a
/// cut lands in a pause between words. The original is not touched, and the pieces put together are the whole of it.
public enum AudioChunker {
    public struct Piece: Sendable, Equatable {
        public var start: TimeInterval
        public var duration: TimeInterval
        /// The same, in the recording's own samples, so nothing is lost or repeated at a cut.
        var frames: Range<AVAudioFramePosition>
    }

    public enum Failure: Error, Equatable {
        /// The recording could not be opened or read.
        case unreadable(String)
        /// A piece could not be written (no space, no such folder).
        case unwritable(String)
    }

    /// The length of a recording in seconds, 0 when it cannot be read.
    public static func duration(of url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    /// Where to cut. A target under a second counts as a second. With a target of less than 16 seconds the pause is looked for in the second half of the piece.
    public static func plan(_ url: URL, targetSeconds: TimeInterval) throws(Failure) -> [Piece] {
        let file = try open(url)
        let rate = file.processingFormat.sampleRate
        /// The first sample of the tenth of a second numbered `i`. Rounded each time, because at some rates (11,025 Hz) a tenth is not a whole number of samples.
        func edge(_ i: Int) -> AVAudioFramePosition { min(AVAudioFramePosition((Double(i) * rate / 10).rounded()), file.length) }

        var loudness: [Float] = []
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate / 10) + 1) else { throw .unreadable("no memory for the sound") }
        var end: AVAudioFramePosition = 0
        while end < file.length {
            let wanted = AVAudioFrameCount(max(1, edge(loudness.count + 1) - end))
            do { try file.read(into: buffer, frameCount: wanted) } catch { throw .unreadable("\(error)") }
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            var sum: Float = 0
            let n = Int(buffer.frameLength), channels = Int(buffer.format.channelCount)
            for c in 0..<channels { for i in 0..<n { sum += data[c][i] * data[c][i] } }       // every channel counts, not only the first
            loudness.append((sum / Float(n * max(channels, 1))).squareRoot())
            end += AVAudioFramePosition(n)
        }

        var cuts: [AVAudioFramePosition] = [0]
        if targetSeconds.isFinite, targetSeconds < Double(loudness.count) {
            let target = max(10, Int(targetSeconds * 10)), window = min(80, target / 2)
            var last = 0
            while loudness.count - last > target + window {
                let quietest = (last + target - window...last + target).reversed().min { loudness[$0] < loudness[$1] }!       // the last of several equally quiet ones
                cuts.append((edge(quietest) + edge(quietest + 1)) / 2)
                last = quietest
            }
        }
        cuts.append(end)
        return zip(cuts, cuts.dropFirst()).map { Piece(start: Double($0) / rate, duration: Double($1 - $0) / rate, frames: $0..<$1) }
    }

    /// Everything from `start` seconds on, as one piece.
    static func rest(of url: URL, from start: TimeInterval) throws(Failure) -> Piece {
        let file = try open(url), rate = file.processingFormat.sampleRate
        let first = min(AVAudioFramePosition(max(0, start) * rate), file.length)
        return Piece(start: Double(first) / rate, duration: Double(file.length - first) / rate, frames: first..<file.length)
    }

    /// Writes one piece as a WAV file with the recording's own rate and channels, 16 bits.
    public static func write(_ piece: Piece, of url: URL, to out: URL) throws(Failure) {
        let file = try open(url)
        let format = file.processingFormat
        let chunk = AVAudioFrameCount(format.sampleRate * 5)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { throw .unreadable("no memory for the sound") }
        let writer = try wav(out, format)
        file.framePosition = piece.frames.lowerBound
        var remaining = piece.frames.upperBound - piece.frames.lowerBound
        while remaining > 0 {
            do { try file.read(into: buffer, frameCount: AVAudioFrameCount(min(AVAudioFramePosition(chunk), remaining))) } catch { throw .unreadable("\(error)") }
            if buffer.frameLength == 0 { break }
            do { try writer.write(from: buffer) } catch { throw .unwritable("\(error)") }
            remaining -= AVAudioFramePosition(buffer.frameLength)
        }
    }

    /// Copies a recording as a WAV file of the same length, with silence wherever the original cannot be read as sound (a compressed file with damaged bytes in it,
    /// which reads as an error from there on). Gives those stretches, in order; two less than a second apart count as one.
    static func copyWithoutDamage(_ url: URL, to out: URL) throws(Failure) -> [(start: TimeInterval, duration: TimeInterval)] {
        let file = try open(url)
        let block: AVAudioFramePosition = 1024                      // as much as one packet of AAC holds, so no more is given up than has to be
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(block)) else { throw .unreadable("no memory for the sound") }
        let writer = try wav(out, file.processingFormat), rate = file.processingFormat.sampleRate
        var damaged: [Range<AVAudioFramePosition>] = []
        var at: AVAudioFramePosition = 0
        while at < file.length {
            let wanted = min(block, file.length - at)
            do { try file.read(into: buffer, frameCount: AVAudioFrameCount(wanted)) } catch {
                buffer.frameLength = AVAudioFrameCount(wanted)
                for c in 0..<Int(buffer.format.channelCount) { buffer.floatChannelData?[c].update(repeating: 0, count: Int(wanted)) }
                if let last = damaged.last, at - last.upperBound < AVAudioFramePosition(rate) { damaged[damaged.count - 1] = last.lowerBound..<at + wanted } else { damaged.append(at..<at + wanted) }
                file.framePosition = at + wanted
            }
            if buffer.frameLength == 0 { break }
            do { try writer.write(from: buffer) } catch { throw .unwritable("\(error)") }
            at += AVAudioFramePosition(buffer.frameLength)
        }
        return damaged.map { (Double($0.lowerBound) / rate, Double($0.count) / rate) }
    }

    /// Cuts the whole recording into files in `folder`, in order: `piece-0000.wav`, `piece-0001.wav`.
    public static func split(_ url: URL, into folder: URL, targetSeconds: TimeInterval) throws(Failure) -> [(url: URL, start: TimeInterval)] {
        var out: [(url: URL, start: TimeInterval)] = []
        for (index, piece) in try plan(url, targetSeconds: targetSeconds).enumerated() {
            let file = folder.appendingPathComponent(name(index))
            try write(piece, of: url, to: file)
            out.append((file, piece.start))
        }
        return out
    }

    static func name(_ index: Int) -> String { "piece-" + String(repeating: "0", count: max(0, 4 - String(index).count)) + "\(index).wav" }

    /// A new WAV file with this rate and these channels, 16 bits.
    private static func wav(_ out: URL, _ format: AVAudioFormat) throws(Failure) -> AVAudioFile {
        do {
            return try AVAudioFile(forWriting: out, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: format.channelCount,
                                                               AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        } catch { throw .unwritable("\(error)") }
    }

    private static func open(_ url: URL) throws(Failure) -> AVAudioFile {
        do { return try AVAudioFile(forReading: url) } catch { throw .unreadable("\(error)") }
    }
}
