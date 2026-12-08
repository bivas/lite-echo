import AppKit
import Carbon.HIToolbox
import LiteEchoCore
import LiteEchoShared
import SwiftUI

/// Settings › Recording: what to record, where it is saved, and what happens when it stops.
struct RecordingSettingsTab: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Environment(\.recordingDevicesPreview) private var preview
    @StateVar private var microphones: [AudioInputDevice] = []
    @StateVar private var apps: [RunningApp] = []

    struct RunningApp: Hashable {
        var bundleID: String
        var name: String
    }

    var body: some View {
        @Bindable var settings = model.settings
        Form {
            Section("Input") {
                LabeledContent("Record") {
                    ThemedSegmentedPicker("Record", selection: $settings.recordingSource,
                                          options: RecordingSource.allCases.map { ($0, $0.title) })
                        .frame(width: 330)
                }
                Picker("Microphone", selection: $settings.recordingMicrophoneUID) {
                    Text(defaultMicrophoneTitle).tag(String?.none)
                    ForEach(microphones) { Text($0.name).tag(Optional($0.id)) }
                    if let uid = settings.recordingMicrophoneUID, !microphones.contains(where: { $0.id == uid }) {
                        Text("Not connected").tag(Optional(uid))
                    }
                }
                .disabled(!settings.recordingSource.usesMicrophone)
                Picker("Computer audio", selection: appBinding) {
                    Text("All apps").tag(String?.none)
                    ForEach(apps, id: \.bundleID) { Text("\($0.name) only").tag(Optional($0.bundleID)) }
                    if let id = settings.recordingAppBundleID, !apps.contains(where: { $0.bundleID == id }) {
                        Text("\(settings.recordingAppName ?? id) only").tag(Optional(id))
                    }
                }
                .disabled(!settings.recordingSource.usesSystemAudio)
                LabeledContent("Start or stop recording") {
                    ShortcutRecorder(shortcut: $settings.recordingShortcut)
                }
                Toggle("Show the elapsed time in the menu bar", isOn: $settings.showRecordingTimeInMenuBar)
                Toggle("Keep the Mac awake while recording", isOn: $settings.keepAwakeWhileRecording)
                Text("LiteEcho records the microphone unless you choose otherwise. Computer audio needs a separate approval in System Settings › Privacy & Security › Screen & System Audio Recording, which may need an administrator on a managed Mac. With Both, your voice and the computer’s sound are mixed into one file. Audio stays on this Mac.")
                    .font(.caption).foregroundStyle(theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Saving recordings") {
                LabeledContent("Save to") {
                    ThemedSegmentedPicker("Save to", selection: customFolderBinding,
                                          options: [(false, "LiteEcho Recordings"), (true, "Choose a folder…")])
                        .frame(width: 300)
                }
                LabeledContent("Folder") {
                    HStack {
                        Text(displayPath(settings.resolvedRecordingFolder))
                            .font(.system(size: 12, design: .monospaced)).foregroundStyle(theme.secondaryText)
                            .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([settings.resolvedRecordingFolder])
                        }
                        .disabled(!FileManager.default.fileExists(atPath: settings.resolvedRecordingFolder.path))
                    }
                }
                Picker("File name", selection: $settings.recordingNameStyle) {
                    ForEach(RecordingNameStyle.allCases) { Text($0.stem(for: Date())).tag($0) }
                }
                Picker("Format", selection: $settings.recordingFormat) {
                    ForEach(RecordingFormat.allCases) { Text($0.title).tag($0) }
                }
                Text("The transcript goes where General › Save transcripts says. With “Next to the audio file”, it lands in this folder beside the recording. Click a recording’s name in the queue to rename both.")
                    .font(.caption).foregroundStyle(theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("When a recording stops") {
                Picker("When a recording stops", selection: $settings.afterRecording) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Transcribe right away")
                        Text("The recording joins the queue and starts as soon as the queue is free.")
                            .font(.caption).foregroundStyle(theme.secondaryText)
                    }
                    .tag(AfterRecording.transcribe)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Wait for me")
                        Text("The recording joins the queue on hold. Press Transcribe when you’re ready, or discard it.")
                            .font(.caption).foregroundStyle(theme.secondaryText)
                    }
                    .tag(AfterRecording.wait)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(theme.window)
        .onAppear(perform: reload)
    }

    private var defaultMicrophoneTitle: String {
        let name = preview.map(\.defaultMicrophone) ?? AudioDevices.defaultInputName()
        return name.map { "System default (\($0))" } ?? "System default"
    }

    private var appBinding: Binding<String?> {
        Binding(get: { model.settings.recordingAppBundleID }, set: { id in
            model.settings.recordingAppBundleID = id
            if let id { model.settings.recordingAppName = apps.first { $0.bundleID == id }?.name ?? model.settings.recordingAppName }
            else { model.settings.recordingAppName = nil }
        })
    }

    private var customFolderBinding: Binding<Bool> {
        Binding(get: { model.settings.recordingFolder != nil }, set: { custom in
            if custom { chooseFolder() } else { model.settings.recordingFolder = nil }
        })
    }

    private func reload() {
        if let preview {
            microphones = preview.microphones
            apps = preview.apps.map { RunningApp(bundleID: $0.bundleID, name: $0.name) }
            return
        }
        microphones = AudioDevices.inputs()
        let mine = Bundle.main.bundleIdentifier
        apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.bundleIdentifier != mine }
            .compactMap { app in app.bundleIdentifier.map { RunningApp(bundleID: $0, name: app.localizedName ?? $0) } }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url { model.settings.recordingFolder = url }
    }

    private func displayPath(_ url: URL) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return url.path.hasPrefix(home) ? "~" + url.path.dropFirst(home.count) : url.path
    }
}

/// Sample devices and apps for screenshots (LiteEchoSnapshots), so no real device names show.
public struct RecordingDevicesPreview: Sendable {
    public var defaultMicrophone: String
    public var microphones: [AudioInputDevice]
    /// (bundle id, name) of the apps the computer-audio picker offers.
    public var apps: [(bundleID: String, name: String)]

    public init(defaultMicrophone: String, microphones: [AudioInputDevice], apps: [(bundleID: String, name: String)]) {
        self.defaultMicrophone = defaultMicrophone
        self.microphones = microphones
        self.apps = apps
    }
}

private struct RecordingDevicesPreviewKey: EnvironmentKey {
    static let defaultValue: RecordingDevicesPreview? = nil
}

extension EnvironmentValues {
    public var recordingDevicesPreview: RecordingDevicesPreview? {
        get { self[RecordingDevicesPreviewKey.self] }
        set { self[RecordingDevicesPreviewKey.self] = newValue }
    }
}

/// Shows the shortcut (or None) and records a new one from the next key press.
struct ShortcutRecorder: View {
    @Binding var shortcut: RecordingShortcut?
    @StateVar private var listening = false
    @StateVar private var monitor: Any?
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Text(listening ? "Press keys…" : (shortcut?.display ?? "None"))
                .foregroundStyle(shortcut == nil && !listening ? theme.secondaryText : theme.text)
                .frame(minWidth: 90)
                .padding(.vertical, 3).padding(.horizontal, 8)
                .background(RoundedRectangle(cornerRadius: 6).fill(theme.control))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(listening ? theme.accent : theme.separator))
                .accessibilityLabel(shortcut.map { "Shortcut \($0.display)" } ?? "No shortcut")
            Button(listening ? "Cancel" : "Set shortcut…") { listening ? stopListening() : startListening() }
            if shortcut != nil, !listening {
                Button("Clear") { shortcut = nil }
            }
        }
        .onDisappear(perform: stopListening)
    }

    private func startListening() {
        listening = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) { stopListening(); return nil }
            if let made = Self.shortcut(from: event) {
                shortcut = made
                stopListening()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        listening = false
    }

    /// A shortcut needs ⌘, ⌥ or ⌃, so it can't swallow ordinary typing.
    static func shortcut(from event: NSEvent) -> RecordingShortcut? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.intersection([.command, .option, .control]).isEmpty else { return nil }
        var carbon: UInt32 = 0
        var symbols = ""
        if flags.contains(.control) { carbon |= UInt32(controlKey); symbols += "⌃" }
        if flags.contains(.option) { carbon |= UInt32(optionKey); symbols += "⌥" }
        if flags.contains(.shift) { carbon |= UInt32(shiftKey); symbols += "⇧" }
        if flags.contains(.command) { carbon |= UInt32(cmdKey); symbols += "⌘" }
        let key: String
        switch Int(event.keyCode) {
        case kVK_Space: key = "Space"
        case kVK_Return: key = "↩"
        case kVK_Tab: key = "⇥"
        default:
            guard let chars = event.charactersIgnoringModifiers?.uppercased(), !chars.isEmpty,
                  !chars.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
            key = chars
        }
        return RecordingShortcut(keyCode: UInt32(event.keyCode), carbonModifiers: carbon, display: symbols + key)
    }
}
