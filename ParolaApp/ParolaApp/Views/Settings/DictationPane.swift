import SwiftUI
import ParolaCore
import ParolaDictation

struct DictationPane: View {
    @Environment(AppModel.self) private var model
    @State private var customApps: [(bundleID: String, name: String)] = []

    private var fitsApp: Bool { model.settings.dictationCleanupPromptID == DictationModePreset.fitsAppID }

    /// Fits the app has a style only in an app, so the preview shows the one Mail gets.
    private var currentModeName: String? {
        model.dictationStyleName(id: model.dictationStyleID(for: fitsApp ? DictationMenuApp(bundleID: "com.apple.mail", name: "Mail") : nil))
    }

    var body: some View {
        @Bindable var userSettings = model.settings
        return SettingsForm {
            SettingsSection {
                SettingRow("Enable dictation",
                           descriptionVerbatim: enableDescription) {
                    Toggle("", isOn: $userSettings.dictationEnabled).labelsHidden()
                        .axLeaf("Dictation.Toggle.Enabled")
                }
            }
            DictationPermissionsSection(permissions: model.dictationPermissions) {
                Task { await model.resetAndAskAgain(.accessibility) }
            }
            Group {
                settings
            }
            .disabled(!model.settings.dictationEnabled)
            DictationHistorySection()
            more
                .disabled(!model.settings.dictationEnabled)
            ResetPaneButton(scope: .dictation)
        }
        .onAppear {
            customApps = model.customDictationOverrideApps()
            model.dictationPermissions.refresh()
        }
        .onChange(of: model.settings.dictationPerAppOverridesJSON) { _, _ in
            customApps = model.customDictationOverrideApps()
        }
    }

    @ViewBuilder
    private var settings: some View {
        @Bindable var userSettings = model.settings
        SettingsSection("Starting and stopping") {
            SettingRow("Dictation shortcut",
                       descriptionVerbatim: activationDescription) {
                HotkeyRecorder(
                    keyCode: $userSettings.dictationKeyCode,
                    modifierRawValue: $userSettings.dictationKeyModifiers,
                    allowsLoneModifier: true,
                    otherShortcuts: model.storedShortcuts(besides: nil),
                    checksShiftedCombination: true,
                    onRecordingChanged: { model.dictationKeyRecordingChanged($0) }
                )
            }
            .help(model.dictationLoneKey == nil ? "" : String(localized: "Pressed with another key, as in a shortcut, it doesn't start dictation."))
            GlobeKeyNote(axID: "Dictation.Button.OpenKeyboardSettings")
            SettingRow("How the shortcut works",
                       description: model.settings.dictationMode.note) {
                Picker("", selection: $userSettings.dictationModeRaw) {
                    ForEach(DictationMode.allCases, id: \.rawValue) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 200, alignment: .trailing)
                .axLeaf("Dictation.Picker.Mode")
            }
            SettingRow("Play sounds",
                       description: "When dictation starts, when the text goes in, and when something goes wrong.") {
                Toggle("", isOn: $userSettings.dictationSounds).labelsHidden()
                    .axLeaf("Dictation.Toggle.Sounds")
            }
        }
        SettingsSection("Preview") {
            DictationHUDPreview(
                style: model.settings.dictationIndicatorStyle,
                modeName: currentModeName
            )
            SettingRow("Indicator style",
                       descriptionVerbatim: model.settings.dictationIndicatorStyle.description) {
                Picker("", selection: $userSettings.dictationIndicatorStyleRaw) {
                    ForEach(DictationIndicatorStyle.allCases) { style in
                        Text(style.displayName).tag(style.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 200, alignment: .trailing)
                .axLeaf("Dictation.Picker.IndicatorStyle")
            }
        }
        SettingsSection("Model and language") {
            DictationModelRow()
            SettingRow("Use the keyboard's language",
                       description: "Listens in the language of the keyboard layout you're typing with.") {
                Toggle("", isOn: $userSettings.dictationMatchesKeyboardLanguage).labelsHidden()
                    .axLeaf("Dictation.Toggle.MatchKeyboardLanguage")
            }
            .help("A language set for the app or website still wins.")
        }
        SettingsSection("The text") {
            SettingRow("Cleanup style",
                       description: "“Voice” keeps your words as spoken. The others let the AI rewrite them.") {
                DictationModeRow(selectedID: $userSettings.dictationCleanupPromptID)
            }
            if fitsApp { FittedAppsRow() }
            SettingRow("Strip self-corrections",
                       description: "Leaves out what you take back with “scratch that” or “wait, no”.") {
                Toggle("", isOn: $userSettings.dictationStripSelfCorrections).labelsHidden()
                    .axLeaf("Dictation.Toggle.StripSelfCorrections")
            }
            .help("Also takes out “I mean”: “Monday, I mean, Tuesday” becomes “Monday, Tuesday”.")
            SettingRow("Spoken punctuation",
                       descriptionVerbatim: spokenPunctuationDescription) {
                Toggle("", isOn: spokenPunctuationBinding).labelsHidden()
                    .disabled(!VoiceCommands.supports(language: model.settings.selectedLanguage))
                    .axLeaf("Dictation.Toggle.SpokenPunctuation")
            }
            .help("Until you change it, it's on for the styles that clean up and off for Voice; Reset brings that back.")
            SettingRow("Press Return after inserting",
                       description: "Sends the message or runs the command each time.") {
                Toggle("", isOn: $userSettings.dictationPressesReturn).labelsHidden()
                    .axLeaf("Dictation.Toggle.PressesReturn")
            }
            SettingRow("Send by saying “send”",
                       description: "End a dictation with “send”, “invia”, “enviar”, “envoyer” or “senden” and Parola presses Return.") {
                Toggle("", isOn: $userSettings.dictationEndWordSends).labelsHidden()
                    .axLeaf("Dictation.Toggle.EndWordSends")
            }
        }
        SettingsSection("What the AI may read to spell names right") {
            SettingRow("Use text around the cursor",
                       descriptionVerbatim: fieldContextDescription) {
                Toggle("", isOn: $userSettings.dictationContextField).labelsHidden()
                    .axLeaf("Dictation.Toggle.ContextField")
            }
            if model.settings.dictationContextField, model.resolvedLanguageModelChoice(for: .dictationCleanup).isRemote {
                SettingRow("Also send to online services",
                           description: "Your cleanup runs on an online service. Off, the text around the cursor stays on this Mac.") {
                    Toggle("", isOn: $userSettings.dictationContextFieldOnline).labelsHidden()
                        .axLeaf("Dictation.Toggle.ContextFieldOnline")
                }
            }
            SettingRow("Include selected text",
                       description: "The text you have highlighted. Needs the Accessibility permission.") {
                Toggle("", isOn: $userSettings.dictationContextSelection).labelsHidden()
                    .axLeaf("Dictation.Toggle.ContextSelection")
            }
            SettingRow("Include clipboard",
                       description: "What you copied last. Leave it off if you copy passwords or other private things.") {
                Toggle("", isOn: $userSettings.dictationContextClipboard).labelsHidden()
                    .axLeaf("Dictation.Toggle.ContextClipboard")
            }
            SettingRow("Include what's on screen",
                       description: "The text in the front window. Slower, and needs the Screen Recording permission.") {
                Toggle("", isOn: $userSettings.dictationContextScreen).labelsHidden()
                    .axLeaf("Dictation.Toggle.ContextScreen")
            }
        }
        SettingHelper(text: "The style Voice sends none of this to an AI. If your cleanup runs on an online service, selected text, the clipboard and the screen go to it when they are on.")

        SettingsSection("Apps and websites") {
            SettingsFold("Different settings for some apps", leaf: "Dictation.Fold.Apps", startsOpen: !model.dictationWorkflows().isEmpty) {
                ForEach(AppModel.dictationOverrideApps, id: \.bundleID) { app in
                    WorkflowRow(app: app, isRemovable: false)
                }
                ForEach(customApps, id: \.bundleID) { app in
                    WorkflowRow(app: app, isRemovable: true)
                }
                LabeledContent {
                    Button("Add App…") {
                        model.presentAddDictationAppPanel()
                        customApps = model.customDictationOverrideApps()
                    }
                    .axLeaf("Dictation.Button.AddApp")
                } label: {
                    Text("Used while you dictate into that app. In a browser, a rule for a website comes before the app's row.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var more: some View {
        @Bindable var userSettings = model.settings
        return SettingsSection {
            SettingsFold("More", leaf: "Dictation.Fold.More") {
                SettingRow("Indicator opacity",
                           description: "Fades the background only. The words and the level bars stay solid.") {
                    HStack(spacing: 8) {
                        Slider(value: $userSettings.dictationHudOpacity, in: 0.4...1.0)
                            .frame(width: 160)
                            .axLeaf("Dictation.Slider.HudOpacity")
                        Text(AppFormat.percent(model.settings.dictationHudOpacity))
                            .font(DS.Font.secondaryDigits)
                            .foregroundStyle(DS.Color.secondaryText)
                            .frame(width: 56, alignment: .trailing)
                    }
                }
                SettingRow("Wait before pasting",
                           description: "Raise it if an app misses the beginning of the text.") {
                    HStack(spacing: 8) {
                        Slider(value: pasteDelayBinding, in: 0...1000, step: 50)
                            .frame(width: 160)
                            .axLeaf("Dictation.Slider.PasteDelay")
                        Text("\(model.settings.dictationPasteDelayMs) ms")
                            .font(DS.Font.secondaryDigits)
                            .foregroundStyle(DS.Color.secondaryText)
                            .frame(width: 56, alignment: .trailing)
                    }
                }
            }
        }
    }

    private var enableDescription: String {
        String(localized: "Speak into any app with the shortcut, or from the microphone in the menu bar.")
    }

    private var isBareFunctionKey: Bool {
        guard model.settings.dictationModifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else { return false }
        let name = HotkeyDisplay.keyName(forKeyCode: model.settings.dictationKeyCode)
        return name.count >= 2 && name.first == "F" && name.dropFirst().allSatisfy(\.isNumber)
    }

    private var activationDescription: String {
        var text = String(localized: "Click, then press the keys. One key alone works too: Fn, right ⌘ or right ⌥.")
        if model.dictationLoneKey == nil, isBareFunctionKey {
            text += " " + String(localized: "Bare F-keys need Fn unless “standard function keys” is on in Keyboard settings.")
        }
        return text
    }

    private var fieldContextDescription: String {
        var text = String(localized: "Continues your sentence and spells names as they are there. Password fields are never read, and the text isn't kept.")
        if !model.dictationPermissions.accessibilityGranted {
            text += " " + String(localized: "Needs Accessibility permission.")
        }
        return text
    }

    private var spokenPunctuationDescription: String {
        var text = String(localized: "“Comma” or “new line” becomes the mark itself, in English, Italian, Spanish, French and German.")
        if !VoiceCommands.supports(language: model.settings.selectedLanguage) {
            text += " " + String(localized: "Choose one of these as the language to use it.")
        }
        return text
    }

    private var spokenPunctuationBinding: Binding<Bool> {
        Binding(
            get: { VoiceCommands.supports(language: model.settings.selectedLanguage) && model.dictationSpokenPunctuationIsOn(for: nil) },
            set: { model.settings.dictationSpokenPunctuation = $0 }
        )
    }

    private var pasteDelayBinding: Binding<Double> {
        Binding(
            get: { Double(model.settings.dictationPasteDelayMs) },
            set: { model.settings.dictationPasteDelayMs = Int($0) }
        )
    }
}

struct DictationPermissionsSection: View {
    let permissions: DictationPermissions
    /// Reset and ask again for Accessibility, whose switch can be on for another build of Parola.
    var resetAccessibility: (() -> Void)?

    var body: some View {
        if !(permissions.accessibilityGranted && permissions.microphoneAuthorized) {
            section
        }
    }

    private var section: some View {
        SettingsSection("Permissions") {
            PermissionRow(
                title: String(localized: "Accessibility"),
                detail: String(localized: "Lets Parola type dictated text into other apps. The Near field indicator also needs it to find the field you're typing in."),
                granted: permissions.accessibilityGranted,
                axID: "Dictation.Button.GrantAccessibility",
                action: { permissions.openAccessibilitySettings() },
                actionLabel: String(localized: "Open System Settings…"),
                reset: resetAccessibility
            )
            PermissionRow(
                title: String(localized: "Microphone"),
                detail: String(localized: "Captures your voice while dictating."),
                granted: permissions.microphoneAuthorized,
                axID: "Dictation.Button.GrantMicrophone",
                action: {
                    if permissions.microphoneUndetermined {
                        permissions.requestMicrophone()
                    } else {
                        permissions.openMicrophoneSettings()
                    }
                },
                actionLabel: String(localized: "Allow…")
            )
        }
    }
}

private extension DictationMode {
    var title: LocalizedStringKey {
        switch self {
        case .pushToTalk: "Hold to talk"
        case .toggle: "Press to start and stop"
        case .hybrid: "Hold or press"
        }
    }

    var note: LocalizedStringKey {
        switch self {
        case .pushToTalk: "Hold it while you speak. The text goes in when you let go."
        case .toggle: "Press it to start, and again to insert the text."
        case .hybrid: "Hold it while you speak, or press it once to start and again to insert the text."
        }
    }
}
