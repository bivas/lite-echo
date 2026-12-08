import AppKit
import Carbon.HIToolbox
import Foundation
import LiteEchoCore
import LiteEchoShared
import Observation
import UserNotifications

/// Runs one recording at a time and hands the finished file to the queue.
@MainActor
@Observable
public final class RecordingController {
    public enum Phase: Equatable, Sendable {
        case idle, starting, recording, paused, saving
    }

    public let store: QueueStore
    public private(set) var phase: Phase = .idle
    /// Seconds recorded, not counting pauses.
    public private(set) var elapsed: TimeInterval = 0
    /// Recent input levels (0...1), oldest first; `levelHistory` long.
    public private(set) var levels: [Float] = Array(repeating: 0, count: RecordingController.levelHistory)
    /// Ten steps a second while recording; drives the colour cycle of the wave.
    public private(set) var tick = 0
    /// Where the recording will be saved (the name may still get a number if it is taken by then).
    public private(set) var plannedURL: URL?
    /// What this recording captures (settings may change while it runs).
    public private(set) var source: RecordingSource = .microphone
    public private(set) var microphoneName: String?
    public private(set) var appName: String?
    /// Shown to the user when starting or saving failed.
    public var errorMessage: String?

    public static let levelHistory = 80

    @ObservationIgnored private var recorder: Recorder?
    @ObservationIgnored private var workDir: URL?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var segmentStart: Date?
    @ObservationIgnored private var recordedBefore: TimeInterval = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let meter = LevelMeter()
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private let hotKey = GlobalHotKey()
    @ObservationIgnored private let notifications = RecordingNotifications()

    public init(store: QueueStore) {
        self.store = store
        hotKey.action = { [weak self] in self?.toggle() }
        notifications.onTranscribe = { [weak self] id in self?.store.startHeld(id) }
        notifications.configure()
        watchShortcut()
    }

    /// Snapshot hook only (LiteEchoSnapshots): shows a recording in progress without capturing.
    public func showRecordingForSnapshots(elapsed: TimeInterval, levels: [Float], tick: Int, plannedURL: URL,
                                          source: RecordingSource, microphoneName: String?, appName: String?) {
        phase = .recording
        self.elapsed = elapsed
        self.levels = levels
        self.tick = tick
        self.plannedURL = plannedURL
        self.source = source
        self.microphoneName = microphoneName
        self.appName = appName
    }

    private var settings: AppSettings { store.model.settings }

    public var isActive: Bool { phase != .idle }
    public var isCapturing: Bool { phase == .recording || phase == .paused }

    // MARK: Actions

    /// Starts a recording, or stops the one running (the global shortcut and menu items).
    public func toggle() {
        switch phase {
        case .idle: start()
        case .recording, .paused: stop()
        case .starting, .saving: break
        }
    }

    public func start() {
        guard phase == .idle else { return }
        errorMessage = nil
        let source = settings.recordingSource
        let work = store.model.paths.supportDir.appendingPathComponent("recording", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let config = Recorder.Configuration(source: source, microphoneUID: settings.recordingMicrophoneUID,
                                            appBundleID: settings.recordingAppBundleID,
                                            appName: settings.recordingAppName, workDir: work)
        let recorder = Recorder(configuration: config)
        let meter = meter
        recorder.onLevel = { kind, level in meter.record(kind, level) }
        recorder.onInterrupted = { [weak self] message in
            Task { @MainActor in
                guard let self, self.isCapturing else { return }
                self.errorMessage = message
                self.stop()
            }
        }
        self.recorder = recorder
        self.workDir = work
        self.source = source
        microphoneName = source.usesMicrophone ? Self.microphoneName(uid: settings.recordingMicrophoneUID) : nil
        appName = source.usesSystemAudio ? settings.recordingAppName : nil
        startedAt = Date()
        plannedURL = nextURL(for: startedAt)
        phase = .starting
        Task {
            do {
                try await recorder.start()
                guard self.phase == .starting else { return }
                self.beginCounting()
            } catch {
                self.errorMessage = error.localizedDescription
                self.reset()
            }
        }
    }

    public func pause() {
        guard phase == .recording else { return }
        recorder?.isPaused = true
        if let segmentStart { recordedBefore += Date().timeIntervalSince(segmentStart) }
        segmentStart = nil
        phase = .paused
    }

    public func resume() {
        guard phase == .paused else { return }
        recorder?.isPaused = false
        segmentStart = Date()
        phase = .recording
    }

    /// Stops, saves the file and adds it to the queue.
    public func stop() {
        guard isCapturing, let recorder else { return }
        phase = .saving
        stopCounting()
        let folder = settings.resolvedRecordingFolder
        let format = settings.recordingFormat
        let stem = settings.recordingNameStyle.stem(for: startedAt)
        let transcriptFolder = settings.resolvedOutputFolder
        let hold = settings.afterRecording == .wait
        let work = workDir
        Task {
            let result = await recorder.stop()
            let tracks = result.tracks
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = RecordingNaming.freshURL(stem: stem, format: format, in: folder,
                                                   transcriptFolder: transcriptFolder)
                try await Task.detached(priority: .userInitiated) {
                    try AudioMixer.mix(tracks, to: url, format: format)
                }.value
                if let problem = result.problems.first {
                    // Keep the raw tracks: they may hold more than the mix, and the user should know.
                    let kept = work.map { " The raw audio is kept in \($0.path)." } ?? ""
                    self.errorMessage = "Part of the recording is missing: \(problem) “\(url.lastPathComponent)” has what was recorded until then.\(kept)"
                } else if let work {
                    try? FileManager.default.removeItem(at: work)
                }
                let id = self.store.addRecording(url, hold: hold)
                self.notifications.postSaved(name: url.deletingPathExtension().lastPathComponent,
                                             duration: self.elapsed, jobID: id, held: hold,
                                             enabled: self.store.model.settings.notifyWhenDone)
            } catch {
                // The raw tracks stay in the work folder so nothing is lost.
                self.errorMessage = "The recording could not be saved: \(error.localizedDescription)"
            }
            self.reset()
        }
    }

    /// Stops and throws the recording away.
    public func discard() {
        guard isCapturing, let recorder else { return }
        phase = .saving
        stopCounting()
        let work = workDir
        Task {
            _ = await recorder.stop()
            if let work { try? FileManager.default.removeItem(at: work) }
            self.reset()
        }
    }

    // MARK: Display

    /// "MacBook Pro Microphone", "Computer audio · Zoom", joined when both.
    public var sourceParts: [String] {
        var parts: [String] = []
        if source.usesMicrophone { parts.append(microphoneName ?? "Microphone") }
        if source.usesSystemAudio { parts.append("Computer audio · \(appName ?? "all apps")") }
        return parts
    }

    /// "microphone + computer audio", for one-line summaries.
    public var sourceSummary: String {
        switch source {
        case .microphone: "microphone"
        case .system: "computer audio"
        case .both: "microphone + computer audio"
        }
    }

    public var elapsedText: String { QueueFormat.clock(elapsed) }

    // MARK: Internals

    private func nextURL(for date: Date) -> URL {
        RecordingNaming.freshURL(stem: settings.recordingNameStyle.stem(for: date), format: settings.recordingFormat,
                                 in: settings.resolvedRecordingFolder, transcriptFolder: settings.resolvedOutputFolder)
    }

    private func beginCounting() {
        phase = .recording
        elapsed = 0
        recordedBefore = 0
        segmentStart = Date()
        levels = Array(repeating: 0, count: Self.levelHistory)
        meter.reset()
        if settings.keepAwakeWhileRecording {
            activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .userInitiated],
                                                             reason: "LiteEcho is recording")
        }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.step() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func step() {
        tick &+= 1
        if let segmentStart { elapsed = recordedBefore + Date().timeIntervalSince(segmentStart) }
        let level = phase == .paused ? 0 : meter.take()
        levels.removeFirst()
        levels.append(level)
    }

    private func stopCounting() {
        timer?.invalidate()
        timer = nil
        if let segmentStart { recordedBefore += Date().timeIntervalSince(segmentStart) }
        segmentStart = nil
        elapsed = recordedBefore
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func reset() {
        stopCounting()
        recorder = nil
        workDir = nil
        plannedURL = nil
        phase = .idle
    }

    static func microphoneName(uid: String?) -> String? {
        if let uid, let device = AudioDevices.inputs().first(where: { $0.id == uid }) { return device.name }
        return AudioDevices.defaultInputName()
    }

    private func watchShortcut() {
        withObservationTracking {
            hotKey.register(settings.recordingShortcut)
        } onChange: { [weak self] in
            Task { @MainActor in self?.watchShortcut() }
        }
    }
}

/// The loudest level of each source since the last read; written from audio threads.
final class LevelMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: Float = 0

    func record(_ kind: Recorder.Kind, _ level: Float) {
        lock.withLock { peak = max(peak, level) }
    }

    func take() -> Float {
        lock.withLock { defer { peak = 0 }; return peak }
    }

    func reset() { lock.withLock { peak = 0 } }
}

/// A system-wide key combination (Carbon hot key; needs no Accessibility permission).
final class GlobalHotKey {
    var action: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func register(_ shortcut: RecordingShortcut?) {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        guard let shortcut else { return }
        installHandler()
        let id = EventHotKeyID(signature: OSType(0x4C45_5243), id: 1) // "LERC"
        var made: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.carbonModifiers, id,
                                         GetApplicationEventTarget(), 0, &made)
        if status == noErr { ref = made }
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { hotKey.action?() }
            return noErr
        }, 1, &spec, me, &handler)
    }
}

/// "Recording saved" notifications, with a Transcribe button for held recordings.
final class RecordingNotifications: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let category = "liteecho.recording.held"
    static let transcribeAction = "liteecho.recording.transcribe"
    var onTranscribe: (@MainActor (UUID) -> Void)?
    private var configured = false

    /// Becomes the notification delegate at launch, so "Transcribe" on a notification from an
    /// earlier run of the app still works. Only in the app bundle: a bare binary has no notifications.
    @MainActor
    func configure() {
        guard !configured, Bundle.main.bundleIdentifier != nil else { return }
        configured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let transcribe = UNNotificationAction(identifier: Self.transcribeAction, title: "Transcribe", options: [])
        center.setNotificationCategories([UNNotificationCategory(identifier: Self.category,
                                                                 actions: [transcribe], intentIdentifiers: [])])
    }

    @MainActor
    func postSaved(name: String, duration: TimeInterval, jobID: UUID, held: Bool, enabled: Bool) {
        guard enabled, Bundle.main.bundleIdentifier != nil else { return }
        configure()
        let center = UNUserNotificationCenter.current()
        Task {
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = held ? "Recording saved. Transcribe it now?" : "Recording saved, transcribing now"
            content.body = "\(name) · \(QueueFormat.clock(duration))"
            if held { content.categoryIdentifier = Self.category }
            content.userInfo = ["job": jobID.uuidString]
            try? await center.add(UNNotificationRequest(identifier: "recording-\(jobID.uuidString)",
                                                        content: content, trigger: nil))
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        if response.actionIdentifier == Self.transcribeAction,
           let text = info["job"] as? String, let id = UUID(uuidString: text) {
            Task { @MainActor in self.onTranscribe?(id) }
        }
        completionHandler()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
