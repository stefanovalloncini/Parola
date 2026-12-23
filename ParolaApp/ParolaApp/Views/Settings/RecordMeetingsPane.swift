import SwiftUI
import ParolaCore

struct RecordMeetingsPane: View {
    @Environment(AppModel.self) private var model
    @State private var defaultInputIsBluetooth = false
    private var tapsWholeMac: Bool { WholeMacTap.isEnabled(in: DefaultsStore.current) }

    /// A build that records only meetings has no Microphone pane, so the take's switches come here.
    nonisolated static func showsRecordingControls(features: FeatureSet) -> Bool {
        !SettingsRoute.microphone.isVisible(features: features)
    }

    struct NeededPermissions: Equatable {
        var screenRecording: Bool
        var systemAudio: Bool
    }

    /// Only a call in a meeting app with app-only capture taps one app; every other system audio take records the whole mix, which `WholeMacTap` taps too, leaving Screen Recording for a tap that can't be built.
    nonisolated static func neededPermissions(appOnly: Bool, wholeMacTap: Bool = false) -> NeededPermissions {
        wholeMacTap
            ? NeededPermissions(screenRecording: false, systemAudio: true)
            : NeededPermissions(screenRecording: true, systemAudio: appOnly)
    }

    var body: some View {
        @Bindable var settings = model.settings
        @Bindable var detector = model.meetingDetector
        let needed = Self.neededPermissions(appOnly: model.settings.meetingCaptureAppOnly, wholeMacTap: tapsWholeMac)
        return SettingsForm {
            if lacksPermission(needed) { permissions(needed) }
            SettingsSection("Calls") {
                SettingRowGroup {
                    SettingRow("Detect calls",
                               description: "When a call starts in Zoom, Teams, Slack or a browser, Parola asks whether to record it.") {
                        Toggle("", isOn: $detector.isEnabled).labelsHidden()
                            .axLeaf("RecordMeetings.Toggle.Enabled")
                    }
                    .help("Parola knows a call has started when an app keeps your microphone on and plays sound. Nothing leaves your Mac.")
                } children: {
                    SettingRow("Record without asking", description: "Parola tells you with a notification.") {
                        Toggle("", isOn: $settings.meetingAutoRecord).labelsHidden()
                            .disabled(!detector.isEnabled)
                            .axLeaf("RecordMeetings.Toggle.AutoRecord")
                    }
                    SettingRow("Stop when the call ends", description: "10 seconds later, unless you keep the recording going.") {
                        Toggle("", isOn: $settings.meetingAutoStop).labelsHidden()
                            .disabled(!detector.isEnabled)
                            .axLeaf("RecordMeetings.Toggle.AutoStop")
                    }
                    .help("If the app still plays sound, Parola asks instead.")
                }
            }
            SettingsSection("Settings.Section.Recording") {
                SettingRow("Record only the meeting app's audio",
                           description: tapsWholeMac
                               ? "Leaves out notifications and other apps. Turn it off if the recording misses the other people."
                               : "Leaves out notifications and other apps. Turn it off if the recording misses the other people. Calls in a browser always record all of your Mac's audio.") {
                    Toggle("", isOn: $settings.meetingCaptureAppOnly).labelsHidden()
                        .axLeaf("RecordMeetings.Toggle.AppOnly")
                }
                .help(tapsWholeMac
                    ? "Some meeting apps play sound through a separate background program, which the recording could miss. A call in a browser records that browser, or all of your Mac's audio if the browser hasn't played anything yet."
                    : "Some meeting apps play sound through a separate background program, which the recording could miss.")
                SettingRow("Record my microphone in meetings",
                           description: defaultInputIsBluetooth && model.preferredInputDeviceUID == nil
                               ? "Marks what you say as Me. Your Bluetooth microphone can make your headphones sound like a phone call while it records; you can choose another one in Microphone settings."
                               : "Your voice gets a track of its own, and the transcript marks what you say as Me.") {
                    Toggle("", isOn: $settings.meetingRecordsMicrophone).labelsHidden()
                        .accessibilityLabel("Record my microphone in meetings")
                        .axLeaf("RecordMeetings.Toggle.Microphone")
                }
                SettingRow("Show a live transcript while recording",
                           description: "What is said, and by whom, as it happens. The full transcript replaces it when you stop.") {
                    Toggle("", isOn: $settings.meetingLiveTranscript).labelsHidden()
                        .accessibilityLabel("Show a live transcript while recording")
                        .axLeaf("RecordMeetings.Toggle.LiveTranscript")
                }
                LiveTextModelRow(axID: "RecordMeetings.Picker.LiveModel")
            }
            SettingsSection("Calendar") {
                SettingRow("Name meetings after the calendar event",
                           description: "The event under way when the recording starts.") {
                    Toggle("", isOn: Binding(
                        get: { model.settings.meetingTitlesFromCalendar },
                        set: { model.calendarMeetings.setTitlesFromCalendar($0) }
                    ))
                    .labelsHidden()
                    .accessibilityLabel("Name meetings after the calendar event")
                    .axLeaf("RecordMeetings.Toggle.CalendarTitles")
                }
                SettingRow("Suggest speaker names from the calendar",
                           description: "Offers the names of the people invited when you name the speakers.") {
                    Toggle("", isOn: Binding(
                        get: { model.settings.meetingSpeakersFromCalendar },
                        set: { model.calendarMeetings.setSpeakersFromCalendar($0) }
                    ))
                    .labelsHidden()
                    .accessibilityLabel("Suggest speaker names from the calendar")
                    .axLeaf("RecordMeetings.Toggle.CalendarSpeakers")
                }
                .help("The names are kept with the recording as suggestions.")
                SettingRow("Show upcoming meetings from Calendar",
                           description: "The Library lists today's next three, and Parola asks to record each one when it starts.") {
                    Toggle("", isOn: Binding(
                        get: { model.settings.upcomingMeetingsFromCalendar },
                        set: { model.calendarMeetings.setShowsUpcoming($0) }
                    ))
                    .labelsHidden()
                    .accessibilityLabel("Show upcoming meetings from Calendar")
                    .axLeaf("RecordMeetings.Toggle.UpcomingMeetings")
                }
                .help("Lists meetings with a call link or guests, or tomorrow's first once today has none left. Each gets a Record button ten minutes before it starts.")
                if let note = model.calendarMeetings.accessNote {
                    SettingsWarning(note)
                }
            }
            SettingHelper(text: "Parola reads only the events around a recording, or today's and tomorrow's for the list. Nothing leaves your Mac.")
            if detector.isEnabled {
                SettingsSection("Using the microphone now") {
                    if detector.micUsers.isEmpty {
                        Text("No app is using the microphone.")
                            .foregroundStyle(DS.Color.secondaryText)
                    } else {
                        ForEach(detector.micUsers) { user in
                            MicUserRow(user: user)
                        }
                    }
                }
                .axBranch("RecordMeetings.MicUsers")
                SettingHelper(text: "If you join a call with your microphone off, Parola can't tell. Start the recording yourself.")
            }
            if Self.showsRecordingControls(features: model.features) {
                RecordingControlsSection(pane: "RecordMeetings")
            }
            if !lacksPermission(needed) { permissions(needed) }
            ResetPaneButton(scope: .recordMeetings)
        }
        .onAppear {
            model.capturePermissions.refresh()
            model.calendarMeetings.noteLostAccess()
        }
        .task { defaultInputIsBluetooth = await AppModel.askCoreAudio { AudioDevices.defaultInputIsBluetooth() } }
    }

    private func lacksPermission(_ needed: NeededPermissions) -> Bool {
        needed.screenRecording && !model.capturePermissions.screenRecordingGranted
            || needed.systemAudio && !model.capturePermissions.systemAudioGranted
    }

    /// At the top while one is missing, at the foot once all are granted.
    private func permissions(_ needed: NeededPermissions) -> some View {
        SettingsSection("Permissions") {
            if tapsWholeMac {
                systemAudioRow(
                    String(localized: "Needed to record what your Mac plays, such as the other people in a call."), needed: needed.systemAudio
                )
                screenRecordingRow(
                    String(localized: "Only used if your Mac can't record through the permission above."), needed: needed.screenRecording
                )
            } else {
                screenRecordingRow(
                    String(localized: "Needed to record what your Mac plays, such as the other people in a call."), needed: needed.screenRecording
                )
                systemAudioRow(
                    String(localized: "Needed when “Record only the meeting app's audio” is on."), needed: needed.systemAudio
                )
            }
        }
    }

    private func screenRecordingRow(_ detail: String, needed: Bool) -> some View {
        PermissionRow(
            title: String(localized: "Screen & System Audio Recording"),
            detail: detail,
            granted: model.capturePermissions.screenRecordingGranted,
            axID: "RecordMeetings.Button.GrantScreenRecording",
            action: { model.capturePermissions.requestScreenRecording() },
            actionLabel: String(localized: "Allow…"),
            needed: needed,
            reset: { Task { await model.resetAndAskAgain(.screenCapture) } }
        )
    }

    private func systemAudioRow(_ detail: String, needed: Bool) -> some View {
        PermissionRow(
            title: String(localized: "System Audio Recording Only"),
            detail: detail,
            granted: model.capturePermissions.systemAudioGranted,
            axID: "RecordMeetings.Button.GrantSystemAudio",
            action: { model.capturePermissions.requestSystemAudio() },
            actionLabel: String(localized: "Allow…"),
            needed: needed,
            reset: { Task { await model.resetAndAskAgain(.audioCapture) } }
        )
    }
}

/// One app that keeps the microphone on: its icon and name, and whether it is in a call or no meeting app.
private struct MicUserRow: View {
    let user: MeetingDetector.MicUser

    var body: some View {
        LabeledContent {
            if let status {
                Text(status)
                    .foregroundStyle(DS.Color.secondaryText)
            }
        } label: {
            Label {
                Text(verbatim: user.name)
            } icon: {
                icon
            }
        }
        .accessibilityElement(children: .combine)
        .axLeaf("RecordMeetings.MicUser.\(user.bundleID)")
    }

    private var status: LocalizedStringKey? {
        if user.inCall { return "In a call" }
        return user.watched ? nil : "Not a meeting app"
    }

    @ViewBuilder
    private var icon: some View {
        if let image = SourceAppIconCache.shared.icon(for: user.bundleID) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: 20, height: 20)
        } else {
            Image(systemName: "app.dashed")
                .foregroundStyle(DS.Color.secondaryText)
                .frame(width: 20, height: 20)
        }
    }
}
