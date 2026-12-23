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
        SettingsSection("Preview") {
            DictationHUDPreview(
                style: model.settings.dictationIndicatorStyle,
                modeName: currentModeName
            )
        }
        SettingsSection("Dictation") {
            SettingRow("Mode",
                       descriptionVerbatim: model.settings.dictationMode.description) {
                Picker("", selection: $userSettings.dictationModeRaw) {
                    ForEach(DictationMode.allCases, id: \.rawValue) { mode in
                        Text(mode.displayName).tag(mode.rawValue)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 200, alignment: .trailing)
                .axLeaf("Dictation.Picker.Mode")
            }
            DictationModelRow()
            SettingRow("Use the keyboard's language",
                       description: "Dictation uses the language of the keyboard layout you're typing with. A language set for the app or website still wins.") {
                Toggle("", isOn: $userSettings.dictationMatchesKeyboardLanguage).labelsHidden()
                    .axLeaf("Dictation.Toggle.MatchKeyboardLanguage")
            }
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
            GlobeKeyNote(axID: "Dictation.Button.OpenKeyboardSettings")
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
            SettingRow("Play sounds",
                       description: "Plays a sound when dictation starts and when it inserts the text. A different one plays if something goes wrong.") {
                Toggle("", isOn: $userSettings.dictationSounds).labelsHidden()
                    .axLeaf("Dictation.Toggle.Sounds")
            }
            SettingRow("HUD opacity",
                       description: "Fades the HUD's background. The words and the level bars stay solid.") {
                HStack(spacing: 8) {
                    Slider(value: $userSettings.dictationHudOpacity, in: 0.4...1.0)
                        .frame(width: 160)
                        .axLeaf("Dictation.Slider.HudOpacity")
                    Text(AppFormat.percent(model.settings.dictationHudOpacity))
                        .font(DS.Font.secondaryDigits)
                        .foregroundStyle(DS.Color.secondaryText)
                        .frame(width: 40, alignment: .trailing)
                }
            }
            SettingRow("Cleanup style",
                       description: "Voice inserts the transcript as spoken; the other styles rewrite it with the on-device model.") {
                DictationModeRow(selectedID: $userSettings.dictationCleanupPromptID)
            }
            if fitsApp { FittedAppsRow() }
            SettingRow("Strip self-corrections",
                       description: "Drops “scratch that”, “wait, no”, and collapses “, I mean,” hedges.") {
                Toggle("", isOn: $userSettings.dictationStripSelfCorrections).labelsHidden()
                    .axLeaf("Dictation.Toggle.StripSelfCorrections")
            }
            SettingRow("Spoken punctuation",
                       descriptionVerbatim: spokenPunctuationDescription) {
                Toggle("", isOn: spokenPunctuationBinding).labelsHidden()
                    .disabled(!VoiceCommands.supports(language: model.settings.selectedLanguage))
                    .axLeaf("Dictation.Toggle.SpokenPunctuation")
            }
            SettingRow("Paste delay",
                       description: "Wait this long after dictation ends before pasting. Useful when the target app needs a beat to refocus.") {
                HStack(spacing: 6) {
                    Slider(value: pasteDelayBinding, in: 0...1000, step: 50)
                        .frame(width: 160)
                        .axLeaf("Dictation.Slider.PasteDelay")
                    Text("\(model.settings.dictationPasteDelayMs) ms")
                        .font(DS.Font.secondaryDigits)
                        .foregroundStyle(DS.Color.secondaryText)
                        .frame(width: 56, alignment: .trailing)
                }
            }
            SettingRow("Press Return after inserting",
                       description: "Presses Return once the text is in, to send a message or run a command.") {
                Toggle("", isOn: $userSettings.dictationPressesReturn).labelsHidden()
                    .axLeaf("Dictation.Toggle.PressesReturn")
            }
            SettingRow("End word sends",
                       description: "End a dictation with “send” to press Return after the text. The word is left out. It also works with “invia”, “enviar”, “envoyer” and “senden”.") {
                Toggle("", isOn: $userSettings.dictationEndWordSends).labelsHidden()
                    .axLeaf("Dictation.Toggle.EndWordSends")
            }
        }
        SettingsSection("Context (optional)") {
            SettingRow("Include selected text",
                       description: "Sends the highlighted text in the frontmost app to the cleanup model so proper nouns spell right. Requires Accessibility permission.") {
                Toggle("", isOn: $userSettings.dictationContextSelection).labelsHidden()
                    .axLeaf("Dictation.Toggle.ContextSelection")
            }
            SettingRow("Include clipboard",
                       description: "Adds the current clipboard string. Disable when the clipboard might hold sensitive data.") {
                Toggle("", isOn: $userSettings.dictationContextClipboard).labelsHidden()
                    .axLeaf("Dictation.Toggle.ContextClipboard")
            }
            SettingRow("Include screen content (OCR)",
                       description: "Reads on-screen text in the frontmost window via OCR. Slower, requires Screen Recording permission, and the window content is sent to the cleanup model.") {
                Toggle("", isOn: $userSettings.dictationContextScreen).labelsHidden()
                    .axLeaf("Dictation.Toggle.ContextScreen")
            }
            SettingRow("Use text around the cursor",
                       descriptionVerbatim: fieldContextDescription) {
                Toggle("", isOn: $userSettings.dictationContextField).labelsHidden()
                    .axLeaf("Dictation.Toggle.ContextField")
            }
            if model.settings.dictationContextField, model.resolvedLanguageModelChoice(for: .dictationCleanup).isRemote {
                SettingRow("Also send to online services",
                           description: "Your cleanup runs on an online service. Turn this on to send it the text around the cursor too; off, only the speech model on this Mac uses it.") {
                    Toggle("", isOn: $userSettings.dictationContextFieldOnline).labelsHidden()
                        .axLeaf("Dictation.Toggle.ContextFieldOnline")
                }
            }
        }
        SettingHelper(text: "Context reaches the cleanup model only when a style other than Voice runs, to help spell proper nouns and technical terms. Text around the cursor is on by default; the others are off.")

        SettingsSection("Per-app workflows") {
            let seeds = AppModel.dictationOverrideApps
            ForEach(Array(seeds.enumerated()), id: \.element.bundleID) { idx, app in
                WorkflowRow(app: app, isRemovable: false)
            }
            ForEach(Array(customApps.enumerated()), id: \.element.bundleID) { _, app in
                WorkflowRow(app: app, isRemovable: true)
            }
        }
        HStack {
            Button {
                model.presentAddDictationAppPanel()
                customApps = model.customDictationOverrideApps()
            } label: {
                Label("Add App…", systemImage: "plus.circle")
            }
            .axLeaf("Dictation.Button.AddApp")
            Spacer()
        }
        SettingHelper(text: "When the frontmost app matches, dictation uses these overrides. Prompt cleans up the text after transcription; language hints the engine before it. In supported browsers, a URL rule wins over the app's row, and each field left at “Same as app” follows the app's row.")
    }

    private var enableDescription: String {
        String(localized: "Turns on the dictation shortcut so you can dictate into any app. A mic icon in the menu bar also starts and stops it.")
    }

    private var isBareFunctionKey: Bool {
        guard model.settings.dictationModifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty else { return false }
        let name = HotkeyDisplay.keyName(forKeyCode: model.settings.dictationKeyCode)
        return name.count >= 2 && name.first == "F" && name.dropFirst().allSatisfy(\.isNumber)
    }

    private var activationDescription: String {
        var text = String(localized: "Click to record a key combination, or one key on its own: Fn, right ⌘ or right ⌥.")
        if model.dictationLoneKey != nil {
            text += " " + String(localized: "Pressed with another key, as in a shortcut, it doesn't start dictation.")
        } else if isBareFunctionKey {
            text += " " + String(localized: "Bare F-keys need Fn unless “standard function keys” is on in Keyboard settings.")
        }
        return text
    }

    private var fieldContextDescription: String {
        var text = String(localized: "Reads the text before and after the cursor in the field you dictate into, so the dictation continues the sentence and names come out spelled as they are there. Password fields are never read, and the text is not kept.")
        if !model.dictationPermissions.accessibilityGranted {
            text += " " + String(localized: "Needs Accessibility permission.")
        }
        return text
    }

    private var spokenPunctuationDescription: String {
        var text = String(localized: "Turns “new line”, “comma” or “question mark” into the punctuation mark, in English, Italian, Spanish, French and German. Until you change it, it's on for the styles that clean up and off for Voice; Reset brings that back.")
        if !VoiceCommands.supports(language: model.settings.selectedLanguage) {
            text += " " + String(localized: "Set the dictation language to one of these to use it: with automatic detection the words stay as spoken.")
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
