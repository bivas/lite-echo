import AVFoundation
import Foundation
import Testing
@testable import LiteEchoCore

@Suite struct RecordingNamingTests {
    private func tempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rec-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func nameStyles() {
        var parts = DateComponents()
        parts.year = 2026; parts.month = 12; parts.day = 8; parts.hour = 14; parts.minute = 32
        let date = Calendar.current.date(from: parts)!
        #expect(RecordingNameStyle.titled.stem(for: date) == "Recording 2026-12-08 14.32")
        #expect(RecordingNameStyle.dateOnly.stem(for: date) == "2026-12-08 14.32")
    }

    @Test func freshURLSkipsTakenAudioAndTranscripts() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        #expect(RecordingNaming.freshURL(stem: "Rec", format: .m4a, in: dir, transcriptFolder: nil)
            .lastPathComponent == "Rec.m4a")
        try Data().write(to: dir.appendingPathComponent("Rec.m4a"))
        try Data().write(to: out.appendingPathComponent("Rec 2.html"))
        #expect(RecordingNaming.freshURL(stem: "Rec", format: .m4a, in: dir, transcriptFolder: out)
            .lastPathComponent == "Rec 3.m4a")
        #expect(RecordingNaming.freshURL(stem: "Rec", format: .wav, in: dir, transcriptFolder: nil)
            .lastPathComponent == "Rec.wav")
    }

    @Test func renameChecksNamesAndConflicts() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let audio = dir.appendingPathComponent("Recording 1.m4a")
        try Data().write(to: audio)
        try Data().write(to: dir.appendingPathComponent("Team sync.m4a"))
        try Data().write(to: dir.appendingPathComponent("Notes.html"))

        let ok = try RecordingNaming.planRename(audio: audio, to: "  Standup  ", transcriptFolder: nil).get()
        #expect(ok.audio.lastPathComponent == "Standup.m4a")
        #expect(ok.transcript.lastPathComponent == "Standup.html")
        #expect(ok.audio.deletingLastPathComponent().path == dir.standardizedFileURL.path)

        func problem(_ name: String, taken: Set<String> = []) -> RecordingNaming.RenameProblem? {
            if case .failure(let p) = RecordingNaming.planRename(audio: audio, to: name, transcriptFolder: nil,
                                                                 takenTranscripts: taken) { return p }
            return nil
        }
        #expect(problem("   ") == .empty)
        for bad in ["../escape", "a/b", ".hidden", "..", "x:y", "bad\nname", "/etc/passwd"] {
            #expect(problem(bad) == .invalidName, "\(bad)")
        }
        #expect(problem("Team sync") == .audioExists("Team sync.m4a"))
        #expect(problem("Notes") == .transcriptExists("Notes.html"))
        let taken = dir.appendingPathComponent("Later.html").standardizedFileURL.path.lowercased()
        #expect(problem("Later", taken: [taken]) == .usedByAnotherJob("Later.html"))
        // Only the letter case changes: allowed, it is the same file.
        #expect(problem("recording 1") == nil)
    }

    @Test func renameUsesTheTranscriptFolder() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("Transcripts")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let audio = dir.appendingPathComponent("A.m4a")
        try Data().write(to: audio)
        try Data().write(to: out.appendingPathComponent("B.html"))
        let result = RecordingNaming.planRename(audio: audio, to: "B", transcriptFolder: out)
        #expect(result == .failure(.transcriptExists("B.html")))
        let plan = try RecordingNaming.planRename(audio: audio, to: "C", transcriptFolder: out).get()
        #expect(plan.transcript.deletingLastPathComponent().path == out.standardizedFileURL.path)
    }

    @Test func relinkUpdatesEscapedReferences() {
        let old = URL(fileURLWithPath: "/rec/Q&A's.m4a")
        let new = URL(fileURLWithPath: "/rec/Team <sync>.m4a")
        let html = """
        <meta name="liteecho:audio" content="/rec/Q&amp;A&#x27;s.m4a" />
        <title>Q&amp;A&#x27;s</title>
        <h1>Q&amp;A&#x27;s</h1>
        <p class="info">Q&amp;A&#x27;s.m4a · 03:12 · English · 2 speakers</p>
        <p>Q&amp;A&#x27;s stays in the text.</p>
        """
        let out = TranscriptRelink.relinked(html, from: old, to: new)
        #expect(out.contains(#"<meta name="liteecho:audio" content="/rec/Team &lt;sync&gt;.m4a" />"#))
        #expect(out.contains("<title>Team &lt;sync&gt;</title>"))
        #expect(out.contains("<h1>Team &lt;sync&gt;</h1>"))
        #expect(out.contains(#"<p class="info">Team &lt;sync&gt;.m4a · 03:12"#))
        #expect(out.contains("<p>Q&amp;A&#x27;s stays in the text.</p>"))
    }
}

@Suite struct AudioMixerTests {
    /// A track of `seconds` at a constant sample value.
    private func track(_ url: URL, seconds: Double, value: Float) throws {
        let format = AudioMixer.trackFormat
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: false)
        let frames = AVAudioFrameCount(seconds * format.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = value }
        try file.write(from: buffer)
    }

    private func samples(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                   frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }

    @Test func mixesTracksAtTheirOffsets() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let mic = dir.appendingPathComponent("mic.caf"), sys = dir.appendingPathComponent("sys.caf")
        try track(mic, seconds: 1, value: 0.25)
        try track(sys, seconds: 1, value: 0.25)
        let out = dir.appendingPathComponent("out.wav")
        try AudioMixer.mix([.init(url: mic, offset: 0), .init(url: sys, offset: 0.5)], to: out, format: .wav)
        let s = try samples(out)
        #expect(s.count == 72_000)
        #expect(abs(s[12_000] - 0.25) < 0.01)  // 0.25 s: microphone only
        #expect(abs(s[36_000] - 0.5) < 0.01)   // 0.75 s: both
        #expect(abs(s[60_000] - 0.25) < 0.01)  // 1.25 s: computer audio only
        // No partial file is left behind, and an existing file is never replaced.
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["mic.caf", "out.wav", "sys.caf"])
        #expect(throws: AudioMixer.MixError.self) {
            try AudioMixer.mix([.init(url: mic, offset: 0)], to: out, format: .wav)
        }
    }

    @Test func writesM4A() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mix-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let mic = dir.appendingPathComponent("mic.caf")
        try track(mic, seconds: 2, value: 0.1)
        let out = dir.appendingPathComponent("Recording.m4a")
        try AudioMixer.mix([.init(url: mic, offset: 0)], to: out, format: .m4a)
        let file = try AVAudioFile(forReading: out)
        #expect(file.fileFormat.settings[AVFormatIDKey] as? UInt32 == kAudioFormatMPEG4AAC)
        #expect(abs(Double(file.length) / file.fileFormat.sampleRate - 2) < 0.1)
    }

    @Test func refusesNothingRecorded() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString).wav")
        #expect(throws: AudioMixer.MixError.self) { try AudioMixer.mix([], to: out, format: .wav) }
    }
}

@Suite struct TrackWriterTests {
    private func buffer(_ format: AVAudioFormat, frames: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        for c in 0..<Int(format.channelCount) {
            for i in 0..<Int(frames) { buffer.floatChannelData![c][i] = 0.25 }
        }
        return buffer
    }

    @Test func convertsAndWritesBuffers() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("track-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let stereo = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let writer = try TrackWriter(url: url, inputFormat: stereo)
        writer.append(try buffer(stereo, frames: 4410), at: 12.5)
        let done = writer.finish()
        #expect(done.start == 12.5)
        #expect(done.failure == nil)
        #expect(try AVAudioFile(forReading: url).length > 4000)
    }

    @Test func aFailureIsReportedOnceAndStopsTheTrack() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("track-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AudioMixer.trackFormat
        let writer = try TrackWriter(url: url, inputFormat: format)
        writer.append(try buffer(format, frames: 4800), at: 1)
        #expect(writer.fail("The disk is full.") == "The disk is full.")
        #expect(writer.fail("again") == nil)
        writer.append(try buffer(format, frames: 4800), at: 2)   // dropped
        let done = writer.finish()
        #expect(done.failure == "The disk is full.")
        #expect(done.start == 1)
        #expect(try AVAudioFile(forReading: url).length == 4800)
    }
}
