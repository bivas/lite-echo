import AVFoundation
import Foundation

/// Mixes the tracks of a recording (microphone, computer audio) into the file the user keeps.
public enum AudioMixer {
    /// The format every recorded track is written in, so tracks can be added sample by sample.
    public static let trackFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                                  channels: 1, interleaved: false)!

    public struct Track: Sendable {
        public var url: URL
        /// Seconds after the earliest track's start at which this one begins.
        public var offset: TimeInterval

        public init(url: URL, offset: TimeInterval) {
            self.url = url
            self.offset = offset
        }
    }

    public enum MixError: LocalizedError {
        case noAudio
        case destinationExists(String)

        public var errorDescription: String? {
            switch self {
            case .noAudio: "Nothing was recorded."
            case .destinationExists(let name): "“\(name)” already exists."
            }
        }
    }

    /// Writes the tracks, added together and lined up by `offset`, to `destination` as `format`.
    /// The file appears only when it is complete; an existing file is never replaced.
    public static func mix(_ tracks: [Track], to destination: URL, format: RecordingFormat) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else {
            throw MixError.destinationExists(destination.lastPathComponent)
        }
        let rate = trackFormat.sampleRate
        let inputs = try tracks.map { track -> (file: AVAudioFile, start: AVAudioFramePosition) in
            let file = try AVAudioFile(forReading: track.url, commonFormat: .pcmFormatFloat32, interleaved: false)
            return (file, AVAudioFramePosition((max(0, track.offset) * rate).rounded()))
        }
        let total = inputs.map { $0.start + $0.file.length }.max() ?? 0
        guard total > 0 else { throw MixError.noAudio }

        let partial = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString)-partial")
            .appendingPathExtension(format.fileExtension)
        defer { try? fm.removeItem(at: partial) }
        do {
            let output = try AVAudioFile(forWriting: partial, settings: fileSettings(format),
                                         commonFormat: .pcmFormatFloat32, interleaved: false)
            let chunk: AVAudioFrameCount = 48_000
            guard let mixed = AVAudioPCMBuffer(pcmFormat: trackFormat, frameCapacity: chunk),
                  let scratch = AVAudioPCMBuffer(pcmFormat: trackFormat, frameCapacity: chunk) else {
                throw MixError.noAudio
            }
            var position: AVAudioFramePosition = 0
            while position < total {
                let count = AVAudioFrameCount(min(AVAudioFramePosition(chunk), total - position))
                mixed.frameLength = count
                let out = mixed.floatChannelData![0]
                out.update(repeating: 0, count: Int(count))
                for input in inputs {
                    // The part of this chunk the track covers, in output frames.
                    let from = max(position, input.start)
                    let to = min(position + AVAudioFramePosition(count), input.start + input.file.length)
                    guard to > from else { continue }
                    input.file.framePosition = from - input.start
                    scratch.frameLength = 0
                    try input.file.read(into: scratch, frameCount: AVAudioFrameCount(to - from))
                    let src = scratch.floatChannelData![0]
                    let base = Int(from - position)
                    for i in 0..<Int(scratch.frameLength) { out[base + i] += src[i] }
                }
                if inputs.count > 1 {
                    for i in 0..<Int(count) { out[i] = min(1, max(-1, out[i])) }
                }
                try output.write(from: mixed)
                position += AVAudioFramePosition(count)
            }
        }
        // `moveItem` refuses to overwrite, so a file that appeared meanwhile is kept.
        do {
            try fm.moveItem(at: partial, to: destination)
        } catch {
            if fm.fileExists(atPath: destination.path) {
                throw MixError.destinationExists(destination.lastPathComponent)
            }
            throw error
        }
    }

    static func fileSettings(_ format: RecordingFormat) -> [String: Any] {
        switch format {
        case .m4a:
            return [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 96_000]
        case .wav:
            return [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
                    AVLinearPCMIsNonInterleaved: false]
        }
    }
}
