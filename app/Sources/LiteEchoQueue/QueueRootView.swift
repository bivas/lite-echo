import AppKit
import LiteEchoCore
import LiteEchoShared
import SwiftUI
import UniformTypeIdentifiers

/// The main window: options sidebar, drop zone, queue and status bar.
public struct QueueRootView: View {
    private let store: QueueStore
    private let recorder: RecordingController?
    @StateVar private var isTargeted = false
    @StateVar private var isHovering = false
    @StateVar private var pendingConfirmation: PendingConfirmation?
    @Environment(\.theme) private var theme
    @Environment(\.openSettings) private var openSettings

    public init(store: QueueStore, recorder: RecordingController? = nil) {
        self.store = store
        self.recorder = recorder
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                QueueSidebar(settings: store.model.settings, model: store.model)
                    .frame(width: 280)
                theme.separator.frame(width: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if let recorder, recorder.isActive {
                            RecordingCard(recorder: recorder)
                                // Files dropped while recording still join the queue.
                                .onDrop(of: [.fileURL], isTargeted: nil) { handleDrop($0) }
                        } else {
                            dropZone
                        }
                        queueHeader
                        queueList
                    }
                    .padding(24)
                }
                .frame(maxWidth: .infinity)
                .background(theme.window)
            }
            theme.separator.frame(height: 1)
            statusBar
        }
        .toolbar {
            ToolbarItemGroup {
                if let recorder { RecordToolbarButton(recorder: recorder) }
                Button { addFilesWithPanel() } label: { Label("Add Files…", systemImage: "plus") }
                    .keyboardShortcut("o", modifiers: .command)
                    .help("Add audio or video files")
                Button { store.isPaused.toggle() } label: {
                    Text(store.isPaused ? "Start" : "Pause").fontWeight(.semibold)
                }
                .help(store.isPaused ? "Start the queue" : "Pause the queue after the current file")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button { openPreferences() } label: { Label("Preferences", systemImage: "gearshape") }
                    .help("Open Preferences")
            }
        }
        .onChange(of: store.model.modelsReady) { _, ready in
            if ready { store.modelsMayBeReady() }
        }
        .alert("Recording", isPresented: Binding(get: { recorder?.errorMessage != nil },
                                                 set: { if !$0 { recorder?.errorMessage = nil } })) {
            Button("OK", role: .cancel) { recorder?.errorMessage = nil }
        } message: {
            Text(recorder?.errorMessage ?? "")
        }
        .sheet(isPresented: Bindable(store.model).showVoiceMemoImport) {
            VoiceMemoFlowSheet(store: store).themed(store.model.settings)
        }
    }

    /// Opens Settings on Models when a model is missing, else on General.
    private func openPreferences() {
        store.model.settingsTab = store.model.modelsReady ? .general : .models
        openSettings()
    }

    // MARK: Drop zone

    /// The drop zone, and beside it (when recording is available) "or" and a way to start a
    /// recording. Both halves share one grid, so their icons, titles, helper text and buttons line
    /// up row by row.
    private var dropZone: some View {
        let shape = RoundedRectangle(cornerRadius: theme.cornerRadius + 4)
        return Grid(horizontalSpacing: Self.halfGap, verticalSpacing: 10) {
            GridRow {
                dropHalf { DropZoneIcon(size: Self.iconSize) }
                if let recorder { RecordStartButton(recorder: recorder, size: Self.iconSize) }
            }
            GridRow {
                dropHalf { Text("Drop audio or video files, or click to choose").themedHeading(15) }
                if recorder != nil { Text("Start a new recording").themedHeading(15) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            GridRow(alignment: .top) {
                dropHalf {
                    Text("m4a, mp3, wav, mp4, mov and anything else FFmpeg reads. Files are processed on this Mac only.")
                }
                if recorder != nil {
                    Text(QueueFormat.recordingHint(folder: store.model.settings.resolvedRecordingFolder,
                                                   after: store.model.settings.afterRecording))
                }
            }
            .font(.callout).foregroundStyle(theme.secondaryText)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 380)
            GridRow {
                Button { store.model.showVoiceMemoImport = true } label: {
                    Label("Import from Voice Memos…", systemImage: "mic")
                }
                .buttonStyle(.themedSecondary)
                .help("Pick recordings from the Voice Memos app")
                if recorder != nil { RecordingSourceMenu(settings: store.model.settings) }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 26)
        // The whole drop half opens the file picker; its texts let clicks through to this button.
        .background(alignment: .leading) {
            GeometryReader { proxy in
                Button { addFilesWithPanel() } label: { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .frame(width: recorder == nil ? proxy.size.width : proxy.size.width / 2)
                    .accessibilityLabel("Add audio files")
                    .accessibilityHint("Opens a file picker; you can also drop files here")
                    .onHover { inside in
                        if inside, !isHovering { NSCursor.pointingHand.push(); isHovering = true }
                        else if !inside, isHovering { NSCursor.pop(); isHovering = false }
                    }
            }
        }
        .overlay { if recorder != nil { OrDivider() } }
        .background(shape.fill(isTargeted ? theme.soft : theme.control))
        .overlay(shape.strokeBorder(theme.hasGlow || isTargeted ? theme.accent : theme.secondaryText.opacity(0.55),
                                    style: StrokeStyle(lineWidth: 2, dash: [6, 4])))
        .themedGlow(isTargeted)
        .onDisappear { if isHovering { NSCursor.pop(); isHovering = false } }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers)
        }
    }

    static let iconSize: CGFloat = 56
    /// Room between the halves for the divider and its "or".
    static let halfGap: CGFloat = 57

    /// A cell of the drop half: drawn, but clicks go to the file-picker button behind it.
    private func dropHalf<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            accepted = true
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in store.add([url]) }
            }
        }
        return accepted
    }

    private func addFilesWithPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio, .movie, .audiovisualContent]
        panel.message = "Choose audio or video files to transcribe"
        if panel.runModal() == .OK { store.add(panel.urls) }
    }

    // MARK: Queue

    private var queueHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Queue").themedHeading(18)
            Text(store.jobs.count == 1 ? "1 file" : "\(store.jobs.count) files")
                .font(.callout).foregroundStyle(theme.secondaryText)
            Spacer()
            Button("Clear finished") { pendingConfirmation = store.request(.clearFinished(in: store.jobs)) }
                .buttonStyle(.themedSecondary)
                .disabled(!store.jobs.contains { $0.state.isFinished })
                .queueConfirmation($pendingConfirmation, store: store)
        }
    }

    @ViewBuilder private var queueList: some View {
        if store.jobs.isEmpty {
            Text("No files yet. Drop some above or choose Add Files….")
                .font(.callout).foregroundStyle(theme.secondaryText)
                .frame(maxWidth: .infinity).padding(24)
                .overlay(RoundedRectangle(cornerRadius: theme.cornerRadius).stroke(theme.separator))
        } else {
            VStack(spacing: 0) {
                ForEach(store.jobs) { job in
                    QueueRow(job: job, store: store)
                    if job.id != store.jobs.last?.id { theme.separator.frame(height: 1) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: theme.cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: theme.cornerRadius).stroke(theme.separator))
        }
    }

    // MARK: Status bar

    private var statusText: String {
        let queue = QueueFormat.statusBar(jobs: store.jobs, isPaused: store.isPaused, languages: store.model.languages)
        guard let recorder, recorder.isActive else { return queue }
        let state = recorder.phase == .paused ? "Recording paused" : "Recording"
        return "\(state) · \(recorder.elapsedText) · \(recorder.sourceSummary) · \(queue)"
    }

    private var statusBar: some View {
        HStack {
            Text(statusText).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(store.model.engineInfo.map { "Runs offline · engine liteecho \($0.version)" } ?? "Runs offline")
        }
        .font(.caption).foregroundStyle(theme.secondaryText)
        .padding(.horizontal, 16).frame(height: 28)
        .background(theme.bar)
    }
}
