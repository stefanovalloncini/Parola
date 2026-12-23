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
    /// The call service its link or place names, as a detected call is named; nil when neither says.
    let service: String?

    init?(_ event: MeetingCalendarEvent) {
        guard UpcomingMeetingRules.isMeeting(event), let title = UpcomingMeetingRules.title(of: event) else { return nil }
        id = event.id
        self.title = title
        start = event.start
        end = event.end
        link = event.link
        guests = MeetingCalendarGuests.candidates(of: event)
        service = UpcomingMeetingRules.service(link: event.link, location: event.location)
    }

    /// A call in another meeting app is not this meeting's; a browser's call may be, and is the only one a link to any other service can be. A meeting that names no service takes a call that started about when it did.
    func accepts(call name: String, startedAt: Date) -> Bool {
        if service == name { return true }
        if service != nil || link != nil { return MeetingDetector.isBrowserName(name) }
        return UpcomingMeetingRules.startsWithCall(self, startedAt: startedAt)
    }

    func accepts(_ call: MeetingDetector.Call) -> Bool {
        accepts(call: call.name, startedAt: call.startedAt)
    }
}

/// The meeting the prompt offers to record now, and the call that started beside it, if one did.
struct StartingMeeting: Equatable, Sendable {
    let meeting: UpcomingMeeting
    var callApp: String?
    /// The call asked to be recorded, so it asks again once this prompt goes unanswered; one merely running doesn't.
    var callAsked = false
}

/// The meeting Join & Record was pressed for, while its call hasn't started.
struct JoiningMeeting: Equatable, Sendable {
    let meeting: UpcomingMeeting
    let until: Date
}

enum UpcomingMeetingRules {
    nonisolated static let shownToday = 3
    /// A meeting is offered from its start until five minutes in, or its end if sooner; a Mac that wakes later says nothing.
    nonisolated static let offerWindow: TimeInterval = 5 * 60
    /// A card's Record shows from ten minutes before its meeting until the meeting ends.
    nonisolated static let recordsAhead: TimeInterval = 10 * 60
    /// How long Join & Record waits for the call.
    nonisolated static let joinWindow: TimeInterval = 10 * 60
    nonisolated static let meetingAppNames = ["Zoom", "Teams", "Webex", "Google Meet", "FaceTime", "Slack", "Skype", "Jitsi"]
    nonisolated static let otherCallHosts = [
        "facetime.apple.com", "whereby.com", "meet.jit.si", "chime.aws", "goto.com", "gotomeeting.com", "bluejeans.com", "skype.com",
    ]

    /// Yours, not all-day, declined, cancelled or untitled, and with a call link, a guest or a meeting app named where it takes place.
    nonisolated static func isMeeting(_ event: MeetingCalendarEvent) -> Bool {
        guard event.isMine, !event.isAllDay, !event.declined, !event.isCancelled, title(of: event) != nil else { return false }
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

    nonisolated static func service(link: URL?, location: String?) -> String? {
        if let host = link?.host() {
            if let service = MeetingDetector.serviceName(forHost: host) { return service }
            if host.lowercased() == "facetime.apple.com" { return "FaceTime" }
        }
        guard let location else { return nil }
        return Set(MeetingDetector.knownMeetingApps.values).sorted().first {
            location.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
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

    nonisolated static func windowEnd(of meeting: UpcomingMeeting) -> Date {
        min(meeting.start.addingTimeInterval(offerWindow), meeting.end)
    }

    nonisolated static func isStarting(_ meeting: UpcomingMeeting, at now: Date) -> Bool {
        meeting.start <= now && now < windowEnd(of: meeting)
    }

    /// From ten minutes before the meeting, for a call joined early; one joined late is still its own.
    nonisolated static func startsWithCall(_ meeting: UpcomingMeeting, startedAt: Date) -> Bool {
        meeting.start.addingTimeInterval(-recordsAhead) <= startedAt
    }

    nonisolated static func canRecord(_ meeting: UpcomingMeeting, at now: Date) -> Bool {
        meeting.start.addingTimeInterval(-recordsAhead) <= now && now < meeting.end
    }

    /// Counted from the meeting's start for one joined early, whose host may let people in only then.
    nonisolated static func joinEnd(of meeting: UpcomingMeeting, pressedAt now: Date) -> Date {
        min(max(now, meeting.start).addingTimeInterval(joinWindow), meeting.end)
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
        var openLink: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    }

    /// The calendar is read again this often, besides when it changes and at wake.
    nonisolated static let readInterval: TimeInterval = 5 * 60
    /// The longest the watch sleeps: a meeting turned away is asked again, and Home drops one that ended, within this.
    nonisolated static let tickInterval: TimeInterval = 60

    /// A test launch never reaches the real calendar.
    @ObservationIgnored var calendar: any MeetingCalendar
    /// Link to Calendar Event…, for a recording already in the library.
    @ObservationIgnored let eventLinker = CalendarEventLinker()
    /// Why a calendar switch went back off; shown under the switches until one is turned on again.
    var accessNote: String?
    private(set) var upcoming: [UpcomingMeeting] = []
    private(set) var starting: StartingMeeting? {
        didSet { startingChanged(from: oldValue) }
    }
    private(set) var joining: JoiningMeeting?

    @ObservationIgnored private var meetings: [UpcomingMeeting] = []
    /// Meetings asked about, recorded or answered through their call, until their window closes; none is asked twice.
    @ObservationIgnored private var settled: [String: Date] = [:]
    /// The meeting Not Now was given for: a call of its own that starts within its window is taken in quietly.
    @ObservationIgnored private var dismissed: UpcomingMeeting?
    /// A call that started while a meeting was offered and didn't join its prompt; it is offered once that prompt goes unanswered.
    @ObservationIgnored private var waitingCall: String?
    @ObservationIgnored private var lastRead: Date?
    @ObservationIgnored private var readSerial = 0
    @ObservationIgnored private var watchesForReal = false
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var pendingRead: Task<Void, Never>?
    @ObservationIgnored private var joinTimeout: Task<Void, Never>?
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
            clock: bootstrap.clock,
            standIns: bootstrap.mode == .test ? StandIns(openLink: { _ in true }) : StandIns()
        )
    }

    isolated deinit {
        watch?.cancel()
        pendingRead?.cancel()
        joinTimeout?.cancel()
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

    /// Whether any of the switches lets Parola read the calendar.
    var readsCalendar: Bool {
        settings.meetingTitlesFromCalendar || settings.meetingSpeakersFromCalendar || settings.upcomingMeetingsFromCalendar
    }

    /// Opens the sheet with the events around an entry's recording.
    @discardableResult
    func askForEvent(of entry: LibraryEntry?) -> Task<Void, Never>? {
        guard let entry else { return nil }
        let title = LibraryEntryDisplay.listTitle(for: entry, showsAITitle: settings.showAITitles)
        return eventLinker.open(for: entry.id, shownTitle: title, takesGuests: settings.meetingSpeakersFromCalendar, calendar: calendar)
    }

    /// Link to Calendar Event… shows for a take or an imported file; a web page's audio has no event of yours behind it.
    func offersEvent(for entry: LibraryEntry?) -> Bool {
        readsCalendar && entry?.manifest.source != .web
    }

    /// The same for the open transcript, by its page's link alone: a menu that read the entry would redraw on every library write.
    func offersEvent(forEntryFrom link: URL?) -> Bool {
        readsCalendar && link == nil
    }

    /// A switch left on after access was taken back says so in the pane; it never asks from here.
    func noteLostAccess() {
        guard readsCalendar else { return }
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
        settled = [:]
        dismissed = nil
        waitingCall = nil
        lastRead = nil
        if !upcoming.isEmpty { upcoming = [] }
        starting = nil
        stopJoining()
    }

    private func restartWatch() {
        guard watchesForReal else { return }
        stopWatch()
        // The read before access was granted found nothing, and would put the next one off.
        lastRead = nil
        startWatch()
    }

    /// Reads when the calendar changes, at wake and every few minutes; between reads it wakes for a meeting's start, the end of its window, and once a minute.
    private func startWatch() {
        guard watch == nil else { return }
        if calendar.postsChanges { observe(NotificationCenter.default, .EKEventStoreChanged) }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)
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
        pendingRead?.cancel()
        pendingRead = nil
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers = []
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.readSoon() }
        }
        observers.append((center, token))
    }

    /// A sync posts changes in bursts; one read follows them.
    private func readSoon() {
        guard pendingRead == nil else { return }
        let clock = clock
        pendingRead = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2), clock: clock)
            guard !Task.isCancelled, let self else { return }
            self.pendingRead = nil
            await self.refresh()
        }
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
        var wakes = [now.addingTimeInterval(Self.tickInterval)]
        wakes += meetings.lazy.map(\.start).filter { $0 > now }
        if let starting { wakes.append(UpcomingMeetingRules.windowEnd(of: starting.meeting)) }
        let next = wakes.min() ?? now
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
        check()
    }

    /// A take or a run that ended may let a meeting still in its window be asked about.
    func recheck() {
        guard settings.upcomingMeetingsFromCalendar else { return }
        check()
    }

    private func check() {
        let now = standIns.now()
        settled = settled.filter { $0.value > now }
        if let dismissed, !UpcomingMeetingRules.isStarting(dismissed, at: now) { self.dismissed = nil }
        let shown = UpcomingMeetingRules.upcoming(meetings, at: now)
        if shown != upcoming { upcoming = shown }
        // The card is where the wait shows and can be cancelled, so it never outlives its card.
        if let joining, !shown.contains(where: { $0.id == joining.meeting.id }) { stopJoining() }
        if let current = starting,
           !UpcomingMeetingRules.isStarting(current.meeting, at: now) || !meetings.contains(where: { $0.id == current.meeting.id }) {
            lowerUnanswered()
        }
        guard starting == nil else { return }
        for meeting in meetings where UpcomingMeetingRules.isStarting(meeting, at: now) && settled[meeting.id] == nil {
            if offer(meeting) { return }
        }
    }

    // MARK: - The prompt

    /// Never over a take, work in flight or another app's call prompt; such a meeting is asked again while its window lasts. A prompt for its own call becomes this one.
    private func offer(_ meeting: UpcomingMeeting) -> Bool {
        guard let host, !host.recordingActive, host.meetingPromptMayShow else { return false }
        if let app = host.meetingDetectedApp {
            guard accepts(app, for: meeting) else { return false }
            host.meetingDetectedApp = nil
            open(meeting, call: app, asked: true)
            return true
        }
        let detector = host.meetingDetector
        let calls = detector.calls.filter { meeting.accepts($0) }
        if calls.contains(where: { detector.isSnoozed(appName: $0.name) }) {
            settle(meeting)
            return false
        }
        open(meeting, call: calls.last?.name)
        return true
    }

    private func accepts(_ appName: String, for meeting: UpcomingMeeting) -> Bool {
        meeting.accepts(call: appName, startedAt: host?.meetingDetector.call(named: appName)?.startedAt ?? standIns.now())
    }

    private func open(_ meeting: UpcomingMeeting, call: String?, asked: Bool = false) {
        settle(meeting)
        starting = StartingMeeting(meeting: meeting, callApp: call, callAsked: asked)
    }

    private func settle(_ meeting: UpcomingMeeting) {
        settled[meeting.id] = UpcomingMeetingRules.windowEnd(of: meeting)
    }

    /// A call that starts while its meeting is offered joins that prompt, and one that starts after Not Now on it is muted with it; another app's call, or a second one, waits for the prompt to go.
    func takesCall(_ appName: String) -> Bool {
        let now = standIns.now()
        if let current = starting, !UpcomingMeetingRules.isStarting(current.meeting, at: now) { lowerUnanswered() }
        if var current = starting {
            if current.callApp == appName || (current.callApp == nil && accepts(appName, for: current.meeting)) {
                current.callApp = appName
                current.callAsked = true
                starting = current
            } else {
                waitingCall = appName
            }
            return true
        }
        if let dismissed, UpcomingMeetingRules.isStarting(dismissed, at: now), accepts(appName, for: dismissed) {
            host?.meetingDetector.snooze(appName: appName)
            return true
        }
        return false
    }

    /// Not Now was just given for the meeting of this very service; a meeting that names none says nothing about a call.
    func turnedAway(_ appName: String) -> Bool {
        guard let dismissed, UpcomingMeetingRules.isStarting(dismissed, at: standIns.now()) else { return false }
        return dismissed.service == appName
    }

    /// The call beside the offered meeting ended; Record then records the meeting as Record Meeting does.
    func callEnded(_ appName: String) {
        if starting?.callApp == appName { starting?.callApp = nil }
        if waitingCall == appName { waitingCall = nil }
    }

    /// Any take that starts answers the prompt and ends the wait for a call.
    func takeStarted() {
        waitingCall = nil
        starting = nil
        stopJoining()
    }

    /// Record on a prompt whose window has closed only takes it down.
    func recordStarting() {
        guard let current = starting, let host else { return }
        guard UpcomingMeetingRules.isStarting(current.meeting, at: standIns.now()) else { return lowerUnanswered() }
        startTake(current.meeting, call: current.callApp, host: host)
    }

    /// Not Now mutes the call beside it too, and any call of its own that starts within its window.
    func dismissStarting() {
        guard let current = starting else { return }
        if let app = current.callApp { host?.meetingDetector.snooze(appName: app) }
        dismissed = current.meeting
        lowerUnanswered()
    }

    /// The calls the prompt held back ask for themselves again: the one that waited, else the one that had joined it.
    private func lowerUnanswered() {
        let joined = starting.flatMap { $0.callAsked ? $0.callApp : nil }
        starting = nil
        guard let host else { return }
        let detector = host.meetingDetector
        if let app = waitingCall {
            waitingCall = nil
            if detector.call(named: app) != nil { detector.fire(appName: app) }
        }
        // Set here and not fired: with auto-record on, a call fired again would record again after its take was stopped.
        guard let joined, detector.call(named: joined) != nil, !detector.isSnoozed(appName: joined),
              host.meetingPromptMayShow, host.meetingDetectedApp == nil else { return }
        host.meetingDetectedApp = joined
    }

    /// A card's Record, from ten minutes before the meeting until it ends; a call detected for it is the app the take records.
    func record(_ meeting: UpcomingMeeting) {
        guard let host, UpcomingMeetingRules.canRecord(meeting, at: standIns.now()) else { return }
        let call = starting?.meeting.id == meeting.id ? starting?.callApp : runningCall(for: meeting)
        startTake(meeting, call: call, host: host)
    }

    private func runningCall(for meeting: UpcomingMeeting) -> String? {
        host?.meetingDetector.calls.last { meeting.accepts($0) }?.name
    }

    // MARK: - Join & Record

    /// Only where the call can be seen to start: with detection on, and no call the meeting would take already running.
    func canJoin(_ meeting: UpcomingMeeting) -> Bool {
        guard let host, meeting.link != nil else { return false }
        return host.meetingDetector.isEnabled && runningCall(for: meeting) == nil
    }

    /// Opens the call's link and waits for that call to start; the wait is for this meeting only, and one at a time.
    func join(_ meeting: UpcomingMeeting) {
        let now = standIns.now()
        guard let host, !host.recordingActive, UpcomingMeetingRules.canRecord(meeting, at: now) else { return }
        guard canJoin(meeting), let link = meeting.link else { return record(meeting) }
        guard standIns.openLink(link) else { return }
        settle(meeting)
        if starting?.meeting.id == meeting.id { lowerUnanswered() }
        let until = UpcomingMeetingRules.joinEnd(of: meeting, pressedAt: now)
        joining = JoiningMeeting(meeting: meeting, until: until)
        joinTimeout?.cancel()
        let clock = clock
        joinTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(until.timeIntervalSince(now)), clock: clock)
            guard !Task.isCancelled else { return }
            self?.stopJoining()
        }
    }

    func stopJoining() {
        joinTimeout?.cancel()
        joinTimeout = nil
        if joining != nil { joining = nil }
    }

    /// The call Join & Record waits for has started; it says so as a take a call started does, since the person is looking at the call.
    func recordsJoined(_ appName: String) -> Bool {
        guard let joining, let host, !host.recordingActive, standIns.now() < joining.until,
              accepts(appName, for: joining.meeting) else { return false }
        stopJoining()
        startTake(joining.meeting, call: appName, automatically: true, host: host)
        return true
    }

    /// A meeting take titled after the event, with its guests as speaker names when Calendar may suggest them.
    private func startTake(_ meeting: UpcomingMeeting, call: String?, automatically: Bool = false, host: any CalendarMeetingsHost) {
        guard !host.recordingActive else { return }
        settle(meeting)
        let before = host.recording?.takeID
        if let call, host.meetingDetector.call(named: call) != nil {
            host.startMeetingRecording(appName: call, automatically: automatically)
        } else {
            // startMeetingRecording() records the app of whatever call prompt is still up.
            host.meetingDetectedApp = nil
            host.startMeetingRecording()
        }
        guard let take = host.recording?.takeID, take != before else { return }
        host.renameTake(meeting.title)
        if settings.meetingSpeakersFromCalendar, !meeting.guests.isEmpty {
            host.updateSession(of: take) { $0.speakerCandidates = meeting.guests }
        }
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
