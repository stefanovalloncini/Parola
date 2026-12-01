import Foundation
import ParolaCore

extension AppModel {

    /// Turning the switch on asks for Calendar access; a refusal turns it back off and says where to allow it.
    func setMeetingTitlesFromCalendar(_ on: Bool) {
        calendarAccessNote = nil
        meetingTitlesFromCalendar = on
        guard on else { return }
        let calendar = meetingCalendar
        Task { [weak self] in
            var granted = calendar.access() == .granted
            if calendar.access() == .notDetermined { granted = await calendar.requestAccess() }
            guard !granted, let self, self.meetingTitlesFromCalendar else { return }
            ParolaLog.notice(.appPermissions, "calendar access for meeting titles was refused")
            self.meetingTitlesFromCalendar = false
            self.calendarAccessNote = Self.calendarAccessOffMessage()
        }
    }

    /// A switch left on after access was taken back says so in the pane; it never asks from here.
    func noteLostCalendarAccess() {
        guard meetingTitlesFromCalendar else { return }
        calendarAccessNote = meetingCalendar.access() == .refused ? Self.calendarAccessOffMessage() : nil
    }

    /// One lookup as a meeting take starts; a title the user typed, before or after, wins.
    func nameMeetingFromCalendar(_ take: TakeContext, startedAt start: Date) {
        guard meetingTitlesFromCalendar, take.startedAsMeeting else { return }
        let calendar = meetingCalendar
        guard calendar.access() == .granted else { return }
        Task { [weak self] in
            let events = await calendar.events(around: start)
            guard let title = MeetingCalendarTitle.title(for: events, at: start), let self,
                  self.controlledTake?.id == take.id, self.recording?.titleSource == nil else { return }
            ParolaLog.notice(.audioRecording, "a meeting took its title from a calendar event")
            self.renameTake(title)
        }
    }

    nonisolated static func calendarAccessOffMessage(bundle: Bundle = .main) -> String {
        String(localized: "Parola can't read your calendar. Allow it in System Settings → Privacy & Security → Calendars.", bundle: bundle)
    }
}
