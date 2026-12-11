import Foundation
import ParolaCore

extension AppModel {

    /// Turning the switch on asks for Calendar access; a refusal turns it back off and says where to allow it.
    func setMeetingTitlesFromCalendar(_ on: Bool) {
        setCalendarSwitch(\.meetingTitlesFromCalendar, on)
    }

    /// The guest list needs the same Calendar access as the title, asked for the same way.
    func setMeetingSpeakersFromCalendar(_ on: Bool) {
        setCalendarSwitch(\.meetingSpeakersFromCalendar, on)
    }

    private func setCalendarSwitch(_ toggle: ReferenceWritableKeyPath<UserSettings, Bool>, _ on: Bool) {
        calendarAccessNote = nil
        settings[keyPath: toggle] = on
        guard on else { return }
        let calendar = meetingCalendar
        Task { [weak self] in
            var granted = calendar.access() == .granted
            if calendar.access() == .notDetermined { granted = await calendar.requestAccess() }
            guard !granted, let self, settings[keyPath: toggle] else { return }
            ParolaLog.notice(.appPermissions, "calendar access for meetings was refused")
            settings[keyPath: toggle] = false
            self.calendarAccessNote = Self.calendarAccessOffMessage()
        }
    }

    /// A switch left on after access was taken back says so in the pane; it never asks from here.
    func noteLostCalendarAccess() {
        guard settings.meetingTitlesFromCalendar || settings.meetingSpeakersFromCalendar else { return }
        calendarAccessNote = meetingCalendar.access() == .refused ? Self.calendarAccessOffMessage() : nil
    }

    /// One lookup as a meeting take starts: the event's title unless the user typed one, before or after, and its guests when asked for.
    func nameMeetingFromCalendar(_ take: TakeContext, startedAt start: Date) {
        let wantsTitle = settings.meetingTitlesFromCalendar
        let wantsGuests = settings.meetingSpeakersFromCalendar
        guard wantsTitle || wantsGuests, take.startedAsMeeting else { return }
        let calendar = meetingCalendar
        guard calendar.access() == .granted else { return }
        Task { [weak self] in
            let events = await calendar.events(around: start, withAttendees: wantsGuests)
            guard let event = MeetingCalendarTitle.event(for: events, at: start), let self, self.controlledTake?.id == take.id else { return }
            if wantsGuests {
                let guests = MeetingCalendarGuests.candidates(of: event)
                if !guests.isEmpty {
                    ParolaLog.notice(.audioRecording, "a meeting kept its calendar guests as speaker names", [.count: .int(guests.count)])
                    self.updateSession(of: take.id) { $0.speakerCandidates = guests }
                }
            }
            if wantsTitle, self.recording?.titleSource == nil, let title = MeetingCalendarTitle.title(for: [event], at: start) {
                ParolaLog.notice(.audioRecording, "a meeting took its title from a calendar event")
                self.renameTake(title)
            }
        }
    }

    nonisolated static func calendarAccessOffMessage(bundle: Bundle = .main) -> String {
        String(localized: "Parola can't read your calendar. Allow it in System Settings → Privacy & Security → Calendars.", bundle: bundle)
    }
}
