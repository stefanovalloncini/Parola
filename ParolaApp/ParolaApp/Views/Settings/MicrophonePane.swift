import SwiftUI
import AppKit
import AVFoundation
import ParolaCore

@MainActor
func openMicrophonePrivacySettings() {
    if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone") {
        NSWorkspace.shared.open(url)
    }
}

struct MicrophonePane: View {
    @Environment(AppModel.self) private var model
    @State private var devices: [AudioInputDevice]?
    @State private var preview: MicPreviewController?
    @State private var previewMeter: LevelMeter?
    @State private var startError: String?
    @State private var startErrorMayBeStale = false
    @State private var micStatus = AVCaptureDevice.authorizationStatus(for: .audio)

    var body: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            Section {
                if micStatus == .denied || micStatus == .restricted {
                    MicrophoneAccessRow { resetMicrophone() }
                }
                MicrophoneOrderRows(devices: devices)
                SettingRow("Live preview",
                           description: "Input level from the selected device, so you can check it before recording.") {
                    LevelMeterReading(meter: previewMeter) { VUMeter(level: $0) }
                        .frame(width: 220, height: 18)
                }
                SettingRow("Auto-stop after",
                           description: "Stops a microphone or system-audio recording once this many minutes pass.") {
                    Picker("", selection: $settings.recordingMaxMinutes) {
                        Text("Never").tag(0)
                        Text("5 min").tag(5)
                        Text("15 min").tag(15)
                        Text("30 min").tag(30)
                        Text("60 min").tag(60)
                        Text("120 min").tag(120)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 140, alignment: .trailing)
                    .axLeaf("Microphone.Picker.AutoStop")
                }
                SettingRow("Count-in",
                           description: "Counts down in the main window before recording starts. Press Esc to cancel.") {
                    Picker("", selection: $settings.recordingCountInSeconds) {
                        Text("Off").tag(0)
                        Text("3 seconds").tag(3)
                        Text("5 seconds").tag(5)
                        Text("10 seconds").tag(10)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 140, alignment: .trailing)
                    .axLeaf("Microphone.Picker.CountIn")
                }
                SettingRow("When a recording stops",
                           description: "“Save the audio only” skips the transcript. Apple Shortcuts and MCP always transcribe.") {
                    Picker("", selection: $settings.recordingStopAction) {
                        ForEach(RecordingStopAction.allCases) { action in
                            Text(action.label).tag(action)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 180, alignment: .trailing)
                    .axLeaf("Microphone.Picker.WhenRecordingStops")
                }
            } footer: {
                if let startError {
                    MicErrorBanner(message: startError, status: micStatus, reset: startErrorReset)
                }
            }

            SettingsSection("While recording") {
                SettingRow("Mute your Mac's sound while recording",
                           description: "So playback doesn't end up in the transcript. The sound comes back when the recording stops.") {
                    Toggle("", isOn: $settings.autoMuteWhileRecording).labelsHidden()
                        .axLeaf("Microphone.Toggle.AutoMute")
                }
                SettingRow("Pause Music, Spotify, YouTube",
                           description: "Sends a pause command to whatever app is playing media when a mic recording starts, and resumes when it stops. System-audio recordings never pause media.") {
                    Toggle("", isOn: $settings.autoPauseMediaWhileRecording).labelsHidden()
                        .axLeaf("Microphone.Toggle.AutoPauseMedia")
                }
            }
            SettingHelper(text: "Both apply to dictation too. A system audio recording never mutes your Mac.")

            if RecordControl.primarySource(features: model.features) != nil {
                RecordingControlsSection(pane: "Microphone")
            }
            ResetPaneButton(scope: .microphone)
        }
        .onAppear {
            micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
            startPreview()
        }
        .task {
            let lookup = model.inputDevicesLookup
            let listed = await AppModel.askCoreAudio { lookup() }
            devices = listed
            model.rememberInputNames(from: listed)
        }
        .onDisappear { stopPreview() }
        .onChange(of: previewDeviceUID) { _, _ in
            stopPreview()
            startPreview()
        }
    }

    /// A test host never opens the real microphone: an engine left waiting on CoreAudio there stalls every later CoreAudio call in the host.
    static func opensPreview(
        sideEffects: Set<BootstrapSideEffect>, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Bool {
        sideEffects.contains(.microphonePreview) && !TestHostSandbox.isTestHost(environment)
    }

    /// The input a take would open: until CoreAudio answers, the first choice, as a take with one choice opens it.
    private var previewDeviceUID: String? {
        guard let devices else { return model.preferredInputDeviceUID }
        return MicrophoneOrder.choice(order: model.settings.inputDeviceOrder.map(\.uid), connected: devices)
    }

    /// Until CoreAudio answers, nothing is known to be disconnected.
    static func savedDeviceDisconnected(savedUID: String, devices: [AudioInputDevice]?) -> Bool {
        guard let devices, !savedUID.isEmpty else { return false }
        return !devices.contains { $0.uid == savedUID }
    }

    private func startPreview() {
        stopPreview()
        startError = nil
        startErrorMayBeStale = false
        guard Self.opensPreview(sideEffects: model.activeSideEffects) else { return }
        let controller = MicPreviewController(deviceUID: previewDeviceUID)
        preview = controller
        Task {
            do {
                let meter = try await controller.start()
                if preview === controller { previewMeter = meter }
            } catch {
                guard preview === controller else { return }
                startError = FailureText.message(for: error)
                startErrorMayBeStale = (error as? MicrophoneUnavailable).map {
                    RecordingSession.Permission.mayBeStale(.microphone, coreText: $0.problem.text)
                } ?? false
            }
        }
    }

    private func stopPreview() {
        let controller = preview
        preview = nil
        if let controller {
            Task { await controller.stop() }
        }
        previewMeter = nil
    }

    private var startErrorReset: (() -> Void)? {
        guard startErrorMayBeStale else { return nil }
        return { resetMicrophone() }
    }

    private func resetMicrophone() {
        Task {
            await model.resetAndAskAgain(.microphone)
            micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
            startPreview()
        }
    }
}

/// The microphones a take tries, first to last, with the connected ones not listed yet to add.
struct MicrophoneOrderRows: View {
    let devices: [AudioInputDevice]?
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingRow("Microphones",
                   description: "Recordings, dictation and live captions use the first microphone in the list that is connected, or the system default when none is.") {
            Menu("Add Microphone") {
                ForEach(addable) { device in
                    Button(device.name) { model.addInputDevice(device) }
                }
            }
            .disabled(addable.isEmpty)
            .fixedSize()
            .axLeaf("Microphone.Menu.AddMicrophone")
        }
        ForEach(Array(model.settings.inputDeviceOrder.enumerated()), id: \.element.uid) { index, mic in
            LabeledContent {
                HStack(spacing: DS.Spacing.small) {
                    Button { model.moveInputDevice(mic.uid, by: -1) } label: { Image(systemName: "arrow.up") }
                        .disabled(index == 0)
                        .help("Move Up")
                        .accessibilityLabel("Move Up")
                        .axLeaf("Microphone.Button.MoveUp.\(index)")
                    Button { model.moveInputDevice(mic.uid, by: 1) } label: { Image(systemName: "arrow.down") }
                        .disabled(index == model.settings.inputDeviceOrder.count - 1)
                        .help("Move Down")
                        .accessibilityLabel("Move Down")
                        .axLeaf("Microphone.Button.MoveDown.\(index)")
                    Button { model.removeInputDevice(mic.uid) } label: { Image(systemName: "minus.circle") }
                        .help("Remove")
                        .accessibilityLabel("Remove")
                        .axLeaf("Microphone.Button.Remove.\(index)")
                }
                .buttonStyle(.borderless)
            } label: {
                if mic.name.isEmpty {
                    Text("Saved microphone")
                } else {
                    Text(verbatim: mic.name)
                }
                if let status = status(of: mic) {
                    Text(status)
                }
            }
        }
    }

    private var addable: [AudioInputDevice] {
        (devices ?? []).filter { device in !model.settings.inputDeviceOrder.contains { $0.uid == device.uid } }
    }

    private func status(of mic: PreferredMicrophone) -> LocalizedStringKey? {
        guard let devices else { return nil }
        if MicrophonePane.savedDeviceDisconnected(savedUID: mic.uid, devices: devices) { return "Not connected" }
        return model.checkedInputUID(among: devices) == mic.uid ? "In use" : nil
    }
}

/// Shown while the microphone is denied: what is wrong, and the ways to fix it.
struct MicrophoneAccessRow: View {
    var reset: () -> Void = {}

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                Button("Open System Settings…") { openMicrophonePrivacySettings() }
                    .axLeaf("Microphone.Button.OpenAccessSettings")
                Button("Reset and ask again", action: reset)
                    .axLeaf("Microphone.Button.ResetAccess")
            }
        } label: {
            Label {
                Text("Microphone access is off")
            } icon: {
                Image(systemName: "mic.slash.fill")
                    .foregroundStyle(DS.Palette.warning)
            }
            Text("Parola needs the microphone to record and dictate.")
            Text(verbatim: FailureText.staleGrant())
        }
    }
}

@MainActor
final class MicPreviewController {
    let source: any LiveAudioSource

    convenience init(deviceUID: String?) {
        self.init(source: MicAudioSource(deviceUID: deviceUID, filePrefix: RecordingScratch.previewPrefix))
    }

    init(source: any LiveAudioSource) {
        self.source = source
    }

    func start() async throws -> LevelMeter {
        try await source.start()
        return source.levelMeter
    }

    /// Reaches a start still opening too: the source closes what that start opens.
    func stop() async {
        await source.cancel()
    }
}

struct MicErrorBanner: View {
    let message: String
    let status: AVAuthorizationStatus
    /// Set when the failure can be a grant macOS shows as on but no longer honours.
    var reset: (() -> Void)?

    static func offersSystemSettings(for status: AVAuthorizationStatus) -> Bool {
        status == .denied || status == .restricted
    }

    private var hint: String {
        if Self.offersSystemSettings(for: status) {
            return String(localized: "Open System Settings → Privacy & Security → Microphone and grant Parola access.")
        }
        return String(localized: "Pick a different device or reconnect the current one.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.hair) {
            SettingsWarning(String(localized: "Couldn't open microphone"))
            Text(message)
                .textSelection(.enabled)
            Text(hint)
            if reset != nil, !message.hasSuffix(FailureText.staleGrant()) {
                Text(verbatim: FailureText.staleGrant())
            }
            HStack(spacing: 8) {
                if Self.offersSystemSettings(for: status) || reset != nil {
                    Button("Open System Settings…") { openMicrophonePrivacySettings() }
                        .axLeaf("Microphone.Button.OpenSystemSettings")
                }
                if let reset {
                    Button("Reset and ask again", action: reset)
                        .axLeaf("Microphone.Button.ResetPermission")
                }
            }
            .controlSize(.small)
        }
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct VUMeter: View {
    let level: Float

    private static let segments = 16

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 2) {
                ForEach(0..<Self.segments, id: \.self) { idx in
                    let threshold = Float(idx + 1) / Float(Self.segments)
                    let lit = level >= threshold
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(color(for: idx, lit: lit))
                        .frame(width: max(2, (proxy.size.width - CGFloat(Self.segments - 1) * 2) / CGFloat(Self.segments)))
                }
            }
        }
    }

    private func color(for idx: Int, lit: Bool) -> Color {
        if !lit { return Color.primary.opacity(0.10) }
        let fraction = Float(idx) / Float(Self.segments - 1)
        if fraction > 0.85 { return DS.Color.danger }
        if fraction > 0.65 { return DS.Palette.warning }
        return DS.Palette.success
    }
}

/// The switches for the take's menu bar item and pill, and the marker labels: in the Microphone pane, or in Record Meetings for a build without one.
struct RecordingControlsSection: View {
    /// The pane it sits in, which its switches' identifiers start with.
    let pane: String
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        SettingsSection("Recording controls") {
            SettingRow("Show the recording in the menu bar",
                       description: "The time stays in the menu bar while you record, with the recording's controls in its menu.") {
                Toggle("", isOn: $settings.showRecordingStatusItem).labelsHidden()
                    .accessibilityLabel("Show the recording in the menu bar")
                    .axLeaf("\(pane).Toggle.ShowRecordingStatusItem")
            }
            SettingRow("Show a floating recording pill when Parola is in the background",
                       descriptionVerbatim: String(localized: "The time and a Stop button float over other apps. Drag the pill wherever you like.")
                           + " " + String(localized: "During a recording with a live transcript, it opens as the Live Transcript panel.")) {
                Toggle("", isOn: $settings.showRecordingPill).labelsHidden()
                    .accessibilityLabel("Show a floating recording pill when Parola is in the background")
                    .axLeaf("\(pane).Toggle.ShowRecordingPill")
            }
            MarkerLabelRows(pane: pane)
        }
    }
}

/// The labels a marker can take while recording: add, rename, reorder, remove.
struct MarkerLabelRows: View {
    let pane: String
    @Environment(AppModel.self) private var model

    var body: some View {
        SettingRow("Marker labels",
                   description: "While recording, hold or Control-click the marker button to pick one. The Recording menu and the menu bar item list them too. Up to 6, each up to 24 characters.") {
            Button("Add Label") { model.addMarkerLabel() }
                .disabled(!model.canAddMarkerLabel)
                .axLeaf("\(pane).Button.AddMarkerLabel")
        }
        ForEach(Array(model.settings.markerLabels.indices), id: \.self) { index in
            LabeledContent {
                HStack(spacing: DS.Spacing.small) {
                    Button { model.moveMarkerLabel(at: index, by: -1) } label: { Image(systemName: "arrow.up") }
                        .disabled(index == 0)
                        .help("Move Up")
                        .accessibilityLabel(String(localized: "Move \(name(at: index)) Up"))
                        .axLeaf("\(pane).Button.MarkerLabelUp.\(index)")
                    Button { model.moveMarkerLabel(at: index, by: 1) } label: { Image(systemName: "arrow.down") }
                        .disabled(index == model.settings.markerLabels.count - 1)
                        .help("Move Down")
                        .accessibilityLabel(String(localized: "Move \(name(at: index)) Down"))
                        .axLeaf("\(pane).Button.MarkerLabelDown.\(index)")
                    Button { model.removeMarkerLabel(at: index) } label: { Image(systemName: "minus.circle") }
                        .help("Remove")
                        .accessibilityLabel(String(localized: "Remove \(name(at: index))"))
                        .axLeaf("\(pane).Button.MarkerLabelRemove.\(index)")
                }
                .buttonStyle(.borderless)
            } label: {
                TextField(String(localized: "Label \(index + 1)"), text: text(at: index), prompt: Text("Label"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                    .axLeaf("\(pane).TextField.MarkerLabel.\(index)")
            }
        }
    }

    private func name(at index: Int) -> String {
        let typed = model.settings.markerLabels.indices.contains(index)
            ? model.settings.markerLabels[index].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return typed.isEmpty ? String(localized: "Label \(index + 1)") : typed
    }

    private func text(at index: Int) -> Binding<String> {
        Binding(
            get: { model.settings.markerLabels.indices.contains(index) ? model.settings.markerLabels[index] : "" },
            set: { model.renameMarkerLabel(at: index, to: $0) }
        )
    }
}
