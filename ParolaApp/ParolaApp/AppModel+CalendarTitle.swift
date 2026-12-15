import Foundation
import ParolaCore

extension AppModel {

    /// One lookup as a meeting take starts: the event's title unless the user typed one, before or after, and its guests when asked for, unless the take came from an event and has its own.
    func nameMeetingFromCalendar(_ take: TakeContext, startedAt start: Date) {
        let wantsTitle = settings.meetingTitlesFromCalendar
        let wantsGuests = settings.meetingSpeakersFromCalendar
        guard wantsTitle || wantsGuests, take.startedAsMeeting else { return }
        let calendar = calendarMeetings.calendar
        guard calendar.access() == .granted else { return }
        Task { [weak self] in
            let events = await calendar.events(around: start, withAttendees: wantsGuests)
            guard let event = MeetingCalendarTitle.event(for: events, at: start), let self, self.controlledTake?.id == take.id else { return }
            if wantsGuests, self.recording?.speakerCandidates.isEmpty == true {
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
