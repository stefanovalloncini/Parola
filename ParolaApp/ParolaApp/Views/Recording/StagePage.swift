import AppKit
import SwiftUI
import ParolaCore

/// The one look the Stage wears for each state of a take's session.
enum StageMode: Equatable {
    case countIn(Int)
    case preparing(String, Double?)
    case starting
    case live
    case paused
    case finishing
    case transcribing(Double?)
    /// In the library, its page waiting for the notepad to give up the keyboard.
    case landed
    case landing
    case failed(String)

    static func `for`(_ state: RecordingSession.State, isStreaming: Bool) -> StageMode {
        switch state {
        case .arming(.countIn(let remaining)): .countIn(remaining)
        case .arming(.preparingModel(let name, let download)): .preparing(name, download)
        case .arming(.startingCapture): .starting
        case .recording: .live
        case .paused: .paused
        case .finishing: .finishing
        case .transcribing(let progress): .transcribing(progress)
        case .done: .landing
        case .failed(let message): .failed(message)
        }
    }
}

extension RecordingSession {
    var mode: StageMode {
        guard waitsForNotepad, case .done(let entryID) = state else { return StageMode.for(state, isStreaming: isStreaming) }
        return entryID == nil ? .finishing : .landed
    }
}

/// The window while a take runs: a recorder built to be filmed.
struct StagePage: View {
    let take: RecordingSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entered = false
    @State private var isOnScreen = true
    @AppStorage(StageNotes.shownKey, store: DefaultsStore.current) private var notesShown = false
    @State private var notesJustOpened = false
    @State private var isNarrow = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: DS.Spacing.small)
            VStack(spacing: DS.Spacing.small) {
                StageTimeSlot(take: take, isOnScreen: isOnScreen)
                    .stageLanding(.time, from: take)
                StageFacts(take: take, isOnScreen: isOnScreen)
                    .leavesFirst()
            }
            Spacer(minLength: DS.Spacing.large)
                .frame(maxHeight: 44)
            stageBand
                .frame(height: StageBand.height(streaming: take.wordsShowLive))
                .stageLanding(.band, from: take)
            Spacer(minLength: DS.Spacing.large)
                .frame(maxHeight: textGap)
            stageWords
                .leavesFirst()
                // Ahead of the spacers: a short window gives up spacing first, then lines, never the bar's clearance.
                .layoutPriority(1)
            Spacer(minLength: 0)
            Color.clear
                .frame(height: StageControls.reservedHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Bool.self) { $0.size.width < StageNotes.besideWidth } action: { isNarrow = $0 }
        .onChange(of: notesShown) { _, shown in notesJustOpened = shown }
        .onChange(of: take.takeID) { notesJustOpened = false }
        .scaleEffect(Self.entranceScale(entered: entered, reduceMotion: reduceMotion))
        .opacity(Self.entranceOpacity(entered: entered))
        .overlay(alignment: .bottom) {
            StageControls(take: take)
                .leavesFirst()
                .padding(.bottom, StageControls.bottomInset)
                .offset(y: Self.controlsLift(entered: entered, reduceMotion: reduceMotion))
                .opacity(Self.entranceOpacity(entered: entered))
        }
        .background(WindowShownReader { isOnScreen = $0 })
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: Self.accessibilityTitle(
            for: take.mode, failedWhile: take.failedWhile, from: take.source.label.lowercased()
        )))
        .modifier(StageSidebarFold())
        .onAppear(perform: enter)
    }

    /// One layout that turns, not two views, so a window drawn narrower keeps the line being typed and its caret.
    private var stageWords: some View {
        let layout = isNarrow
            ? AnyLayout(VStackLayout(spacing: DS.Spacing.small))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
        let textHeight = notesShown && !isNarrow ? StageNotes.height : StageLiveText.height
        return layout {
            stageText
                .frame(minHeight: StageLiveText.minHeight, maxHeight: textHeight)
            if notesShown {
                StageNotes(take: take, isOnScreen: isOnScreen, startsWriting: notesJustOpened)
                    .id(take.takeID)
                    .frame(minHeight: StageNotes.minHeight, maxHeight: StageNotes.height)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: notesShown ? StageNotes.maxWidth : .infinity)
        .animation(reduceMotion ? nil : DS.Motion.resize, value: notesShown)
    }

    private var stageBand: some View {
        ZStack {
            switch take.mode {
            case .transcribing(let progress):
                TakeOverview(progress: progress, height: bandHeight)
                    .padding(.horizontal, DS.Spacing.large)
                    .transition(.opacity)
            case .landed:
                TakeOverview(progress: nil, height: bandHeight)
                    .padding(.horizontal, DS.Spacing.large)
                    .transition(.opacity)
            case .failed:
                TakeOverview(progress: nil, height: bandHeight)
                    .padding(.horizontal, DS.Spacing.large)
                    .saturation(0)
                    .opacity(0.45)
                    .transition(.opacity)
            default:
                StageBand(take: take, isOnScreen: isOnScreen)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: Self.showsOverview(take.mode))
    }

    /// The gap under the band: 44 pt above live words, 24 above a file take's quiet line and a failure's card, the same in every state so the clock never moves when a take fails.
    private var textGap: CGFloat {
        take.wordsShowLive ? 44 : DS.Spacing.large
    }

    private var bandHeight: CGFloat {
        StageBand.height(streaming: take.wordsShowLive)
    }

    nonisolated static func showsOverview(_ mode: StageMode) -> Bool {
        switch mode {
        case .transcribing, .landed, .failed: true
        default: false
        }
    }

    @ViewBuilder
    private var stageText: some View {
        switch take.mode {
        case .transcribing:
            StageTakeText(isOnScreen: isOnScreen)
        case .landed:
            StageLandedLine(take: take)
        case .failed(let message):
            ErrorBanner(message: message, take: take)
                .frame(maxWidth: StageLiveText.width)
                .padding(.horizontal, DS.Spacing.large)
                .frame(maxHeight: .infinity, alignment: .top)
        default:
            if take.isStreaming, case .unavailable(let reason) = take.liveTextNote {
                Text(verbatim: reason)
                    .font(DS.Font.body)
                    .foregroundStyle(DS.Color.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if take.wordsShowLive || take.hasLiveText || take.liveTextNote == .stopped {
                StageLiveText(isOnScreen: isOnScreen)
                    .overlay(alignment: .bottom) { StageLiveNote(note: take.liveTextNote, download: take.modelDownload) }
                    .overlay(alignment: .top) { CatchMeUpCard() }
            } else if case .unavailable(let reason) = take.liveTextNote {
                VStack(spacing: DS.Spacing.snug) {
                    Text("No live text for this recording. The transcript comes when you stop.")
                    Text(verbatim: reason).font(DS.Font.secondary)
                }
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else if take.savesAudioOnly {
                LiveQuietLine(text: "Recording audio only. You can transcribe it after you stop.", alignment: .top)
            } else {
                LiveQuietLine(text: "Transcript appears when you stop", alignment: .top)
            }
        }
    }

    /// What VoiceOver calls the page: what the take is doing now, paused and finishing included.
    nonisolated static func accessibilityTitle(
        for mode: StageMode, failedWhile: RecordingSession.FailedWhile? = nil, from: String, bundle: Bundle = .main
    ) -> String {
        switch mode {
        case .countIn, .preparing, .starting: String(localized: "Getting ready to record from \(from)", bundle: bundle)
        case .live, .landing: String(localized: "Recording from \(from)", bundle: bundle)
        case .paused: String(localized: "Recording from \(from), paused", bundle: bundle)
        case .finishing: String(localized: "Finishing the recording", bundle: bundle)
        case .landed: String(localized: "The recording is saved", bundle: bundle)
        case .transcribing: String(localized: "Transcribing the recording", bundle: bundle)
        case .failed where failedWhile == .starting: String(localized: "Couldn't start the recording", bundle: bundle)
        case .failed: String(localized: "The recording stopped", bundle: bundle)
        }
    }

    /// The page grows a touch into place as its controls rise; under Reduce Motion both only fade in.
    nonisolated static func entranceScale(entered: Bool, reduceMotion: Bool) -> CGFloat {
        entered || reduceMotion ? 1 : 0.97
    }

    nonisolated static func controlsLift(entered: Bool, reduceMotion: Bool) -> CGFloat {
        entered || reduceMotion ? 0 : 18
    }

    /// Never fully clear: the entrance starts one hop after the page it replaces is gone, and a clear first frame flashes empty.
    nonisolated static func entranceOpacity(entered: Bool) -> Double {
        entered ? 1 : 0.3
    }

    static func entrance(reduceMotion: Bool) -> Animation {
        reduceMotion ? DS.Motion.crossfade : DS.Motion.takeEntry
    }

    /// Only a take that just began plays the entrance; coming back from another page mid-take shows the Stage as it is.
    private func enter() {
        guard take.elapsed(at: Date()) < 1.5 else {
            entered = true
            return
        }
        // The same hop the sidebar fold waits for, so the two start in one frame and read as one motion.
        Task { @MainActor in
            withAnimation(Self.entrance(reduceMotion: reduceMotion)) {
                entered = true
            }
        }
    }
}

/// Said where the transcript was to appear: the take is saved, and its page waits for the notepad.
struct StageLandedLine: View {
    let take: RecordingSession
    @Environment(AppModel.self) private var model

    var body: some View {
        LiveQuietLine(
            text: Self.hasTranscript(take, model: model)
                ? "The transcript is ready. It opens when you leave the notes."
                : "The recording is saved. It opens when you leave the notes.",
            alignment: .top
        )
        .axLeaf("Stage.Label.Landed")
    }

    /// False for a take saved as audio alone, or whose transcription was stopped.
    static func hasTranscript(_ take: RecordingSession, model: AppModel) -> Bool {
        guard case .done(let entryID?) = take.state, let entry = model.libraryEntry(id: entryID) else { return true }
        return !entry.modelName.isEmpty
    }
}

/// The Stage's big line: the take's time, the count-in's number, or the model a live take waits on.
struct StageTimeSlot: View {
    let take: RecordingSession
    let isOnScreen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            switch take.mode {
            case .countIn(let remaining):
                Text(verbatim: String(remaining))
                    .font(DS.Font.takeTimerStage)
                    .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
                    .animation(reduceMotion ? nil : .snappy(duration: 0.3), value: remaining)
                    .accessibilityLabel("Count-in")
                    .accessibilityValue(Text(verbatim: String(remaining)))
            case .preparing(let name, let download):
                clockSized {
                    Text(verbatim: Self.preparingText(name: name, download: download))
                        .font(DS.Font.takePreparingStage)
                        .lineLimit(1)
                }
            case .paused:
                StageClock(take: take, font: DS.Font.takeTimerStage, rolls: true, ticks: isOnScreen)
                    .modifier(PausedBlink(blinks: isOnScreen && !reduceMotion))
            default:
                StageClock(take: take, font: DS.Font.takeTimerStage, rolls: true, ticks: isOnScreen)
            }
        }
        .foregroundStyle(DS.Color.primaryText)
    }

    /// "Preparing Whisper Turbo · 42%" while the model downloads, "Preparing Whisper Turbo…" while it loads.
    static func preparingText(name: String, download: Double?, bundle: Bundle = .main) -> String {
        let model = ModelPickerView.shortLabel(for: AppModel.modelLabel(name))
        guard let download else { return String(localized: "Preparing \(model)…", bundle: bundle) }
        return String(localized: "Preparing \(model)", bundle: bundle) + " · " + AppFormat.percent(download)
    }

    /// The clock's own height, so a line of words in its place moves nothing under it.
    private func clockSized<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Text(verbatim: StageClock.text(seconds: 0))
            .font(DS.Font.takeTimerStage)
            .hidden()
            .overlay { content().fixedSize() }
    }
}

/// A paused clock dims for a second in every two, the way a recorder's display blinks on pause.
struct PausedBlink: ViewModifier {
    let blinks: Bool
    @State private var epoch = Date()

    nonisolated static let period: TimeInterval = 2
    nonisolated static let dimmed = 0.3

    func body(content: Content) -> some View {
        if blinks {
            TimelineView(.periodic(from: epoch, by: Self.period / 2)) { context in
                content.opacity(Self.opacity(at: context.date.timeIntervalSince(epoch)))
            }
        } else {
            content
        }
    }

    nonisolated static func opacity(at elapsed: TimeInterval) -> Double {
        let phase = elapsed.truncatingRemainder(dividingBy: period)
        return phase < period / 2 ? 1 : dimmed
    }
}

/// "● REC · MacBook Pro Microphone ⌄ · Meeting ⌄ · ⚑ 3 · Live transcript", and under it what needs the user's eye.
struct StageFacts: View {
    let take: RecordingSession
    let isOnScreen: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: DS.Spacing.snug) {
            factsRow
            if take.liveBehind {
                Label("Live text is running behind. The full transcript comes when you stop.", systemImage: "hourglass")
            }
            if let warning = TakeRemote.warning(for: take, in: model) {
                Label(warning.message, systemImage: warning.symbol)
                    .symbolVariant(.fill)
                    .foregroundStyle(DS.Color.warningText)
                    .fontWeight(.medium)
            }
        }
        .font(DS.Font.secondary)
        .foregroundStyle(DS.Color.secondaryText)
        // Hung in the gap above the band, so a line coming and going moves nothing on the Stage.
        .overlay(alignment: .bottom) {
            VStack(spacing: DS.Spacing.snug) {
                if Self.saysMuted(mode: take.mode, source: take.source, muted: model.takeMicMuted) {
                    Label("Microphone muted", systemImage: "mic.slash")
                        .symbolVariant(.fill)
                        .font(DS.Font.secondary)
                        .foregroundStyle(DS.Color.warningText)
                        .fontWeight(.medium)
                        .axLeaf("Stage.Label.Muted")
                }
                StageNoticeLine(take: take)
            }
            .frame(width: StageLiveText.width)
            .alignmentGuide(.bottom) { $0[.top] - DS.Spacing.snug }
            .allowsHitTesting(false)
        }
        .onPreferenceChange(CategoryInToolbarKey.self) { inToolbar in
            if model.takeCategoryInToolbar != inToolbar { model.takeCategoryInToolbar = inToolbar }
        }
        .onDisappear { model.takeCategoryInToolbar = false }
    }

    /// A meeting's lane already says it, and a paused take says PAUSED instead.
    nonisolated static func saysMuted(mode: StageMode, source: AppModel.RecordSource, muted: Bool) -> Bool {
        muted && mode == .live && source == .microphone
    }

    /// The category menu and then the mode line give way as the window narrows; once the menu goes, the toolbar takes the category.
    private var factsRow: some View {
        ViewThatFits(in: .horizontal) {
            row(showsMenu: offersCategory, showsMode: true)
            row(showsMenu: offersCategory, showsMode: false)
            row(showsMenu: false, showsMode: false)
                .preference(key: CategoryInToolbarKey.self, value: offersCategory)
        }
    }

    private var offersCategory: Bool {
        model.features.isEnabled(.meetings) && TakeTitleBar.isEditable(take)
    }

    private func row(showsMenu: Bool, showsMode: Bool) -> some View {
        HStack(spacing: DS.Spacing.snug) {
            status
            if take.isRunning {
                separator
                StageDeviceMenu(take: take)
                if showsMenu {
                    separator
                    StageCategoryMenu(take: take)
                }
                if !take.markers.isEmpty {
                    separator
                    StageMarkerCount(count: take.markers.count, newestLabel: take.newestMarkerLabel)
                }
                if showsMode, let modeLine = Self.modeLine(isStreaming: take.wordsShowLive || take.hasLiveText) {
                    separator
                    if take.hasLiveText {
                        Menu {
                            Button(model.liveTranscriptPanelShown ? "Hide the Floating Panel" : "Show in a Floating Panel") {
                                if model.liveTranscriptPanelShown { model.closeLiveTranscript() } else { model.showLiveTranscript() }
                            }
                            if model.features.isEnabled(.ai) {
                                Button("Catch Me Up") { model.catchMeUp() }
                                    .disabled(!model.canCatchUp || model.catchUp == .working)
                            }
                        } label: {
                            StageMenuLabel(name: modeLine)
                        }
                        .stageMenu()
                        .fixedSize()
                        .axLeaf("Stage.Menu.LiveTranscript")
                    } else {
                        Text(verbatim: modeLine)
                    }
                }
            }
        }
    }

    /// None after Stop: the quiet line under the band says when the transcript comes.
    static func modeLine(isStreaming: Bool, bundle: Bundle = .main) -> String? {
        isStreaming ? String(localized: "Live transcript", bundle: bundle) : nil
    }

    /// "Transcribing… · 42% · 12 min left" as the run reads the take; "Preparing audio…" while the engine has nothing to count yet, "Checking for other languages… · 42%" as it hears the take for turns in another language, "Checking the endings… · 42%" as it decodes the windows its closing lines came from once more, "Detecting speakers…" after it.
    nonisolated static func transcribingLine(
        stage: TranscribeStage?, progress: Double?, remaining: TimeInterval? = nil, preparing: Double? = nil, bundle: Bundle = .main
    ) -> String {
        if stage == .detectingSpeakers { return String(localized: "Detecting speakers…", bundle: bundle) }
        if progress == nil, stage == .preparingAudio {
            guard let preparing else { return String(localized: "Preparing audio…", bundle: bundle) }
            return String(localized: "Preparing audio… · \(AppFormat.percent(preparing))", bundle: bundle)
        }
        var line = switch stage {
        case .checkingSignOffs: String(localized: "Checking the endings…", bundle: bundle)
        case .checkingLanguages: String(localized: "Checking for other languages…", bundle: bundle)
        default: String(localized: "Transcribing…", bundle: bundle)
        }
        guard let progress else { return line }
        line += " · " + AppFormat.percent(progress)
        if let words = LibraryRowFormat.duration(remaining, bundle: bundle) {
            line += " · " + String(localized: "\(words) left", bundle: bundle)
        }
        return line
    }

    private var status: some View {
        HStack(spacing: DS.Spacing.snug) {
            switch take.mode {
            case .countIn, .preparing, .starting:
                TakeLight(take: take)
                Text("Starting…")
            case .paused:
                TakeLight(take: take)
                statusWord("PAUSED", color: DS.Color.warningText)
            case .finishing:
                TakeLight(take: take)
                statusWord("SAVING", color: DS.Color.secondaryText)
            case .failed where take.failedWhile == .starting:
                // Above "Couldn't start the recording" a take that never ran has nothing to add; the blank keeps the line's height.
                Text(verbatim: " ")
                    .accessibilityHidden(true)
            case .landed,
                 .failed where take.failedWhile == .transcribing:
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 10))
                    .accessibilityHidden(true)
                statusWord("SAVED", color: DS.Color.secondaryText)
            case .failed:
                TakeLight(take: take)
                statusWord("STOPPED", color: DS.Color.secondaryText)
            case .transcribing(let progress):
                RecDot(color: DS.Color.accent)
                StageTranscribingStatus(progress: progress, ticks: isOnScreen)
            default:
                TakeLight(take: take, pulsesFrom: isOnScreen && take.state == .recording ? take.clockOrigin : nil)
                statusWord("REC", color: DS.Color.dangerText)
            }
        }
    }

    private func statusWord(_ word: LocalizedStringKey, color: Color) -> some View {
        Text(word)
            .fontWeight(.semibold)
            .tracking(0.6)
            .foregroundStyle(color)
    }

    private var separator: some View {
        Text(verbatim: "·")
            .foregroundStyle(DS.Color.secondaryText.opacity(0.7))
            .accessibilityHidden(true)
    }

    /// A quiet meeting that records your microphone heard neither side, so it names both.
    nonisolated static func silenceWarning(source: AppModel.RecordSource, micTrack: MicTrackState?, bundle: Bundle = .main) -> String {
        switch source {
        case .microphone:
            String(localized: "No voice detected — check your microphone.", bundle: bundle)
        case .systemAudio where AppModel.silenceCountsMic(micTrack):
            String(localized: "No sound from your Mac or your microphone.", bundle: bundle)
        case .systemAudio:
            String(localized: "No sound from your Mac — check that audio is playing.", bundle: bundle)
        }
    }
}

/// The Stage's one line for what it doesn't otherwise show: why its take stopped by itself while it finishes, else for a few seconds what the take turned away.
struct StageNoticeLine: View {
    let take: RecordingSession
    var shownFor: Duration = ExportNoticeStrip.dismissAfter
    var clock: any Clock<Duration> = ContinuousClock()
    @Environment(AppModel.self) private var model
    /// A notice with buttons outlasts its seconds here, waiting for the page after the Stage.
    @State private var spent: ExportNotice.ID?

    enum Shown: Equatable {
        case stopReason(String)
        case notice(ExportNotice)
    }

    nonisolated static func shown(for take: RecordingSession, stopReason: String?, notice: ExportNotice?) -> Shown? {
        if let stopReason, take.state == .finishing || take.isTranscribing { return .stopReason(stopReason) }
        // One about this take, like the Mac audio stopping, the facts' warning line and the lanes already say.
        guard let notice, notice.whileTakeRuns, notice.takeID != take.takeID else { return nil }
        return .notice(notice)
    }

    var body: some View {
        switch Self.shown(for: take, stopReason: model.takeStopReason, notice: model.exportNotice) {
        case .stopReason(let reason):
            line(reason, tone: .failure)
        case .notice(let notice) where notice.id != spent:
            line(notice.message, tone: notice.tone)
                .task(id: notice.id) { await expire(notice) }
        default:
            EmptyView()
        }
    }

    private func line(_ text: String, tone: ExportNotice.Tone) -> some View {
        Label(text, systemImage: ExportNoticeStrip.iconName(for: tone))
            .font(DS.Font.secondary)
            .foregroundStyle(tone == .failure ? DS.Color.dangerText : DS.Color.secondaryText)
            .lineLimit(1)
            .accessibilityElement(children: .combine)
            .axLeaf("Stage.Notice")
    }

    private func expire(_ notice: ExportNotice) async {
        try? await clock.sleep(for: shownFor, tolerance: nil)
        guard !Task.isCancelled else { return }
        if notice.autoDismisses, model.exportNotice?.id == notice.id {
            model.dismissExportNotice()
        } else {
            spent = notice.id
        }
    }
}

/// Its own view, so the engine's stage changes and the countdown redraw this line alone.
struct StageTranscribingStatus: View {
    let progress: Double?
    /// Off while the Stage is out of sight, so the countdown stops ticking.
    let ticks: Bool
    @Environment(AppModel.self) private var model
    @State private var eta = ETACalculator.decoding
    @State private var finish: Date?
    @State private var epoch = Date()

    var body: some View {
        Group {
            if ticks, let finish {
                TimelineView(.periodic(from: epoch, by: 1)) { context in
                    line(remaining: finish.timeIntervalSince(context.date))
                }
            } else {
                line(remaining: finish?.timeIntervalSinceNow)
            }
        }
        .onChange(of: progress, initial: true) { _, value in
            guard let value else {
                eta.reset()
                finish = nil
                return
            }
            eta.observe(progress: model.takeEtaFraction ?? value)
            finish = eta.projectedFinish()
        }
        .onChange(of: model.takeTranscribeStage) { _, stage in
            guard stage == .checkingSignOffs || stage == .checkingLanguages else { return }
            eta = ETACalculator()
            finish = nil
        }
    }

    @ViewBuilder
    private func line(remaining: TimeInterval?) -> some View {
        if model.takeTranscribeStage == .detectingSpeakers, let speakers = model.modelDownload.speakers.forFiles {
            HStack(spacing: DS.Spacing.small) {
                let percent = speakers.state == .running ? " · " + AppFormat.percent(speakers.fraction) : ""
                Text(verbatim: DownloadText.speakerStep(speakers) + percent)
                    .monospacedDigit()
                DownloadAnywayButton(download: speakers, lane: model.modelDownload.lane)
            }
        } else {
            Text(verbatim: StageFacts.transcribingLine(
                stage: model.takeTranscribeStage, progress: progress, remaining: remaining, preparing: model.takePreparingFraction
            ))
                .monospacedDigit()
        }
    }
}

/// The input a take listens on: a mic take's, or a meeting's own microphone after its Mac audio. During a count-in it picks the saved microphone; once the take captures, it moves the take's microphone for this take only.
struct StageDeviceMenu: View {
    let take: RecordingSession
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if take.source == .microphone {
                menu(name: deviceName)
            } else if model.takeHasMicrophone {
                HStack(spacing: DS.Spacing.snug) {
                    source
                    Text(verbatim: "·")
                        .foregroundStyle(DS.Color.secondaryText.opacity(0.7))
                        .accessibilityHidden(true)
                    menu(name: model.takeMicDevice ?? String(localized: "Microphone"))
                }
            } else {
                source
            }
        }
        .fixedSize()
    }

    private func menu(name: String) -> some View {
        Menu {
            Picker("Input device", selection: Binding(get: { checkedRow }, set: { pick($0) })) {
                ForEach(Self.rows(devices)) { row in
                    Text(verbatim: row.name).tag(String?.some(row.id))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(!Self.canChoose(countingIn: take.isCountingIn, canSwitch: model.takeCanSwitchMicrophone))
        } label: {
            StageMenuLabel(name: name)
        }
        .stageMenu()
        .help(Self.help(canChoose: take.isCountingIn || model.takeCanSwitchMicrophone, switchingTo: switchTarget))
        .accessibilityLabel("Input device")
        .accessibilityValue(Text(verbatim: name))
        .axLeaf("Stage.Menu.Device")
        .tip(.takeMicrophone, when: !take.isCountingIn && model.takeCanSwitchMicrophone, used: model.takeMicSwitch != nil, arrowEdge: .bottom)
        .task(id: take.takeID) {
            while !Task.isCancelled {
                model.refreshTakeInputDevices()
                try? await Task.sleep(for: AppModel.takeInputsRead)
            }
        }
    }

    private var devices: [AudioInputDevice] { model.takeInputDevices }

    private var switchTarget: String? {
        model.takeMicSwitch.flatMap { $0.takeID == take.takeID ? $0.target : nil }
    }

    private func pick(_ uid: String?) {
        guard let uid, uid != checkedRow else { return }
        model.chooseTakeInput(uid, name: name(of: uid))
    }

    /// The saved microphone during a count-in; afterwards the take's own, once its capture can move.
    nonisolated static func canChoose(countingIn: Bool, canSwitch: Bool) -> Bool {
        countingIn || canSwitch
    }

    /// A row of the menu; System Default's id is the empty saved choice.
    struct Row: Identifiable, Equatable {
        let id: String
        let name: String
    }

    /// System Default first, as Settings and the menu bar list it, then the Mac's inputs.
    nonisolated static func rows(_ devices: [AudioInputDevice], bundle: Bundle = .main) -> [Row] {
        [Row(id: "", name: String(localized: "System Default", bundle: bundle))] + devices.map { Row(id: $0.uid, name: $0.name) }
    }

    /// The row the menu checks: during a count-in the saved microphone, System Default when it is that or is gone; after, the input the take listens on.
    nonisolated static func checkedRow(countingIn: Bool, takeDevice: String?, savedUID: String, devices: [AudioInputDevice]) -> String? {
        guard countingIn else {
            return checkedUID(takeDevice: takeDevice, preferredUID: savedUID.isEmpty ? nil : savedUID, devices: devices)
        }
        return devices.contains { $0.uid == savedUID } ? savedUID : ""
    }

    /// `canChoose` is false while the take can't move its microphone: it is still starting, finishing, or a switch to
    /// `switchingTo` is under way, which the help names instead.
    nonisolated static func help(canChoose: Bool, switchingTo target: String? = nil, bundle: Bundle = .main) -> String {
        if let target { return AppModel.micSwitchingMessage(target, bundle: bundle) }
        return canChoose
            ? String(localized: "Choose the microphone Parola records from", bundle: bundle)
            : String(localized: "Stop the recording to change the microphone", bundle: bundle)
    }

    private var checkedRow: String? {
        Self.checkedRow(
            countingIn: take.isCountingIn, takeDevice: model.takeMicDeviceName, savedUID: model.checkedInputUID(among: devices), devices: devices
        )
    }

    private var source: some View {
        Text(verbatim: take.source.meterLabel)
            .lineLimit(1)
    }

    private func name(of uid: String) -> String? {
        devices.first { $0.uid == uid }?.name
    }

    /// Before the take names its input, the one it will open.
    private var deviceName: String {
        take.device ?? devices.first { $0.uid == checkedUID }?.name ?? String(localized: "Microphone")
    }

    private var checkedUID: String {
        Self.checkedUID(takeDevice: take.device, preferredUID: model.checkedInputUID(among: devices), devices: devices) ?? ""
    }

    /// The input the take listens on: picked the way the take picked it, the chosen device or else the default, and held to the name the take recorded.
    nonisolated static func checkedUID(takeDevice: String?, preferredUID: String?, devices: [AudioInputDevice]) -> String? {
        let picked = devices.first { $0.uid == preferredUID } ?? devices.first(where: \.isDefault)
        guard let takeDevice else { return picked?.uid }
        if let picked, picked.name == takeDevice { return picked.uid }
        return devices.first { $0.name == takeDevice }?.uid
    }
}

/// The row's category menu tells the toolbar so when the row is too narrow to hold it.
private struct CategoryInToolbarKey: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}

/// "⚑ 3": how many markers the take holds, then the newest one's label while it has one.
struct StageMarkerCount: View {
    let count: Int
    var newestLabel: String?

    var body: some View {
        HStack(spacing: DS.Spacing.hair) {
            Image(systemName: "flag.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(DS.Color.accentInk)
            Text(verbatim: String(count))
                .monospacedDigit()
            if let newestLabel {
                Text(verbatim: "· " + newestLabel)
                    .lineLimit(1)
            }
        }
        .transition(.opacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(Self.spoken(count)))
        .accessibilityValue(newestLabel.map { Text(verbatim: TakeRemote.markerAdded(label: $0)) } ?? Text(verbatim: ""))
        .axLeaf("Stage.Label.Markers")
    }

    static func spoken(_ count: Int) -> LocalizedStringKey {
        "\(count) markers"
    }
}

/// A menu's name in the facts line, with the arrow that says it opens.
private struct StageMenuLabel: View {
    let name: String

    var body: some View {
        HStack(spacing: DS.Spacing.tight) {
            Text(verbatim: name)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}

/// The facts line's menus are plain words, brighter under the pointer.
private struct StageMenuChrome: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .foregroundStyle(hovering && isEnabled ? DS.Color.primaryText : DS.Color.secondaryText)
            .rowStateAnimation(hovering)
            .onHover { hovering = $0 }
    }
}

private extension View {
    func stageMenu() -> some View { modifier(StageMenuChrome()) }
}

/// The take's category, Transcription or Meeting, as a menu after the device; it is the user's to change until Stop.
struct StageCategoryMenu: View {
    let take: RecordingSession
    @Environment(AppModel.self) private var model

    var body: some View {
        Menu {
            Picker("Category", selection: Binding(
                get: { take.category },
                set: { TakeCategoryPicker.choose($0, for: take.takeID, model: model) }
            )) {
                ForEach(TakeCategoryPicker.choices, id: \.self) { category in
                    Text(TakeCategoryPicker.title(for: category)).tag(category)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            StageMenuLabel(name: TakeCategoryPicker.title(for: take.category))
        }
        .stageMenu()
        .fixedSize()
        .help("Choose the category this recording is saved to")
        .accessibilityLabel("Category")
        .accessibilityValue(Text(verbatim: TakeCategoryPicker.title(for: take.category)))
        .axLeaf("Stage.Picker.Category")
    }
}
