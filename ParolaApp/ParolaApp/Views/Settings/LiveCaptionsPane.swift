import SwiftUI
import ParolaCore

struct LiveCaptionsPane: View {
    @Environment(AppModel.self) private var model
    @Environment(LiveCaptionsController.self) private var liveCaptions
    @AppStorage(SettingKey.liveCaptionsOpacity.rawValue, store: DefaultsStore.current) private var opacity: Double = SettingKey.liveCaptionsOpacity.defaultDouble
    @AppStorage(SettingKey.liveCaptionsFontSize.rawValue, store: DefaultsStore.current) private var fontSize: Double = SettingKey.liveCaptionsFontSize.defaultDouble
    @AppStorage(WholeMacTap.enabledKey, store: DefaultsStore.current) private var tapsWholeMac = false

    var body: some View {
        @Bindable var settings = model.settings
        SettingsForm {
            Section {
                SettingRow("Listen to",
                           description: "Pick an app to caption only its sound.") {
                    Picker("", selection: $settings.liveCaptionsSourceRaw) {
                        Text("Microphone").tag("microphone")
                        Text("System Audio").tag("systemAudio")
                        let choices = model.captionApps.choices(saved: model.settings.liveCaptionsSourceRaw)
                        if !choices.isEmpty { Divider() }
                        ForEach(choices) { Text(verbatim: $0.title).tag($0.setting) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(minWidth: 220, alignment: .trailing)
                    .axLeaf("LiveCaptions.Picker.Source")
                }
                if let permission = Self.neededPermission(for: model.liveCaptionsSource, wholeMacTap: tapsWholeMac) {
                    permissionRow(permission)
                }
                SettingRow("Live captions",
                           descriptionVerbatim: model.liveCaptionsUnavailableReason ?? String(localized: "Also in the Captions menu (⇧⌘L).")) {
                    Button(liveCaptions.isActive ? "Stop Live Captions" : "Start Live Captions") {
                        model.toggleLiveCaptions()
                    }
                    .disabled(!liveCaptions.isActive && model.liveCaptionsUnavailableReason != nil)
                    .axLeaf("LiveCaptions.Button.StartStop")
                }
                LiveTextModelRow(axID: "LiveCaptions.Picker.LiveModel")
                SettingRow("Translate to", descriptionVerbatim: translateDescription) {
                    Picker("", selection: translateBinding) {
                        CaptionTranslateChoices(model: model)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(minWidth: 220, alignment: .trailing)
                    .disabled(model.captionTranslateDownload != nil)
                    .axLeaf("LiveCaptions.Picker.TranslateTo")
                }
            } footer: {
                VStack(alignment: .leading, spacing: DS.Spacing.hair) {
                    if let note = model.captionTranslateNote {
                        SettingsWarning(note)
                            .axLeaf("LiveCaptions.Label.TranslateNote")
                    }
                    if let warning = model.translateMismatchWarning {
                        SettingsWarning(warning)
                            .axLeaf("LiveCaptions.Label.TranslateWarning")
                    }
                    Text("Live captions show the words in a floating panel that stays above other windows.")
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            SettingsSection("Appearance") {
                SettingRow("Style", description: "Sets the size and the opacity together.") {
                    Picker("", selection: styleBinding) {
                        ForEach(Self.styles, id: \.self) { Text($0.title).tag(Optional($0)) }
                        if matchingStyle == nil { Text("Custom").tag(Optional<LiveCaptionStylePreset>.none) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(minWidth: 140, alignment: .trailing)
                    .axLeaf("LiveCaptions.Picker.Style")
                }
                SettingRow("Size") {
                    HStack(spacing: DS.Spacing.small) {
                        Slider(value: $fontSize, in: 16...40, step: 2)
                            .frame(width: 160)
                            .axLeaf("LiveCaptions.Slider.Size")
                        Text(verbatim: "\(Int(fontSize)) pt")
                            .font(DS.Font.secondaryDigits)
                            .foregroundStyle(DS.Color.secondaryText)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                SettingRow("Opacity") {
                    HStack(spacing: DS.Spacing.small) {
                        Slider(value: $opacity, in: 0.5...1, step: 0.05)
                            .frame(width: 160)
                            .axLeaf("LiveCaptions.Slider.Opacity")
                        Text(AppFormat.percent(opacity))
                            .font(DS.Font.secondaryDigits)
                            .foregroundStyle(DS.Color.secondaryText)
                            .frame(width: 44, alignment: .trailing)
                    }
                }
            }
            ResetPaneButton(scope: .liveCaptions)
        }
        .onAppear { model.capturePermissions.refresh() }
        .task { await model.refreshCaptionTranslateLanguages() }
    }

    private static let styles: [LiveCaptionStylePreset] = [.cinema, .compact, .subtle]

    private var matchingStyle: LiveCaptionStylePreset? {
        Self.styles.first { abs($0.opacity - opacity) < 0.001 && abs($0.fontSize - fontSize) < 0.001 }
    }

    private var styleBinding: Binding<LiveCaptionStylePreset?> {
        Binding(
            get: { matchingStyle },
            set: { preset in
                guard let preset else { return }
                opacity = preset.opacity
                fontSize = preset.fontSize
            }
        )
    }

    private var translateBinding: Binding<String> {
        Binding(
            get: { model.shownLiveCaptionsTranslateTarget },
            set: { raw in Task { await model.chooseLiveCaptionsTranslateTarget(raw) } }
        )
    }

    private var translateDescription: String {
        if let code = model.captionTranslateDownload {
            return String(localized: "Downloading \(SupportedLanguages.displayName(for: code))…")
        }
        if model.captionSourceLanguage == nil {
            return String(localized: "Auto-detect lists more languages once the captions have heard enough to tell the spoken one.")
        }
        return String(localized: "Each line is translated into this language as it's confirmed, on your Mac.")
    }

    /// The one privacy permission a source needs; the microphone's lives in its own pane.
    nonisolated static func neededPermission(for source: CaptionSource, wholeMacTap: Bool = false) -> RecordingSession.Permission? {
        switch source {
        case .microphone: nil
        case .systemAudio: wholeMacTap ? .systemAudioRecording : .screenRecording
        case .app: .systemAudioRecording
        }
    }

    @ViewBuilder
    private func permissionRow(_ permission: RecordingSession.Permission) -> some View {
        switch permission {
        case .systemAudioRecording:
            PermissionRow(
                title: String(localized: "System Audio Recording Only"),
                detail: model.liveCaptionsSource == .systemAudio
                    ? String(localized: "Lets Live Captions hear the whole Mac's audio.")
                    : String(localized: "Lets Live Captions hear one app's audio."),
                granted: model.capturePermissions.systemAudioGranted,
                axID: "LiveCaptions.Button.GrantSystemAudio",
                action: { model.capturePermissions.requestSystemAudio() },
                actionLabel: String(localized: "Allow…")
            )
        default:
            PermissionRow(
                title: String(localized: "Screen & System Audio Recording"),
                detail: String(localized: "Lets Live Captions hear the whole Mac's audio."),
                granted: model.capturePermissions.screenRecordingGranted,
                axID: "LiveCaptions.Button.GrantScreenRecording",
                action: { model.capturePermissions.requestScreenRecording() },
                actionLabel: String(localized: "Allow…")
            )
        }
    }
}

private extension LiveCaptionStylePreset {
    var title: LocalizedStringKey {
        switch self {
        case .cinema: "Cinema"
        case .compact: "Compact"
        case .subtle: "Subtle"
        }
    }
}
