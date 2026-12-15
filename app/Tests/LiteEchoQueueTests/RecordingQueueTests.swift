import Foundation
import Testing
import LiteEchoCore
import LiteEchoShared
@testable import LiteEchoQueue

@MainActor
@Suite struct RecordingQueueTests {
    @Test func heldRecordingWaitsUntilStarted() async throws {
        let fx = try Fixture()
        defer { fx.cleanup() }
        let a = try fx.audio("Recording 1.m4a")
        let id = fx.store.addRecording(a, hold: true)
        let job = try #require(fx.store.jobs.first)
        #expect(job.isRecording && job.isHeld)
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(fx.runs().isEmpty)
        #expect(fx.store.job(named: "Recording 1.m4a")?.state == .waiting)
        // Held, it survives a relaunch held.
        #expect(fx.makeStore().jobs.first?.isHeld == true)
        fx.store.startHeld(id)
        #expect(await waitUntil { fx.store.isDone("Recording 1.m4a") })
    }

    @Test func recordingStartsRightAwayWithoutHold() async throws {
        let fx = try Fixture()
        defer { fx.cleanup() }
        fx.store.addRecording(try fx.audio("Recording 2.m4a"), hold: false)
        #expect(await waitUntil { fx.store.isDone("Recording 2.m4a") })
    }

    @Test func heldRecordingDoesNotBlockOthers() async throws {
        let fx = try Fixture()
        defer { fx.cleanup() }
        fx.store.addRecording(try fx.audio("Held.m4a"), hold: true)
        fx.store.add([try fx.audio("next.m4a")])
        #expect(await waitUntil { fx.store.isDone("next.m4a") })
        #expect(fx.store.job(named: "Held.m4a")?.isHeld == true)
    }

    @Test func renameMovesTheAudioAndBlocksConflicts() async throws {
        let fx = try Fixture(paused: true)
        defer { fx.cleanup() }
        let a = try fx.audio("Recording 3.m4a")
        try fx.audio("Taken.m4a")
        let id = fx.store.addRecording(a, hold: true)

        #expect(throws: RecordingNaming.RenameProblem.audioExists("Taken.m4a")) { try fx.store.rename(id, to: "Taken") }
        #expect(throws: RecordingNaming.RenameProblem.invalidName) { try fx.store.rename(id, to: "../Escape") }
        #expect(FileManager.default.fileExists(atPath: a.path))

        try fx.store.rename(id, to: "Standup")
        let renamed = fx.audioDir.appendingPathComponent("Standup.m4a")
        #expect(fx.store.jobs.first?.audio.lastPathComponent == "Standup.m4a")
        #expect(FileManager.default.fileExists(atPath: renamed.path))
        #expect(!FileManager.default.fileExists(atPath: a.path))
        #expect(fx.makeStore().jobs.first?.audio.lastPathComponent == "Standup.m4a")
    }

    @Test func renamingADoneRecordingMovesAndRelinksItsTranscript() async throws {
        let fx = try Fixture()
        defer { fx.cleanup() }
        let a = try fx.audio("Recording 4.m4a")
        let id = fx.store.addRecording(a, hold: false)
        #expect(await waitUntil { fx.store.isDone("Recording 4.m4a") })
        guard case .done(let output, _) = try #require(fx.store.jobs.first).state else { return }
        // The fake engine writes no file; put a transcript where it said it did.
        let escaped = TranscriptRelink.escape(a.standardizedFileURL.path)
        try """
        <meta name="liteecho:audio" content="\(escaped)" />
        <title>Recording 4</title>
        """.write(to: output, atomically: true, encoding: .utf8)

        try fx.store.rename(id, to: "Interview")
        let job = try #require(fx.store.jobs.first)
        guard case .done(let moved, _) = job.state else { Issue.record("not done"); return }
        #expect(moved.lastPathComponent == "Interview.html")
        #expect(!FileManager.default.fileExists(atPath: output.path))
        let html = try String(contentsOf: moved, encoding: .utf8)
        #expect(html.contains("Interview.m4a"))
        #expect(html.contains("<title>Interview</title>"))
        let meta = try #require(TranscriptMetadataStore(paths: fx.paths).load(for: moved))
        #expect(meta.audio.lastPathComponent == "Interview.m4a")
    }

    @Test func renameWaitsUntilTheEngineHasReadTheAudio() async throws {
        let fx = try Fixture()
        defer { fx.cleanup() }
        let a = try fx.audio("Recording stuck.m4a")
        let id = fx.store.addRecording(a, hold: false)
        #expect(await waitUntil { fx.store.isRunning("Recording stuck.m4a") })
        #expect(fx.store.planRename(id, to: "Later") == .failure(.busy))
        #expect(throws: RecordingNaming.RenameProblem.busy) { try fx.store.rename(id, to: "Later") }
        #expect(FileManager.default.fileExists(atPath: a.path))
        fx.store.cancel(id)
    }

    @Test func renameWhileTranscribingMovesTheAudio() async throws {
        let fx = try Fixture()
        defer { fx.cleanup() }
        let a = try fx.audio("Recording slow.m4a")
        let id = fx.store.addRecording(a, hold: false)
        #expect(await waitUntil {
            if case .running(.transcribe, _, _) = fx.store.job(named: "Recording slow.m4a")?.state { return true }
            return false
        })
        try fx.store.rename(id, to: "Renamed")
        #expect(FileManager.default.fileExists(atPath: fx.audioDir.appendingPathComponent("Renamed.m4a").path))
        #expect(fx.store.pendingTranscriptRenames[id]?.lastPathComponent == "Renamed.html")
        fx.store.cancel(id)
    }

    @Test func onlyRecordingsCanBeRenamed() async throws {
        let fx = try Fixture(paused: true)
        defer { fx.cleanup() }
        fx.store.add([try fx.audio("dropped.m4a")])
        let job = try #require(fx.store.jobs.first)
        #expect(!fx.store.canRename(job))
        #expect(fx.store.planRename(job.id, to: "x") == nil)
        try fx.store.rename(job.id, to: "x")
        #expect(fx.store.jobs.first?.audio.lastPathComponent == "dropped.m4a")
    }

    @Test func heldSubtitle() throws {
        var job = Job(audio: URL(fileURLWithPath: "/r/a.m4a"), options: JobOptions(), recorded: true, onHold: true)
        #expect(QueueFormat.subtitle(for: job, duration: nil, finishedIn: nil).hasSuffix("on hold until you start it"))
        job.onHold = nil
        #expect(QueueFormat.subtitle(for: job, duration: nil, finishedIn: nil).hasSuffix("waiting"))
    }

    @Test func recordingHintFollowsTheSettings() {
        let folder = URL(fileURLWithPath: "/Users/me/Documents/Meetings", isDirectory: true)
        #expect(QueueFormat.recordingHint(folder: folder, after: .transcribe)
                == "Saved to Meetings, then transcribed when you stop. Nothing leaves this Mac.")
        #expect(QueueFormat.recordingHint(folder: folder, after: .wait)
                == "Saved to Meetings, then waits in the queue until you start it. Nothing leaves this Mac.")
    }

    @Test func waveColoursRollLeftToRight() {
        // Bar 0 changes first; each bar follows one step later.
        #expect(WaveColors.index(bar: 0, tick: 0) == 0)
        #expect(WaveColors.index(bar: 0, tick: 5) == 1)
        #expect(WaveColors.index(bar: 5, tick: 5) == 0)
        #expect(WaveColors.index(bar: 5, tick: 10) == 1)
        #expect(WaveColors.index(bar: 3, tick: 0) == 3)  // negative steps wrap around
        #expect((0..<40).allSatisfy { (0..<4).contains(WaveColors.index(bar: $0, tick: 7)) })
    }

    @Test func recordingGlyphIsNotATemplate() {
        let image = BrandGlyph.recordingImage(colors: [.white, .blue, .black, .green], tick: 3, levels: [0.2, 1, 0])
        #expect(!image.isTemplate)
        #expect(image.size == NSSize(width: 18, height: 18))
    }
}
