import AppKit
import LiteEchoCore
import LiteEchoShared
import SwiftUI

/// The colour of bar `index` at `tick`: each bar is one step behind the bar to its left, so the
/// theme's colours roll left to right. `stepTicks` ticks per colour.
enum WaveColors {
    static func index(bar: Int, tick: Int, stepTicks: Int = 5, count: Int = 4) -> Int {
        // Floor division, so bars that have not been reached yet wrap round instead of all sharing colour 0.
        let diff = tick - bar
        let raw = diff >= 0 ? diff / stepTicks : -((-diff + stepTicks - 1) / stepTicks)
        return ((raw % count) + count) % count
    }
}

/// The live level meter of a recording, coloured in the theme's wave colours.
struct RecordingWave: View {
    let levels: [Float]
    let tick: Int
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let colors = theme.waveColors.map { Color(rgb: $0) }
        let outline = theme.secondaryText.opacity(0.45)
        Canvas { context, size in
            let count = levels.count
            guard count > 0 else { return }
            let gap: CGFloat = 3
            let width = max(1, (size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            for (i, raw) in levels.enumerated() {
                // With Reduce Motion the bars hold one height and only the colours change, slower.
                let level = reduceMotion ? 0.5 : CGFloat(raw)
                let height = max(4, size.height * (0.12 + 0.88 * level))
                let rect = CGRect(x: CGFloat(i) * (width + gap), y: (size.height - height) / 2,
                                  width: width, height: height)
                let path = Path(roundedRect: rect, cornerRadius: min(2, width / 2))
                let step = reduceMotion ? 10 : 5
                context.fill(path, with: .color(colors[WaveColors.index(bar: i, tick: tick, stepTicks: step)]))
                context.stroke(path, with: .color(outline), lineWidth: 0.5)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Takes the place of the drop zone while a recording runs.
struct RecordingCard: View {
    let recorder: RecordingController
    @StateVar private var confirmDiscard = false
    @Environment(\.theme) private var theme
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                RecordingDot(active: recorder.phase == .recording)
                Text(title).themedHeading(15)
                ForEach(recorder.sourceParts, id: \.self) { part in
                    Text(part).font(.caption).foregroundStyle(theme.text)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Capsule().fill(theme.control))
                        .overlay(Capsule().stroke(theme.danger.opacity(0.35)))
                }
                Spacer()
                Text(recorder.elapsedText)
                    .font(.system(size: 32, weight: .semibold, design: theme.headingDesign)).monospacedDigit()
                    .accessibilityLabel("Recorded \(recorder.elapsedText)")
            }
            RecordingWave(levels: recorder.levels, tick: recorder.tick).frame(height: 64)
            HStack(spacing: 10) {
                if let url = recorder.plannedURL {
                    Text("Saving to \(url.deletingLastPathComponent().lastPathComponent) › \(url.lastPathComponent)")
                        .font(.caption).foregroundStyle(theme.secondaryText)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Button("Discard") { confirmDiscard = true }
                    .buttonStyle(.themedSecondary)
                    .disabled(!recorder.isCapturing)
                Button(recorder.phase == .paused ? "Resume" : "Pause") {
                    recorder.phase == .paused ? recorder.resume() : recorder.pause()
                }
                .buttonStyle(.themedSecondary)
                .disabled(!recorder.isCapturing)
                Button(stopTitle) { recorder.stop() }
                    .buttonStyle(.themedPrimary)
                    .disabled(!recorder.isCapturing)
            }
            HStack(spacing: 4) {
                Text(recorder.store.model.settings.afterRecording == .transcribe
                     ? "LiteEcho transcribes it as soon as you stop."
                     : "When you stop, it waits in the queue until you start it.")
                Button("Change in Settings › Recording") {
                    recorder.store.model.settingsTab = .recording
                    openSettings()
                }
                .buttonStyle(.plain).foregroundStyle(theme.accentText)
            }
            .font(.caption).foregroundStyle(theme.secondaryText)
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: theme.cornerRadius + 4).fill(theme.control))
        .overlay(RoundedRectangle(cornerRadius: theme.cornerRadius + 4).stroke(theme.danger.opacity(0.4)))
        .confirmationDialog("Discard this recording?", isPresented: $confirmDiscard) {
            Button("Discard Recording", role: .destructive) { recorder.discard() }
        } message: {
            Text("What you recorded so far is deleted.")
        }
    }

    private var title: String {
        switch recorder.phase {
        case .starting: "Starting…"
        case .paused: "Paused"
        case .saving: "Saving…"
        default: "Recording"
        }
    }

    private var stopTitle: String {
        recorder.store.model.settings.afterRecording == .transcribe ? "Stop and transcribe" : "Stop and save"
    }
}

/// A red dot that blinks while recording (still when paused or with Reduce Motion).
struct RecordingDot: View {
    let active: Bool
    var size: CGFloat = 11
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateVar private var dim = false

    var body: some View {
        // The repeating animation covers the opacity only; on the whole view it would also keep
        // re-animating the dot's position as the layout settles.
        Circle().fill(theme.danger).frame(width: size, height: size)
            .animation(active && !reduceMotion ? .easeInOut(duration: 0.7).repeatForever() : .default) {
                $0.opacity(active && dim ? 0.3 : 1)
            }
            .onAppear { dim = active && !reduceMotion }
            .onChange(of: active) { _, now in dim = now && !reduceMotion }
            .accessibilityHidden(true)
    }
}

/// The toolbar's Record button; while recording it shows the time and stops.
struct RecordToolbarButton: View {
    let recorder: RecordingController
    @Environment(\.theme) private var theme

    var body: some View {
        if recorder.isActive {
            Button { recorder.stop() } label: {
                HStack(spacing: 6) {
                    RecordingDot(active: recorder.phase == .recording, size: 8)
                    Text(recorder.elapsedText).monospacedDigit()
                    Image(systemName: "stop.fill").font(.system(size: 9))
                    Text("Stop")
                }
                .font(.callout.weight(.semibold))
                .foregroundStyle(theme.danger)
            }
            .disabled(!recorder.isCapturing)
            .help("Stop recording")
            .accessibilityLabel("Stop recording, \(recorder.elapsedText) recorded")
        } else {
            Button { recorder.start() } label: { Label("Record", systemImage: "record.circle") }
                .help(shortcutHelp)
        }
    }

    private var shortcutHelp: String {
        if let shortcut = recorder.store.model.settings.recordingShortcut { return "Start recording (\(shortcut.display))" }
        return "Start recording"
    }
}

/// The recording part of the menu bar window.
struct MenuBarRecordingSection: View {
    let recorder: RecordingController
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RecordingDot(active: recorder.phase == .recording, size: 9)
                Text(recorder.elapsedText).font(.system(size: 24, weight: .semibold)).monospacedDigit()
                Spacer()
                if let url = recorder.plannedURL {
                    Text(url.deletingPathExtension().lastPathComponent).font(.caption)
                        .foregroundStyle(theme.secondaryText).lineLimit(1).truncationMode(.middle)
                }
            }
            HStack(spacing: 8) {
                Button {
                    recorder.phase == .paused ? recorder.resume() : recorder.pause()
                } label: {
                    Text(recorder.phase == .paused ? "Resume" : "Pause").lineLimit(1).padding(.horizontal, 6)
                }
                .buttonStyle(.themedSecondary)
                .fixedSize()
                Button { recorder.stop() } label: {
                    Text(recorder.store.model.settings.afterRecording == .transcribe ? "Stop and transcribe" : "Stop and save")
                        .lineLimit(1).frame(maxWidth: .infinity)
                }
                .buttonStyle(.themedPrimary)
            }
            .disabled(!recorder.isCapturing)
            Button("Discard recording") { recorder.discard() }
                .buttonStyle(.plain).font(.caption).foregroundStyle(theme.danger)
                .disabled(!recorder.isCapturing)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.cornerRadius).fill(theme.soft))
    }
}

/// "Record from" choices in the menu bar window while no recording runs.
struct MenuBarRecordFromPicker: View {
    let settings: AppSettings
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Record from").font(.caption.weight(.semibold)).foregroundStyle(theme.secondaryText)
            ForEach(RecordingSource.allCases) { source in
                Button { settings.recordingSource = source } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                            .opacity(settings.recordingSource == source ? 1 : 0)
                        Text(source.title)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(settings.recordingSource == source ? .isSelected : [])
            }
        }
        .buttonStyle(.plain)
    }
}

/// Inline rename of a recording: the name without its extension, checked as you type.
struct RecordingRenameField: View {
    let job: Job
    let store: QueueStore
    let done: () -> Void
    @StateVar private var name = ""
    @StateVar private var failure: String?
    @FocusState private var focused: Bool
    @Environment(\.theme) private var theme

    private var problem: RecordingNaming.RenameProblem? {
        if case .failure(let problem)? = store.planRename(job.id, to: name) { return problem }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TextField("Recording name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .focused($focused)
                    .onSubmit(commit)
                    .onExitCommand(perform: done)
                Text(".\(job.audio.pathExtension)").foregroundStyle(theme.secondaryText)
                Button("Rename", action: commit)
                    .buttonStyle(.themedPrimary).controlSize(.small)
                    .disabled(problem != nil)
                Button("Cancel", action: done)
                    .buttonStyle(.themedSecondary).controlSize(.small)
            }
            if let message = failure ?? problem.map(\.message), problem != .empty || failure != nil {
                Text(message).font(.caption).foregroundStyle(theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Renames the recording and its transcript together.")
                    .font(.caption).foregroundStyle(theme.secondaryText)
            }
        }
        .onAppear {
            name = job.audio.deletingPathExtension().lastPathComponent
            focused = true
        }
        .onChange(of: name) { _, _ in failure = nil }
    }

    private func commit() {
        guard problem == nil else { return }
        do {
            try store.rename(job.id, to: name)
            done()
        } catch let problem as RecordingNaming.RenameProblem {
            failure = problem.message
        } catch {
            failure = "Could not rename: \(error.localizedDescription)"
        }
    }
}

// MARK: - Drop zone's record half

/// The drop half's icon: the waveform in a tinted circle, the same size as the record button.
struct DropZoneIcon: View {
    let size: CGFloat
    @Environment(\.theme) private var theme

    var body: some View {
        // An accent tint rather than `soft`, which nearly matches the zone's fill in dark themes.
        Circle().fill(theme.accent.opacity(0.16))
            .frame(width: size, height: size)
            .overlay(Image(systemName: "waveform").font(.system(size: size * 0.46)).foregroundStyle(theme.accentText))
            .accessibilityHidden(true)
    }
}

/// The round red button that starts a recording, beside the drop zone.
struct RecordStartButton: View {
    let recorder: RecordingController
    let size: CGFloat
    @StateVar private var hovering = false
    @Environment(\.theme) private var theme

    var body: some View {
        Button { recorder.start() } label: {
            // The ring stays inside `size`, so the button matches the drop half's icon exactly.
            Circle().fill(theme.danger.opacity(hovering ? 0.45 : 0.25))
                .overlay(Circle().fill(theme.danger).padding(4))
                .overlay(Circle().fill(.white).frame(width: size * 0.3, height: size * 0.3))
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(recorder.isActive)
        .onHover { hovering = $0 }
        .help(recorder.store.model.settings.recordingShortcut.map { "Start a new recording (\($0.display))" }
              ?? "Start a new recording")
        .accessibilityLabel("Start a new recording")
    }
}

/// "Microphone ▾": picks what the next recording captures.
struct RecordingSourceMenu: View {
    let settings: AppSettings

    var body: some View {
        Menu {
            Picker("Record from", selection: Bindable(settings).recordingSource) {
                ForEach(RecordingSource.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: Self.symbol(settings.recordingSource))
                Text(settings.recordingSource.title)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.themedSecondary)
        .fixedSize()
        .help("Choose what to record")
        .accessibilityLabel("Record from: \(settings.recordingSource.title)")
    }

    static func symbol(_ source: RecordingSource) -> String {
        switch source {
        case .microphone: "mic"
        case .system: "speaker.wave.2"
        case .both: "mic.and.signal.meter"
        }
    }
}

/// The line between the drop and record halves, with "or" in its middle.
struct OrDivider: View {
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            theme.separator.frame(width: 1).padding(.vertical, 20)
            Text("or").font(.caption.weight(.semibold)).foregroundStyle(theme.secondaryText)
                .padding(.vertical, 6).padding(.horizontal, 4)
                .background(theme.control)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
