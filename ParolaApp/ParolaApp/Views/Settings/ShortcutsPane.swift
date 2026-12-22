import SwiftUI
import ParolaCore

struct ShortcutsPane: View {
    @Environment(AppModel.self) private var model

    private var shortcutNeedsAccessibility: Bool {
        let health = CarbonHotkeyRegistry.shared.health
        let dictation = health.refusal(keyCode: model.settings.dictationKeyCode, modifiers: model.settings.dictationModifierFlags)
            ?? health.refusal(keyCode: model.settings.dictationEditKeyCode, modifiers: model.settings.dictationEditModifierFlags)
        let system = SystemShortcut.allCases.contains { shortcut in
            let setting = shortcut.setting(in: model)
            return setting.enabled && health.refusal(keyCode: setting.keyCode, modifiers: setting.modifiers)?.needsAccessibility == true
        }
        return dictation?.needsAccessibility == true || system || model.dictationLoneKey != nil
    }

    private var accessibilityDetail: String {
        shortcutNeedsAccessibility
            ? String(localized: "Shortcuts.Accessibility.NeededForShortcut")
            : String(localized: "Lets Parola type dictated text into other apps. The shortcuts work without it.")
    }

    var body: some View {
        @Bindable var settings = model.settings
        return SettingsForm {
            ShortcutButtonsSection()
            SettingsSection("Anywhere on your Mac") {
                if model.features.isEnabled(.dictation) {
                    SettingRow("Dictation shortcut",
                               description: "Starts dictation from any app. The Dictation pane shows the same shortcut.") {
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
                               description: "Click, then press a mouse button other than the left and right ones. It starts dictation the way the shortcut does.") {
                        MouseButtonRecorder(
                            buttonNumber: $settings.dictationMouseButton,
                            onRecordingChanged: { model.dictationKeyRecordingChanged($0) }
                        )
                    }
                    EditByVoiceRow()
                    SettingRow("Cancel dictation key",
                               description: "Stops a dictation and drops what it heard, in any app. Escape until you record another key.") {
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
                }
                if model.features.isEnabled(.micRecording) {
                    SettingRow("Recording shortcut",
                               description: "Starts or stops a microphone recording from any app. Off by default.") {
                        SystemShortcutControl(shortcut: .recording, switchLeaf: "Shortcuts.Toggle.MicHotkeyEnabled")
                    }
                }
                if model.features.isEnabled(.liveCaptions) {
                    SettingRow("Live Captions shortcut",
                               description: "Starts or stops Live Captions from any app. Off by default.") {
                        SystemShortcutControl(shortcut: .liveCaptions, switchLeaf: "Shortcuts.Toggle.CaptionsHotkeyEnabled")
                    }
                }
                if model.features.isEnabled(.dictation) {
                    SettingRow("Scratchpad shortcut",
                               description: "Shows or hides the Scratchpad from any app. Off by default.") {
                        SystemShortcutControl(shortcut: .scratchpad, switchLeaf: "Shortcuts.Toggle.ScratchpadHotkeyEnabled")
                    }
                }
                if SystemShortcut.pauseRecording.isAvailable(in: model.features) {
                    SettingRow("Pause recording shortcut",
                               description: "Pauses or resumes the recording from any app while one runs. Off by default.") {
                        SystemShortcutControl(shortcut: .pauseRecording, switchLeaf: "Shortcuts.Toggle.PauseHotkeyEnabled")
                    }
                    SettingRow("Add marker shortcut",
                               description: "Adds a marker to the recording from any app while one runs. Off by default.") {
                        SystemShortcutControl(shortcut: .addMarker, switchLeaf: "Shortcuts.Toggle.MarkerHotkeyEnabled")
                    }
                    SettingRow("Mute microphone shortcut",
                               description: "Mutes or unmutes your microphone from any app while a recording runs. Off by default.") {
                        SystemShortcutControl(shortcut: .muteMicrophone, switchLeaf: "Shortcuts.Toggle.MuteHotkeyEnabled")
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
            ResetPaneButton(scope: .shortcuts)
        }
        .onAppear { model.dictationPermissions.refreshGlobeKey() }
    }
}

/// Shift with the dictation shortcut edits the selected text, unless the shortcut holds Shift already; a key of its own works either way.
private struct EditByVoiceRow: View {
    @Environment(AppModel.self) private var model

    /// Every other shortcut, the dictation key and the dictation key with Shift added, which edits already.
    private func others(editTitle: String) -> [StoredShortcut] {
        var others = model.storedShortcuts(besides: nil).filter { $0.name != editTitle }
        others.append(StoredShortcut(
            name: String(localized: "Dictation shortcut"), keyCode: model.settings.dictationKeyCode, modifiers: model.settings.dictationModifierFlags
        ))
        if let shifted = DictationEditTrigger.shiftedCombination(keyCode: model.settings.dictationKeyCode, modifiers: model.settings.dictationModifierFlags) {
            others.append(StoredShortcut(name: editTitle, keyCode: model.settings.dictationKeyCode, modifiers: shifted))
        }
        return others
    }

    var body: some View {
        @Bindable var settings = model.settings
        let editTitle = String(localized: "Edit by voice")
        let shiftEdits = DictationEditTrigger.shiftEdits(dictationModifiers: model.settings.dictationModifierFlags)
        SettingRow(
            "Edit by voice",
            descriptionVerbatim: shiftEdits
                ? String(localized: "Select text, then hold Shift with the dictation shortcut or mouse button and say what to change. With nothing selected, what you ask for is written at the cursor. You can also record a shortcut of its own.")
                : String(localized: "The dictation shortcut already uses Shift, so Shift can't start an edit. Record a shortcut for editing the selected text by voice.")
        ) {
            HStack(spacing: 6) {
                HotkeyRecorder(
                    keyCode: $settings.dictationEditKeyCode,
                    modifierRawValue: $settings.dictationEditKeyModifiers,
                    otherShortcuts: others(editTitle: editTitle),
                    onRecordingChanged: { model.dictationKeyRecordingChanged($0) }
                )
                if model.settings.dictationEditKeyCode != DictationEditTrigger.noKey {
                    Button {
                        model.settings.dictationEditKeyModifiers = 0
                        model.settings.dictationEditKeyCode = DictationEditTrigger.noKey
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Remove the edit shortcut")
                    .accessibilityLabel(Text("Remove the edit shortcut"))
                    .axLeaf("Shortcuts.Button.ClearEditKey")
                }
            }
        }
    }
}

/// The switch and the recorder of one system-wide shortcut; the recorder waits while the switch is off.
private struct SystemShortcutControl: View {
    let shortcut: SystemShortcut
    let switchLeaf: String
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        return HStack(spacing: 8) {
            Toggle("", isOn: $settings[dynamicMember: shortcut.enabledPath]).labelsHidden()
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

/// The Library page's and the sidebar's shortcut buttons: one list, and where it shows.
private struct ShortcutButtonsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.shortcuts
        SettingsSection("Shortcut buttons") {
            SettingRow("In the sidebar", description: "Tiles under the sidebar's list, on every page.") {
                Toggle("", isOn: Binding(get: { store.inSidebar }, set: { store.setInSidebar($0) }))
                    .labelsHidden()
                    .axLeaf("Shortcuts.Toggle.InSidebar")
            }
            SettingRow(
                "On the Library page",
                description: "A row of buttons under the Library title. Each one starts a recording or opens a tool."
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
