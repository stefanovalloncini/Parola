import AppKit
import ParolaCore
import SwiftUI

/// What Record's chevron offers, in order: the detected meeting, then the two captures with what each records, then captions and dictation.
@MainActor
enum RecordModesMenu {
    enum Mode: Equatable {
        case meeting(app: String)
        case microphone
        case systemAudio
        case liveCaptions
        case dictation
    }

    struct Row: Equatable {
        let mode: Mode
        let title: String
        let subtitle: String?
        let isEnabled: Bool
        let help: String?
    }

    /// `nil` is a divider. `input` is the microphone a take would use, shown under Microphone.
    static func rows(for model: AppModel, input: String?) -> [Row?] {
        let features = model.features
        var rows: [Row?] = []
        if features.isEnabled(.meetings), let app = RecordControl.detectedMeetingApp(for: model) {
            rows.append(Row(mode: .meeting(app: app), title: String(localized: "Record \(app) Meeting"), subtitle: nil, isEnabled: model.canStartTake(.systemAudio), help: nil))
        }
        if features.isEnabled(.micRecording) {
            rows.append(Row(mode: .microphone, title: String(localized: "Microphone"), subtitle: input, isEnabled: model.canStartTake(.microphone), help: nil))
        }
        if features.isEnabled(.meetings) {
            rows.append(Row(mode: .systemAudio, title: String(localized: "System Audio"), subtitle: String(localized: "All apps"), isEnabled: model.canStartTake(.systemAudio), help: nil))
        }
        if features.isEnabled(.liveCaptions) || features.isEnabled(.dictation), !rows.isEmpty {
            rows.append(nil)
        }
        if features.isEnabled(.liveCaptions) {
            let active = model.liveCaptions?.isActive == true
            let reason = model.liveCaptionsUnavailableReason
            rows.append(Row(
                mode: .liveCaptions,
                title: active ? String(localized: "Stop Live Captions") : String(localized: "Live Captions"),
                subtitle: nil,
                isEnabled: active || reason == nil,
                help: active ? nil : reason
            ))
        }
        if features.isEnabled(.dictation) {
            rows.append(Row(mode: .dictation, title: String(localized: "Dictation"), subtitle: nil, isEnabled: true, help: nil))
        }
        return rows
    }

    /// The name of the microphone a take would use now: the chosen one, else the system's.
    static func inputName(for model: AppModel) -> String? {
        let devices = model.inputDevicesLookup()
        if !model.inputDeviceUID.isEmpty, let chosen = devices.first(where: { $0.uid == model.inputDeviceUID }) { return chosen.name }
        return devices.first(where: \.isDefault)?.name
    }

    /// Built each time it opens, so its rows read the take, the detected call and the microphone as they stand.
    static func menu(for model: AppModel) -> NSMenu {
        NSHostingMenu(rootView: MenuContent(rows: rows(for: model, input: inputName(for: model)), model: model))
    }

    static func perform(_ mode: Mode, on model: AppModel) {
        switch mode {
        case .meeting(let app): model.startMeetingRecording(appName: app)
        case .microphone: model.startRecordingFromWindow(source: .microphone)
        case .systemAudio: model.startRecordingFromWindow(source: .systemAudio)
        case .liveCaptions: model.toggleLiveCaptions()
        case .dictation: model.startDictationFromIntent()
        }
    }

    /// The meeting app's own icon at menu size, when one of its known bundles is installed.
    static func meetingIcon(for app: String) -> NSImage? {
        guard let id = SourceAppIcon.installedBundleID(among: MeetingDetector.bundleIDs(forAppName: app)),
              let icon = SourceAppIcon.workspaceIcon(forBundleID: id) else { return nil }
        let cropped = SourceAppIcon.croppedToOpaqueBounds(icon)
        cropped.size = NSSize(width: 16, height: 16)
        cropped.isTemplate = false
        return cropped
    }

    private struct MenuContent: View {
        let rows: [Row?]
        let model: AppModel

        var body: some View {
            Group {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    if let row {
                        button(row)
                    } else {
                        Divider()
                    }
                }
            }
            .menuIcons()
        }

        private func button(_ row: Row) -> some View {
            Button {
                RecordModesMenu.perform(row.mode, on: model)
            } label: {
                label(row)
                if let subtitle = row.subtitle {
                    Text(verbatim: subtitle)
                }
            }
            .modifier(Shortcut(mode: row.mode))
            .disabled(!row.isEnabled)
            .help(row.help ?? "")
            .axLeaf(Self.leaf(row.mode))
        }

        @ViewBuilder
        private func label(_ row: Row) -> some View {
            switch row.mode {
            case .meeting(let app):
                if let icon = RecordModesMenu.meetingIcon(for: app) {
                    Label { Text(verbatim: row.title) } icon: { Image(nsImage: icon) }
                } else {
                    Label(row.title, systemImage: DS.categorySymbol(for: .meeting))
                }
            case .microphone: Label(row.title, systemImage: DS.Symbol.microphone)
            case .systemAudio: Label(row.title, systemImage: DS.Symbol.systemAudio)
            case .liveCaptions: Label(row.title, systemImage: "captions.bubble")
            case .dictation: Label(row.title, systemImage: DS.categorySymbol(for: .dictation))
            }
        }

        private static func leaf(_ mode: Mode) -> String {
            switch mode {
            case .meeting: "Toolbar.MenuItem.RecordMeeting"
            case .microphone: "Toolbar.MenuItem.RecordMicrophone"
            case .systemAudio: "Toolbar.MenuItem.RecordSystemAudio"
            case .liveCaptions: "Toolbar.MenuItem.LiveCaptions"
            case .dictation: "Toolbar.MenuItem.Dictation"
            }
        }

        private struct Shortcut: ViewModifier {
            let mode: Mode

            @ViewBuilder
            func body(content: Content) -> some View {
                switch mode {
                case .microphone: content.keyboardShortcut("n", modifiers: .command)
                case .systemAudio: content.keyboardShortcut("n", modifiers: [.command, .option])
                case .meeting, .liveCaptions, .dictation: content
                }
            }
        }
    }
}
