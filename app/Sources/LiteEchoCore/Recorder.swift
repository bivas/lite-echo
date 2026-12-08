import AudioToolbox
import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Records the microphone, the computer's audio, or both, each into its own track file.
/// `AudioMixer` turns the tracks into the file the user keeps.
///
/// Thread safety: start/stop/pause are called from one task at a time; the capture callbacks
/// run on audio threads and only touch the track writers, which lock themselves.
public final class Recorder: NSObject, @unchecked Sendable {
    public struct Configuration: Sendable {
        public var source: RecordingSource
        /// nil = the system's default input.
        public var microphoneUID: String?
        /// nil = every app; else only this app's sound.
        public var appBundleID: String?
        /// The app's name, for messages.
        public var appName: String?
        /// Where the track files are written while recording.
        public var workDir: URL

        public init(source: RecordingSource, microphoneUID: String? = nil, appBundleID: String? = nil,
                    appName: String? = nil, workDir: URL) {
            self.source = source
            self.microphoneUID = microphoneUID
            self.appBundleID = appBundleID
            self.appName = appName
            self.workDir = workDir
        }
    }

    public enum Kind: String, Sendable { case microphone, system }

    public enum RecorderError: LocalizedError, Equatable {
        case microphoneDenied
        case systemAudioDenied
        case microphoneUnavailable
        case appNotRunning(String)
        case noDisplay
        case failed(String)

        public var errorDescription: String? {
            switch self {
            case .microphoneDenied:
                "LiteEcho isn’t allowed to use the microphone. Allow it in System Settings › Privacy & Security › Microphone."
            case .systemAudioDenied:
                "LiteEcho isn’t allowed to record computer audio. Allow it in System Settings › Privacy & Security › Screen & System Audio Recording (on a managed Mac, ask your administrator), then quit and reopen LiteEcho."
            case .microphoneUnavailable:
                "The chosen microphone isn’t connected. Pick another in Settings › Recording."
            case .appNotRunning(let name):
                "\(name) isn’t open. Open it first, or record all apps in Settings › Recording."
            case .noDisplay:
                "No display was found to record computer audio from."
            case .failed(let message):
                message
            }
        }
    }

    public let configuration: Configuration
    /// Called on an audio thread with each buffer's level, 0...1.
    public var onLevel: (@Sendable (Kind, Float) -> Void)?
    /// Called when capture stops on its own (a device went away, permission was revoked).
    public var onInterrupted: (@Sendable (String) -> Void)?

    private var engine: AVAudioEngine?
    private var stream: SCStream?
    private let streamQueue = DispatchQueue(label: "liteecho.recorder.system-audio")
    private let writersLock = NSLock()
    private var _writers: [Kind: TrackWriter] = [:]
    private let pausedLock = NSLock()
    private var _paused = false

    public init(configuration: Configuration) {
        self.configuration = configuration
    }

    public var isPaused: Bool {
        get { pausedLock.withLock { _paused } }
        set { pausedLock.withLock { _paused = newValue } }
    }

    // MARK: Permissions

    /// Asks for microphone access if it was never asked. True when allowed.
    public static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    // MARK: Start and stop

    public func start() async throws {
        try FileManager.default.createDirectory(at: configuration.workDir, withIntermediateDirectories: true)
        do {
            if configuration.source.usesMicrophone {
                guard await Self.requestMicrophoneAccess() else { throw RecorderError.microphoneDenied }
                try startMicrophone()
            }
            if configuration.source.usesSystemAudio {
                try await startSystemAudio()
            }
        } catch {
            await stopCapture()
            throw error
        }
    }

    /// What `stop()` hands back: the track files, lined up against each other, and why any track
    /// is incomplete (empty when every buffer was written).
    public struct Result: Sendable {
        public var tracks: [AudioMixer.Track]
        public var problems: [String]
    }

    /// Stops capturing and returns the track files.
    public func stop() async -> Result {
        await stopCapture()
        let all = writersLock.withLock { () -> [TrackWriter] in
            defer { _writers = [:] }
            return Array(_writers.values)
        }
        let done = all.map { $0.finish() }
        let problems = done.compactMap(\.failure)
        let written = done.compactMap { item in item.start.map { (url: item.url, start: $0) } }
        guard let first = written.map(\.start).min() else { return Result(tracks: [], problems: problems) }
        return Result(tracks: written.map { AudioMixer.Track(url: $0.url, offset: $0.start - first) },
                      problems: problems)
    }

    /// A writer that tells the controller the moment it can't write, so capture stops at once.
    private func makeWriter(_ kind: Kind, url: URL, format: AVAudioFormat) throws -> TrackWriter {
        let writer = try TrackWriter(url: url, inputFormat: format)
        writer.onFailure = { [weak self] message in
            let what = kind == .microphone ? "microphone" : "computer audio"
            self?.onInterrupted?("Recording stopped: the \(what) track couldn’t be written (\(message)).")
        }
        return writer
    }

    private func stopCapture() async {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
        if let stream {
            try? await stream.stopCapture()
            self.stream = nil
        }
    }

    // MARK: Microphone

    private func startMicrophone() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if let uid = configuration.microphoneUID {
            guard var device = AudioDevices.deviceID(forUID: uid), let unit = input.audioUnit else {
                throw RecorderError.microphoneUnavailable
            }
            let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                              &device, UInt32(MemoryLayout<AudioDeviceID>.size))
            guard status == noErr else { throw RecorderError.microphoneUnavailable }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecorderError.microphoneUnavailable }
        let writer = try makeWriter(.microphone, url: configuration.workDir.appendingPathComponent("microphone.caf"),
                                    format: format)
        writersLock.withLock { _writers[.microphone] = writer }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, time in
            guard let self else { return }
            let level = Self.level(of: buffer)
            self.onLevel?(.microphone, level)
            guard !self.isPaused else { return }
            let host = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime)
                                            : AVAudioTime.seconds(forHostTime: mach_absolute_time())
            writer.append(buffer, at: host)
        }
        engine.prepare()
        do { try engine.start() } catch { throw RecorderError.failed("The microphone could not start: \(error.localizedDescription)") }
        self.engine = engine
    }

    // MARK: Computer audio

    private func startSystemAudio() async throws {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            throw RecorderError.systemAudioDenied
        }
        guard let display = content.displays.first else { throw RecorderError.noDisplay }
        let filter: SCContentFilter
        if let bundleID = configuration.appBundleID {
            guard let app = content.applications.first(where: { $0.bundleIdentifier == bundleID }) else {
                throw RecorderError.appNotRunning(configuration.appName ?? bundleID)
            }
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        } else {
            let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            filter = SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])
        }
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        // Only the sound is kept; the picture is as small and rare as ScreenCaptureKit allows.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.queueDepth = 3

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: streamQueue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: streamQueue)
        do {
            try await stream.startCapture()
        } catch {
            let ns = error as NSError
            if ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.userDeclined.rawValue {
                throw RecorderError.systemAudioDenied
            }
            throw RecorderError.failed("Computer audio could not start: \(error.localizedDescription)")
        }
        self.stream = stream
    }

    // MARK: Levels

    /// RMS of the first channel mapped from -50…0 dBFS to 0…1.
    static func level(of buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let samples = data[0]
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += samples[i] * samples[i] }
        let rms = (sum / Float(buffer.frameLength)).squareRoot()
        guard rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        return min(1, max(0, (db + 50) / 50))
    }
}

extension Recorder: SCStreamOutput, SCStreamDelegate {
    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, let buffer = Self.pcmBuffer(from: sampleBuffer) else { return }
        onLevel?(.system, Self.level(of: buffer))
        guard !isPaused else { return }
        // The stream's format is only known from its first buffer.
        let url = configuration.workDir.appendingPathComponent("system.caf")
        let writer = writersLock.withLock { () -> TrackWriter? in
            if let existing = _writers[.system] { return existing }
            guard let made = try? makeWriter(.system, url: url, format: buffer.format) else { return nil }
            _writers[.system] = made
            return made
        }
        guard let writer else { return }
        writer.append(buffer, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        onInterrupted?("Computer audio stopped: \(error.localizedDescription)")
    }

    /// Copies an audio sample buffer into a PCM buffer.
    static func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = sampleBuffer.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description) else { return nil }
        guard let format = AVAudioFormat(streamDescription: asbd) else { return nil }
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(sampleBuffer, at: 0, frameCount: Int32(frames),
                                                                  into: buffer.mutableAudioBufferList)
        return status == noErr ? buffer : nil
    }
}

/// Converts incoming buffers to `AudioMixer.trackFormat` and appends them to one track file.
final class TrackWriter: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private var file: AVAudioFile?
    private let converter: AVAudioConverter?
    private let inputFormat: AVAudioFormat
    private var start: TimeInterval?
    private var failure: String?
    /// Called once, from the audio thread, when a buffer can't be converted or written.
    /// After that the writer drops every buffer: the file holds the audio up to the failure.
    var onFailure: (@Sendable (String) -> Void)?

    init(url: URL, inputFormat: AVAudioFormat) throws {
        self.url = url
        self.inputFormat = inputFormat
        try? FileManager.default.removeItem(at: url)
        let target = AudioMixer.trackFormat
        file = try AVAudioFile(forWriting: url, settings: target.settings, commonFormat: .pcmFormatFloat32,
                               interleaved: false)
        if inputFormat == target {
            converter = nil
        } else {
            guard let made = AVAudioConverter(from: inputFormat, to: target) else {
                throw Recorder.RecorderError.failed("This audio format can’t be recorded.")
            }
            made.downmix = true
            converter = made
        }
    }

    /// `time`: host-clock seconds of the buffer's first sample.
    func append(_ buffer: AVAudioPCMBuffer, at time: TimeInterval) {
        let failed: String? = lock.withLock {
            guard let file, failure == nil else { return nil }
            if start == nil { start = time }
            do {
                try file.write(from: try converted(buffer))
                return nil
            } catch {
                return fail(error.localizedDescription)
            }
        }
        if let failed { onFailure?(failed) }
    }

    /// Marks the track as failed; returns the message the first time only. Call with `lock` held.
    func fail(_ message: String) -> String? {
        guard failure == nil else { return nil }
        failure = message
        return message
    }

    private func converted(_ buffer: AVAudioPCMBuffer) throws -> AVAudioPCMBuffer {
        guard let converter else { return buffer }
        let ratio = AudioMixer.trackFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: AudioMixer.trackFormat, frameCapacity: capacity) else {
            throw Recorder.RecorderError.failed("out of memory")
        }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        if let error { throw error }
        if status == .error { throw Recorder.RecorderError.failed("the audio couldn’t be converted") }
        return out
    }

    /// Closes the file. `start` is nil when nothing was written; `failure` says why the track
    /// stopped early, if it did.
    func finish() -> (url: URL, start: TimeInterval?, failure: String?) {
        lock.lock(); defer { lock.unlock() }
        let length = file?.length ?? 0
        file = nil
        return (url, length > 0 ? start : nil, failure)
    }
}
