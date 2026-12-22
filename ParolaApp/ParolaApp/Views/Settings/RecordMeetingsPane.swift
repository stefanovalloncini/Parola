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
            SettingsSection("Permissions") {
                if tapsWholeMac {
                    systemAudioRow(
                        String(localized: "Captures your Mac's audio, or one app's. Every system audio recording uses it."), needed: needed.systemAudio
                    )
                    screenRecordingRow(
                        String(localized: "Recording audio doesn't need it. Parola asks for it only if your Mac can't record through System Audio Recording."),
                        needed: needed.screenRecording
                    )
                } else {
                    screenRecordingRow(
                        String(localized: "Captures the system-wide audio mix. Every system audio recording uses it, except a call in a meeting app when “Record only the meeting app's audio” is on."),
                        needed: needed.screenRecording
                    )
                    systemAudioRow(
                        String(localized: "Captures a single app's audio. Used for a call in a meeting app when “Record only the meeting app's audio” is on."),
                        needed: needed.systemAudio
                    )
                }
            }
            SettingsSection("Calls") {
                SettingRow("Detect calls",
                           description: "Asks to record when a call starts in a meeting app like Zoom, Teams or Slack, or in a browser. Parola knows a call has started when an app keeps your microphone on and plays sound. Nothing leaves your Mac.") {
                    Toggle("", isOn: $detector.isEnabled).labelsHidden()
                        .axLeaf("RecordMeetings.Toggle.Enabled")
                }
                SettingRow("Start recording automatically when a call starts",
                           description: "Parola records without asking and tells you with a notification.") {
                    Toggle("", isOn: $settings.meetingAutoRecord).labelsHidden()
                        .disabled(!detector.isEnabled)
                        .axLeaf("RecordMeetings.Toggle.AutoRecord")
                }
                SettingRow("Stop automatically when a call ends",
                           description: "After a call ends, Parola waits 10 seconds and then finishes the recording, unless you keep it going. If the app still plays sound, Parola asks instead.") {
                    Toggle("", isOn: $settings.meetingAutoStop).labelsHidden()
                        .disabled(!detector.isEnabled)
                        .axLeaf("RecordMeetings.Toggle.AutoStop")
                }
            }
            SettingsSection("Calendar") {
                SettingRow("Name meetings after the calendar event",
                           description: "When a meeting recording starts, Parola names it after the event under way in your calendar. Only the events around that moment are read, and nothing leaves your Mac.") {
                    Toggle("", isOn: Binding(
                        get: { model.settings.meetingTitlesFromCalendar },
                        set: { model.calendarMeetings.setTitlesFromCalendar($0) }
                    ))
                    .labelsHidden()
                    .accessibilityLabel("Name meetings after the calendar event")
                    .axLeaf("RecordMeetings.Toggle.CalendarTitles")
                }
                SettingRow("Suggest speaker names from the calendar",
                           description: "When a meeting recording starts, Parola reads who is invited to the event under way and offers their names first when you name the speakers. The names are kept with the recording as suggestions, and nothing leaves your Mac.") {
                    Toggle("", isOn: Binding(
                        get: { model.settings.meetingSpeakersFromCalendar },
                        set: { model.calendarMeetings.setSpeakersFromCalendar($0) }
                    ))
                    .labelsHidden()
                    .accessibilityLabel("Suggest speaker names from the calendar")
                    .axLeaf("RecordMeetings.Toggle.CalendarSpeakers")
                }
                SettingRow("Show upcoming meetings from Calendar",
                           description: "The Library lists today's next three meetings that have a call link or guests, or tomorrow's first once today has none left. Each gets a Record button ten minutes before it starts, and Parola asks to record it when it starts. While this is on, Parola reads today's and tomorrow's events, and nothing leaves your Mac.") {
                    Toggle("", isOn: Binding(
                        get: { model.settings.upcomingMeetingsFromCalendar },
                        set: { model.calendarMeetings.setShowsUpcoming($0) }
                    ))
                    .labelsHidden()
                    .accessibilityLabel("Show upcoming meetings from Calendar")
                    .axLeaf("RecordMeetings.Toggle.UpcomingMeetings")
                }
                if let note = model.calendarMeetings.accessNote {
                    SettingsWarning(note)
                }
            }
            SettingsSection("Settings.Section.Recording") {
                SettingRow("Record only the meeting app's audio",
                           description: tapsWholeMac
                               ? "Leaves notification sounds and other apps out of the recording. Skip this if the meeting app plays sound through a separate background program, which the recording could miss. A call in a browser records that browser, or all of your Mac's audio if the browser hasn't played anything yet."
                               : "Leaves notification sounds and other apps out of the recording. Skip this if the meeting app plays sound through a separate background program, which the recording could miss. Calls in a browser always record all of your Mac's audio.") {
                    Toggle("", isOn: $settings.meetingCaptureAppOnly).labelsHidden()
                        .axLeaf("RecordMeetings.Toggle.AppOnly")
                }
                SettingRow("Record my microphone in meetings",
                           description: defaultInputIsBluetooth && model.preferredInputDeviceUID == nil
                               ? "Keeps your voice on a track of its own beside the system audio, so the transcript marks what you said as Me. Your Mac's default microphone is a Bluetooth one, and recording it can drop your headphones to phone quality for every app. If your call uses another microphone, choose it in Microphone settings."
                               : "Keeps your voice on a track of its own beside the system audio, so the transcript marks what you said as Me.") {
                    Toggle("", isOn: $settings.meetingRecordsMicrophone).labelsHidden()
                        .accessibilityLabel("Record my microphone in meetings")
                        .axLeaf("RecordMeetings.Toggle.Microphone")
                }
                SettingRow("Show a live transcript while recording",
                           description: "Shows what's said, and who said it, while a meeting or system audio records, in Parola's window and in a floating panel. When you stop, the full transcription runs and replaces it.") {
                    Toggle("", isOn: $settings.meetingLiveTranscript).labelsHidden()
                        .accessibilityLabel("Show a live transcript while recording")
                        .axLeaf("RecordMeetings.Toggle.LiveTranscript")
                }
                LiveTextModelRow(axID: "RecordMeetings.Picker.LiveModel")
            }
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
            ResetPaneButton(scope: .recordMeetings)
        }
        .onAppear {
            model.capturePermissions.refresh()
            model.calendarMeetings.noteLostAccess()
        }
        .task { defaultInputIsBluetooth = await AppModel.askCoreAudio { AudioDevices.defaultInputIsBluetooth() } }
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
