import AppKit
import EventKit
import Foundation
import ParolaCore

/// A calendar event that looks like a meeting, as Home lists it and the prompt offers it.
struct UpcomingMeeting: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let start: Date
    let end: Date
    let link: URL?
    let guests: [SpeakerCandidate]

    init?(_ event: MeetingCalendarEvent) {
        guard UpcomingMeetingRules.isMeeting(event), let title = UpcomingMeetingRules.title(of: event) else { return nil }
        id = event.id
        self.title = title
        start = event.start
        end = event.end
        link = event.link
        guests = MeetingCalendarGuests.candidates(of: event)
    }
}

/// The meeting the prompt offers to record now, and the call that started beside it, if one did.
struct StartingMeeting: Equatable, Sendable {
    let meeting: UpcomingMeeting
    var callApp: String?
}

enum UpcomingMeetingRules {
    nonisolated static let shownToday = 3
    /// A meeting is offered from its start until five minutes in, or its end if sooner; a Mac that wakes later says nothing.
    nonisolated static let offerWindow: TimeInterval = 5 * 60
    nonisolated static let meetingAppNames = ["Zoom", "Teams", "Webex", "Google Meet", "FaceTime", "Slack", "Skype", "Jitsi"]
    nonisolated static let otherCallHosts = [
        "facetime.apple.com", "whereby.com", "meet.jit.si", "chime.aws", "goto.com", "gotomeeting.com", "bluejeans.com", "skype.com",
    ]

    /// Not all-day, declined, cancelled or untitled, and with a call link, a guest or a meeting app named where it takes place.
    nonisolated static func isMeeting(_ event: MeetingCalendarEvent) -> Bool {
        guard !event.isAllDay, !event.declined, !event.isCancelled, title(of: event) != nil else { return false }
        return event.link != nil || hasGuests(event) || namesMeetingApp(event.location)
    }

    nonisolated static func title(of event: MeetingCalendarEvent) -> String? {
        guard let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        return title
    }

    nonisolated static func hasGuests(_ event: MeetingCalendarEvent) -> Bool {
        event.attendees.contains { !$0.isCurrentUser && ($0.kind == .person || $0.kind == .unknown) }
    }

    nonisolated static func namesMeetingApp(_ location: String?) -> Bool {
        guard let location else { return false }
        return meetingAppNames.contains { location.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    nonisolated static func isCallHost(_ host: String) -> Bool {
        let host = host.lowercased()
        return MeetingDetector.serviceName(forHost: host) != nil || otherCallHosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// The first web link to a call service in the texts, in their order.
    nonisolated static func callLink(in texts: [String?]) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for text in texts.compactMap(\.self) where !text.isEmpty {
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let url = match.url, ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                      let host = url.host(), isCallHost(host) else { continue }
                return url
            }
        }
        return nil
    }

    /// Today's meetings not yet over, the first few; once today has none left, tomorrow's first.
    nonisolated static func upcoming(_ meetings: [UpcomingMeeting], at now: Date, calendar: Calendar = .current) -> [UpcomingMeeting] {
        let today = meetings.filter { calendar.isDate($0.start, inSameDayAs: now) && $0.end > now }
        if !today.isEmpty { return Array(today.prefix(shownToday)) }
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) else { return [] }
        return Array(meetings.filter { calendar.isDate($0.start, inSameDayAs: tomorrow) }.prefix(1))
    }

    nonisolated static func isStarting(_ meeting: UpcomingMeeting, at now: Date) -> Bool {
        meeting.start <= now && now < min(meeting.start.addingTimeInterval(offerWindow), meeting.end)
    }
}

/// What the calendar's meetings read and call on the rest of the app, each an existing member of `AppModel`.
@MainActor
protocol CalendarMeetingsHost: AnyObject {
    // MARK: - Meeting prompt
    var meetingDetectedApp: String? { get set }
    var meetingPromptMayShow: Bool { get }
    var meetingNotifier: MeetingNotifier? { get }
    var meetingDetector: MeetingDetector { get }
    // MARK: - Takes
    var recordingActive: Bool { get }
    var recording: RecordingSession? { get }
    func startMeetingRecording()
    func startMeetingRecording(appName: String, automatically: Bool)
    func renameTake(_ title: String)
    func updateSession(of takeID: Int?, _ change: (inout RecordingSession) -> Void)
}

extension AppModel: CalendarMeetingsHost {}

/// The calendar's side of meetings: the switches that need Calendar access, the meetings Home lists, and the prompt when one starts.
@MainActor
@Observable
final class CalendarMeetings {
    struct StandIns {
        var now: @MainActor () -> Date = { Date() }
    }

    nonisolated static let readInterval: TimeInterval = 60

    /// A test launch never reaches the real calendar.
    @ObservationIgnored var calendar: any MeetingCalendar
    /// Why a calendar switch went back off; shown under the switches until one is turned on again.
    var accessNote: String?
    private(set) var upcoming: [UpcomingMeeting] = []
    private(set) var starting: StartingMeeting? {
        didSet { startingChanged(from: oldValue) }
    }

    @ObservationIgnored private var meetings: [UpcomingMeeting] = []
    /// Meetings whose start was seen, offered or not; none is offered twice.
    @ObservationIgnored private var offered: Set<String> = []
    /// A meeting that began during a call nobody was asked about; the next call prompt within its window becomes its prompt instead.
    @ObservationIgnored private var heldForCall: UpcomingMeeting?
    @ObservationIgnored private var lastRead: Date?
    @ObservationIgnored private var readSerial = 0
    @ObservationIgnored private var watchesForReal = false
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var changeSource: AnyObject?
    @ObservationIgnored private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    @ObservationIgnored private weak var host: (any CalendarMeetingsHost)?

    @ObservationIgnored private let settings: UserSettings
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let standIns: StandIns

    init(calendar: any MeetingCalendar, settings: UserSettings, clock: any Clock<Duration>, standIns: StandIns = StandIns()) {
        self.calendar = calendar
        self.settings = settings
        self.clock = clock
        self.standIns = standIns
    }

    static func make(for bootstrap: AppBootstrap, settings: UserSettings) -> CalendarMeetings {
        CalendarMeetings(
            calendar: bootstrap.mode == .test ? NoMeetingCalendar() : EventKitMeetingCalendar(),
            settings: settings,
            clock: bootstrap.clock
        )
    }

    isolated deinit {
        watch?.cancel()
        for observer in observers { observer.center.removeObserver(observer.token) }
    }

    func connect(to host: any CalendarMeetingsHost) {
        precondition(self.host == nil, "calendar meetings connect to their host once")
        self.host = host
    }

    // MARK: - Switches

    /// Turning the switch on asks for Calendar access; a refusal turns it back off and says where to allow it.
    @discardableResult
    func setTitlesFromCalendar(_ on: Bool) -> Task<Void, Never>? {
        setSwitch(\.meetingTitlesFromCalendar, on)
    }

    /// The guest list needs the same Calendar access as the title, asked for the same way.
    @discardableResult
    func setSpeakersFromCalendar(_ on: Bool) -> Task<Void, Never>? {
        setSwitch(\.meetingSpeakersFromCalendar, on)
    }

    @discardableResult
    func setShowsUpcoming(_ on: Bool) -> Task<Void, Never>? {
        setSwitch(\.upcomingMeetingsFromCalendar, on)
    }

    private func setSwitch(_ toggle: ReferenceWritableKeyPath<UserSettings, Bool>, _ on: Bool) -> Task<Void, Never>? {
        accessNote = nil
        settings[keyPath: toggle] = on
        guard on else { return nil }
        let calendar = calendar
        return Task { [weak self] in
            var granted = calendar.access() == .granted
            if calendar.access() == .notDetermined { granted = await calendar.requestAccess() }
            guard let self, self.settings[keyPath: toggle] else { return }
            if granted {
                if toggle == \UserSettings.upcomingMeetingsFromCalendar { self.restartWatch() }
                return
            }
            ParolaLog.notice(.appPermissions, "calendar access for meetings was refused")
            self.settings[keyPath: toggle] = false
            self.accessNote = AppModel.calendarAccessOffMessage()
        }
    }

    /// A switch left on after access was taken back says so in the pane; it never asks from here.
    func noteLostAccess() {
        guard settings.meetingTitlesFromCalendar || settings.meetingSpeakersFromCalendar || settings.upcomingMeetingsFromCalendar else { return }
        accessNote = calendar.access() == .refused ? AppModel.calendarAccessOffMessage() : nil
    }

    // MARK: - Watching

    /// Only a launch that watches for meetings for real reads the calendar on its own; a sandbox and a test host never do.
    func beginWatching() {
        watchesForReal = true
        settingChanged()
    }

    /// Off, nothing reads the calendar and nothing it read stays.
    func settingChanged() {
        if settings.upcomingMeetingsFromCalendar {
            if watchesForReal { startWatch() }
            return
        }
        stopWatch()
        meetings = []
        offered = []
        heldForCall = nil
        lastRead = nil
        if !upcoming.isEmpty { upcoming = [] }
        starting = nil
    }

    private func restartWatch() {
        guard watchesForReal else { return }
        stopWatch()
        startWatch()
    }

    /// Reads again when the calendar changes, at wake, and at most once a minute otherwise; between reads it wakes only for a meeting's start.
    private func startWatch() {
        guard watch == nil else { return }
        let source = calendar.changeSource()
        changeSource = source
        if let source { observe(NotificationCenter.default, .EKEventStoreChanged, object: source) }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification, object: nil)
        let clock = clock
        watch = Task { [weak self] in
            while !Task.isCancelled {
                guard let pause = await self?.tick() else { return }
                try? await Task.sleep(for: pause, clock: clock)
            }
        }
    }

    private func stopWatch() {
        watch?.cancel()
        watch = nil
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers = []
        changeSource = nil
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, object: AnyObject?) {
        let token = center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        observers.append((center, token))
    }

    private func tick() async -> Duration {
        let now = standIns.now()
        if let lastRead, now.timeIntervalSince(lastRead) < Self.readInterval {
            check()
        } else {
            await refresh()
        }
        return pause()
    }

    private func pause() -> Duration {
        let now = standIns.now()
        var next = (lastRead ?? now).addingTimeInterval(Self.readInterval)
        if let start = meetings.lazy.filter({ !self.offered.contains($0.id) && $0.start > now }).map(\.start).min(), start < next {
            next = start
        }
        return .seconds(max(1, next.timeIntervalSince(now)))
    }

    /// Reads today's and tomorrow's meetings, then offers the one starting now.
    func refresh() async {
        guard settings.upcomingMeetingsFromCalendar else { return }
        readSerial += 1
        let serial = readSerial
        let now = standIns.now()
        lastRead = now
        let calendar = calendar
        var events: [MeetingCalendarEvent] = []
        if calendar.access() == .granted {
            let day = Calendar.current.startOfDay(for: now)
            let end = Calendar.current.date(byAdding: .day, value: 2, to: day) ?? now.addingTimeInterval(2 * 86_400)
            events = await calendar.events(from: day, to: end)
        }
        guard serial == readSerial, settings.upcomingMeetingsFromCalendar else { return }
        meetings = events.compactMap(UpcomingMeeting.init).sorted { $0.start < $1.start }
        offered.formIntersection(meetings.map(\.id))
        check()
    }

    private func check() {
        let now = standIns.now()
        let shown = UpcomingMeetingRules.upcoming(meetings, at: now)
        if shown != upcoming { upcoming = shown }
        if let current = starting, !meetings.contains(where: { $0.id == current.meeting.id && $0.end > now }) { starting = nil }
        for meeting in meetings where UpcomingMeetingRules.isStarting(meeting, at: now) && !offered.contains(meeting.id) {
            offered.insert(meeting.id)
            offer(meeting)
        }
    }

    // MARK: - The prompt

    /// Never over a take or work in flight; a call's prompt already up becomes this one, and a call nobody was asked about holds it back.
    private func offer(_ meeting: UpcomingMeeting) {
        guard let host, starting == nil, !host.recordingActive, host.meetingPromptMayShow else { return }
        if let app = host.meetingDetectedApp {
            host.meetingDetectedApp = nil
            starting = StartingMeeting(meeting: meeting, callApp: app)
        } else if host.meetingDetector.calls.isEmpty {
            starting = StartingMeeting(meeting: meeting)
        } else {
            heldForCall = meeting
        }
    }

    /// A call that starts while a meeting is offered, or just after one was held back, joins that prompt: one prompt, not two.
    func takesCall(_ appName: String) -> Bool {
        if var current = starting {
            if current.callApp == nil {
                current.callApp = appName
                starting = current
            }
            return true
        }
        guard let held = heldForCall else { return false }
        heldForCall = nil
        guard let host, UpcomingMeetingRules.isStarting(held, at: standIns.now()), host.meetingPromptMayShow,
              host.meetingDetectedApp == nil, !host.recordingActive else { return false }
        starting = StartingMeeting(meeting: held, callApp: appName)
        return true
    }

    /// The call beside the offered meeting ended; Record then records the meeting as Record Meeting does.
    func callEnded(_ appName: String) {
        if starting?.callApp == appName { starting?.callApp = nil }
    }

    /// Any take that starts answers the prompt.
    func takeStarted() {
        heldForCall = nil
        starting = nil
    }

    func recordStarting() {
        guard let starting else { return }
        record(starting.meeting, call: starting.callApp)
    }

    /// Not Now mutes the call beside it too, until that call ends, as the call's own Not Now does.
    func dismissStarting() {
        guard let starting else { return }
        if let app = starting.callApp { host?.meetingDetector.snooze(appName: app) }
        self.starting = nil
    }

    /// A meeting take titled after the event, with its guests as speaker names; the call beside it, if any, is the app it records.
    func record(_ meeting: UpcomingMeeting, call: String? = nil) {
        guard let host, !host.recordingActive else { return }
        offered.insert(meeting.id)
        let before = host.recording?.takeID
        if let call, host.meetingDetector.call(named: call) != nil {
            host.startMeetingRecording(appName: call, automatically: false)
        } else {
            host.startMeetingRecording()
        }
        guard let take = host.recording?.takeID, take != before else { return }
        host.renameTake(meeting.title)
        if !meeting.guests.isEmpty { host.updateSession(of: take) { $0.speakerCandidates = meeting.guests } }
    }

    private func startingChanged(from old: StartingMeeting?) {
        guard starting?.meeting.id != old?.meeting.id else { return }
        if old != nil { host?.meetingNotifier?.meetingStartingLowered() }
        if let starting { host?.meetingNotifier?.meetingStartingRaised(starting.meeting) }
    }

    nonisolated static func startingTitle(_ title: String, bundle: Bundle = .main) -> String {
        String(localized: "\(title) is starting", bundle: bundle)
    }
}
