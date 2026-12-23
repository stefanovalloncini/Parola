import SwiftUI
import ParolaCore

struct ShortcutsPane: View {
    @Environment(AppModel.self) private var model

    private var shortcutNeedsAccessibility: Bool {
        let health = CarbonHotkeyRegistry.shared.health
        let dictation = health.refusal(keyCode: model.settings.dictationKeyCode, modifiers: model.settings.dictationModifierFlags)
            ?? health.refusal(keyCode: model.settings.dictationEditKeyCode, modifiers: model.settings.dictationEditModifierFlags)
            ?? health.refusal(keyCode: model.settings.dictationQuestionKeyCode, modifiers: model.settings.dictationQuestionModifierFlags)
            ?? health.refusal(keyCode: model.settings.dictationTranslateKeyCode, modifiers: model.settings.dictationTranslateModifierFlags)
        let system = SystemShortcut.allCases.contains { shortcut in
            let setting = shortcut.setting(in: model)
            return setting.enabled && health.refusal(keyCode: setting.keyCode, modifiers: setting.modifiers)?.needsAccessibility == true
        }
        return dictation?.needsAccessibility == true || system || model.dictationLoneKey != nil
    }

    private var hasRecordingShortcuts: Bool {
        model.features.isEnabled(.micRecording) || model.features.isEnabled(.liveCaptions)
            || SystemShortcut.pauseRecording.isAvailable(in: model.features)
    }

    private var accessibilityDetail: String {
        shortcutNeedsAccessibility
            ? String(localized: "Shortcuts.Accessibility.NeededForShortcut")
            : String(localized: "Lets Parola type dictated text into other apps. The shortcuts work without it.")
    }

    var body: some View {
        ScrollViewReader { proxy in
            form
                .onChange(of: model.shortcuts.asksForButtons, initial: true) { _, asks in
                    guard asks else { return }
                    model.shortcuts.asksForButtons = false
                    // The form has no rows to scroll to until its first layout.
                    Task { proxy.scrollTo(ShortcutButtonsSection.anchor, anchor: .top) }
                }
        }
        .onAppear { model.dictationPermissions.refreshGlobeKey() }
    }

    private var form: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            if model.features.isEnabled(.dictation) {
                SettingsSection("Dictation, in any app") {
                    SettingRow("Dictation shortcut",
                               description: "Starts dictation in the app you're using.") {
                        HotkeyRecorder(
                            keyCode: $settings.dictationKeyCode,
                            modifierRawValue: $settings.dictationKeyModifiers,
                            allowsLoneModifier: true,
                            otherShortcuts: model.storedShortcuts(besides: nil),
                            checksShiftedCombination: true,
                            onRecordingChanged: { model.dictationKeyRecordingChanged($0) }
                        )
                    }
                    GlobeKeyNote(axID: "Shortcuts.Button.OpenKeyboardSettings")
                    SettingRow("Dictation mouse button",
                               description: "Click, then press any mouse button but the left and right ones.") {
                        MouseButtonRecorder(
                            buttonNumber: $settings.dictationMouseButton,
                            onRecordingChanged: { model.dictationKeyRecordingChanged($0) }
                        )
                    }
                    EditByVoiceRow()
                    if model.features.isEnabled(.ai) { AskByVoiceRow() }
                    DictateAndTranslateRow()
                    SettingRow("Cancel dictation key",
                               description: "Stops a dictation and drops what it heard. It's Escape until you record another key.") {
                        HotkeyRecorder(
                            keyCode: $settings.dictationCancelKeyCode,
                            modifierRawValue: $settings.dictationCancelKeyModifiers,
                            acceptsAnyKey: true,
                            otherShortcuts: [StoredShortcut(
                                name: String(localized: "Dictation shortcut"),
                                keyCode: model.settings.dictationKeyCode, modifiers: model.settings.dictationModifierFlags
                            )],
                            onRecordingChanged: { model.dictationKeyRecordingChanged($0) }
                        )
                    }
                    SystemShortcutRow(
                        "Scratchpad shortcut", description: "Shows or hides the Scratchpad, a floating note to dictate into.",
                        shortcut: .scratchpad, switchLeaf: "Shortcuts.Toggle.ScratchpadHotkeyEnabled"
                    )
                }
            }
            if hasRecordingShortcuts {
                SettingsSection("Recording, in any app") {
                    if model.features.isEnabled(.micRecording) {
                        SystemShortcutRow(
                            "Recording shortcut", description: "Starts or stops a microphone recording.",
                            shortcut: .recording, switchLeaf: "Shortcuts.Toggle.MicHotkeyEnabled"
                        )
                    }
                    if model.features.isEnabled(.liveCaptions) {
                        SystemShortcutRow(
                            "Live Captions shortcut", description: "Starts or stops Live Captions.",
                            shortcut: .liveCaptions, switchLeaf: "Shortcuts.Toggle.CaptionsHotkeyEnabled"
                        )
                    }
                    if SystemShortcut.pauseRecording.isAvailable(in: model.features) {
                        SystemShortcutRow(
                            "Pause recording shortcut", description: "Pauses or resumes the current recording.",
                            shortcut: .pauseRecording, switchLeaf: "Shortcuts.Toggle.PauseHotkeyEnabled"
                        )
                        SystemShortcutRow(
                            "Add marker shortcut", description: "Marks this moment in the current recording.",
                            shortcut: .addMarker, switchLeaf: "Shortcuts.Toggle.MarkerHotkeyEnabled"
                        )
                        SystemShortcutRow(
                            "Mute microphone shortcut", description: "Mutes or unmutes your microphone in the current recording.",
                            shortcut: .muteMicrophone, switchLeaf: "Shortcuts.Toggle.MuteHotkeyEnabled"
                        )
                    }
                }
            }
            SettingsSection {
                PermissionRow(
                    title: String(localized: "Accessibility"),
                    detail: accessibilityDetail,
                    granted: model.dictationPermissions.accessibilityGranted,
                    axID: "Shortcuts.Button.GrantAccessibility",
                    action: { model.dictationPermissions.openAccessibilitySettings() },
                    actionLabel: String(localized: "Open System Settings…")
                )
            }
            SettingHelper(text: "Help ▸ Keyboard Shortcuts lists every menu shortcut, plus the ones above that are on.")
            ShortcutButtonsSection()
            ResetPaneButton(scope: .shortcuts)
        }
    }
}

/// Shift with the dictation shortcut edits the selected text, unless the shortcut holds Shift already; a key of its own works either way.
private struct EditByVoiceRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        let shiftEdits = DictationEditTrigger.shiftEdits(dictationModifiers: model.settings.dictationModifierFlags)
        SettingRow(
            "Edit by voice",
            descriptionVerbatim: shiftEdits
                ? String(localized: "Select text, hold Shift with the dictation shortcut and say what to change. With nothing selected, Parola writes what you ask for.")
                : String(localized: "Your dictation shortcut already uses Shift. Record another one here to change selected text by voice.")
        ) {
            OwnKeyRecorder(
                name: String(localized: "Edit by voice"), keyCode: $settings.dictationEditKeyCode, modifiers: $settings.dictationEditKeyModifiers,
                removeTitle: "Remove the edit shortcut", removeLeaf: "Shortcuts.Button.ClearEditKey"
            )
        }
    }
}

private struct AskByVoiceRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        SettingRow(
            "Ask by voice",
            description: "Ask about the selected text or, with nothing selected, about your library. The answer shows on screen."
        ) {
            OwnKeyRecorder(
                name: String(localized: "Ask by voice"), keyCode: $settings.dictationQuestionKeyCode, modifiers: $settings.dictationQuestionKeyModifiers,
                removeTitle: "Remove the ask shortcut", removeLeaf: "Shortcuts.Button.ClearQuestionKey"
            )
        }
    }
}

private struct DictateAndTranslateRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        let translation = model.dictationController.translation
        VStack(alignment: .leading, spacing: DS.Spacing.snug) {
            SettingRow(
                "Dictate and translate",
                description: "Your words go in translated into this language. History keeps both texts."
            ) {
                HStack(spacing: DS.Spacing.small) {
                    Picker("Translate into", selection: $settings.dictationTranslateTarget) {
                        ForEach(targets, id: \.code) { target in
                            Text(verbatim: target.name).tag(target.code)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .axLeaf("Shortcuts.Picker.TranslateTarget")
                    OwnKeyRecorder(
                        name: String(localized: "Dictate and translate"), keyCode: $settings.dictationTranslateKeyCode,
                        modifiers: $settings.dictationTranslateKeyModifiers,
                        removeTitle: "Remove the translate shortcut", removeLeaf: "Shortcuts.Button.ClearTranslateKey"
                    )
                }
            }
            if let pair = translation.missing, model.settings.dictationTranslateKeyCode != DictationEditTrigger.noKey {
                languages(missing: pair, translation)
            }
        }
        .task { _ = await model.translationCoordinator.supportedTargets() }
        .task(id: [model.settings.selectedLanguage, model.settings.dictationTranslateTarget]) {
            await translation.check(from: model.dictationBaseLanguage(), into: model.settings.dictationTranslateTarget)
        }
    }

    private func languages(missing pair: DictationTranslationController.Pair, _ translation: DictationTranslationController) -> some View {
        let name = AppModel.pairName(pair)
        return HStack(spacing: DS.Spacing.small) {
            Text(verbatim: translation.isDownloading ? String(localized: "Downloading \(name)…")
                : translation.downloadFailed ? String(localized: "Couldn't download \(name).")
                : String(localized: "\(name) isn't on this Mac yet."))
                .foregroundStyle(DS.Color.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Button("Download") { translation.download() }
                .buttonStyle(.link)
                .disabled(translation.isDownloading)
                .axLeaf("Shortcuts.Button.DownloadTranslation")
        }
        .font(DS.Font.secondary)
    }

    /// The languages a transcript can be translated into, with the saved one while the list still loads.
    private var targets: [(code: String, name: String)] {
        let codes = model.translationCoordinator.knownTargets ?? SupportedLanguages.codes
        let saved = model.settings.dictationTranslateTarget
        return TranslationTargets.named(from: codes.contains(saved) ? codes : codes + [saved], excluding: nil)
    }
}

/// The recorder of a dictation shortcut that has none at first, with the button that takes it away again.
private struct OwnKeyRecorder: View {
    /// What the shortcut is called in the list of taken ones.
    let name: String
    @Binding var keyCode: Int
    @Binding var modifiers: Int
    let removeTitle: LocalizedStringKey
    let removeLeaf: String
    @Environment(AppModel.self) private var model

    /// Every other shortcut, the dictation key and the dictation key with Shift added, which edits already.
    private var others: [StoredShortcut] {
        var others = model.storedShortcuts(besides: nil).filter { $0.name != name }
        others.append(StoredShortcut(
            name: String(localized: "Dictation shortcut"), keyCode: model.settings.dictationKeyCode, modifiers: model.settings.dictationModifierFlags
        ))
        if let shifted = DictationEditTrigger.shiftedCombination(keyCode: model.settings.dictationKeyCode, modifiers: model.settings.dictationModifierFlags) {
            others.append(StoredShortcut(
                name: String(localized: "Edit by voice"), keyCode: model.settings.dictationKeyCode, modifiers: shifted
            ))
        }
        return others
    }

    var body: some View {
        HStack(spacing: 6) {
            HotkeyRecorder(
                keyCode: $keyCode,
                modifierRawValue: $modifiers,
                otherShortcuts: others,
                onRecordingChanged: { model.dictationKeyRecordingChanged($0) }
            )
            if keyCode != DictationEditTrigger.noKey {
                Button {
                    modifiers = 0
                    keyCode = DictationEditTrigger.noKey
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(removeTitle)
                .accessibilityLabel(Text(removeTitle))
                .axLeaf(removeLeaf)
            }
        }
    }
}

/// The switch and the recorder of one system-wide shortcut; the recorder waits while the switch is off.
private struct SystemShortcutRow: View {
    let title: LocalizedStringKey
    let description: LocalizedStringKey
    let shortcut: SystemShortcut
    let switchLeaf: String
    @Environment(AppModel.self) private var model

    init(_ title: LocalizedStringKey, description: LocalizedStringKey, shortcut: SystemShortcut, switchLeaf: String) {
        self.title = title
        self.description = description
        self.shortcut = shortcut
        self.switchLeaf = switchLeaf
    }

    var body: some View {
        @Bindable var settings = model.settings
        return SettingRow(title, description: description) {
            HStack(spacing: 8) {
                SettingSwitch(title, isOn: $settings[dynamicMember: shortcut.enabledPath])
                    .axLeaf(switchLeaf)
                HotkeyRecorder(
                    keyCode: $settings[dynamicMember: shortcut.keyCodePath],
                    modifierRawValue: $settings[dynamicMember: shortcut.modifiersPath],
                    otherShortcuts: model.storedShortcuts(besides: shortcut)
                )
                .disabled(!settings[keyPath: shortcut.enabledPath])
            }
        }
    }
}

/// The Library page's and the sidebar's shortcut buttons: one list, and where it shows.
private struct ShortcutButtonsSection: View {
    static let anchor = "Shortcuts.Buttons"

    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.shortcuts
        SettingsSection("Buttons in Parola's window") {
            SettingToggle(
                "In the sidebar", description: "Under the list, on every page.",
                isOn: Binding(get: { store.inSidebar }, set: { store.setInSidebar($0) })
            )
            .axLeaf("Shortcuts.Toggle.InSidebar")
            .id(Self.anchor)
            SettingRow(
                "On the Library page",
                description: "In a row under the title."
            ) {
                Picker("", selection: Binding(get: { store.libraryPage }, set: { store.setLibraryPage($0) })) {
                    ForEach(LibraryPageShortcuts.allCases) { placement in
                        Text(verbatim: placement.title).tag(placement)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .axLeaf("Shortcuts.Picker.LibraryPage")
            }
            ForEach(store.items) { shortcut in
                ShortcutListRow(shortcut: shortcut)
            }
            .onMove { store.move(fromOffsets: $0, toOffset: $1) }
            HStack {
                ShortcutAddMenu(label: { Label("Add Shortcut", systemImage: "plus") }, axID: "Shortcuts.Add", reach: CGSize(width: 5, height: 3))
                    .buttonStyle(.bordered)
                Spacer()
            }
        }
        .task { await store.refreshMeetingApps() }
        SettingHelper(text: "Drag to change the order. Right-click a shortcut button to move or remove it.")
    }
}

private struct ShortcutListRow: View {
    let shortcut: LibraryShortcut
    @Environment(AppModel.self) private var model

    var body: some View {
        let title = shortcut.title(appName: shortcut.displayName(in: model))
        HStack(spacing: DS.Spacing.regular) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(DS.Color.secondaryText)
                .accessibilityHidden(true)
            ShortcutGlyph(shortcut: shortcut, side: 18)
            Text(verbatim: title)
            Spacer()
            Button {
                model.shortcuts.remove(shortcut)
            } label: {
                Image(systemName: "minus.circle")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(DS.Color.secondaryText)
            .help("Remove")
            .accessibilityLabel(Text("Remove \(title)"))
            .axLeaf("Shortcuts.Button.Remove.\(shortcut.id)")
        }
        .axLeaf("Shortcuts.Row.\(shortcut.id)")
    }
}
