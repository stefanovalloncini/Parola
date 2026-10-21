import SwiftUI
import ParolaCore

/// What the Now Reading item shows for a reading's state, whether a take runs, and how much room the toolbar has.
enum NowReadingLayout: Equatable {
    case hidden
    case full
    case compact
    case minimal
    case failed

    static func resolve(state: ReadAloudController.State, takeActive: Bool, fit: ToolbarFit) -> NowReadingLayout {
        guard !takeActive else { return .hidden }
        switch state {
        case .idle, .noVoice: return .hidden
        case .preparing, .reading, .waiting, .paused: return fit.readingLayout
        case .failed: return .failed
        }
    }
}

extension AppModel {
    var nowReadingLayout: NowReadingLayout {
        NowReadingLayout.resolve(state: readAloud.state, takeActive: recordingActive, fit: toolbarFit.tier)
    }

    /// The reading is of the entry on screen: its item takes the read button's place, so two speaker controls never sit side by side.
    var readingIsOfShownEntry: Bool {
        guard transcriptToolbarShows, let identity = readAloud.identity else { return false }
        switch nowReadingLayout {
        case .full, .compact, .minimal: return identity.entryID == (selectedEntryID ?? Self.unsavedReadingID)
        case .hidden, .failed: return false
        }
    }

    func openReading() async {
        guard let item = readAloud.item else { return }
        if item.entryID != Self.unsavedReadingID, selectedEntryID != item.entryID || !transcriptIsOnScreen {
            _ = try? await openEntry(item.entryID)
        }
        switch item.source {
        case .summary: setTranscriptPaneMode(.summary)
        case .transcript, .translation:
            setTranscriptPaneMode(.transcript)
            readAloud.requestReveal()
        }
    }
}

/// Source, previous, pause/resume, skip, speed and stop for the reading in progress; a failed one offers Try Again instead.
struct NowReadingControl: View {
    let layout: NowReadingLayout

    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = BodyProbe.hit("NowReadingControl", model)
        switch layout {
        case .hidden:
            EmptyView()
        case .full, .compact:
            transport
        case .minimal:
            minimal
        case .failed:
            failure
        }
    }

    private var controller: ReadAloudController { model.readAloud }
    private var isCompact: Bool { layout == .compact }

    private var sentenceValue: String {
        guard let item = controller.item else { return "" }
        return String(localized: "Sentence \(min(item.unitIndex + 1, item.unitCount)) of \(item.unitCount)")
    }

    private var stateValue: String {
        guard let item = controller.item else { return "" }
        return Self.spokenState(controller.state, sentence: min(item.unitIndex + 1, item.unitCount), of: item.unitCount)
    }

    static func spokenState(_ state: ReadAloudController.State, sentence: Int, of count: Int) -> String {
        switch state {
        case .preparing: String(localized: "Preparing…")
        case .reading: String(localized: "Playing, Sentence \(sentence) of \(count)")
        case .waiting: String(localized: "Waiting for the voice, Sentence \(sentence) of \(count)")
        case .paused: String(localized: "Paused, Sentence \(sentence) of \(count)")
        case .idle, .failed, .noVoice: ""
        }
    }

    private var transport: some View {
        let transport = model.readingTransport
        let blocked = transport.blockedMessage
        return HStack(spacing: isCompact ? DS.Spacing.hair : DS.Spacing.snug) {
            sourceMenu
            Button { Task { await model.skipReading(by: -1) } } label: {
                Label("Previous Sentence", systemImage: "backward.end.fill")
            }
            .disabled(!transport.stepEnabled)
            .help(blocked.map { Text($0) } ?? Text("Previous Sentence"))
            .axLeaf("Toolbar.Button.ReadingBack")
            Button { Task { await model.toggleReading() } } label: {
                Label(
                    LocalizedStringKey(transport.toggle == .pause ? "Pause Reading" : "Resume Reading"),
                    systemImage: transport.toggle == .pause ? "pause.fill" : "play.fill"
                )
            }
            .disabled(!transport.toggleEnabled)
            .help((blocked ?? transport.waitingMessage).map { Text($0) } ?? Text(LocalizedStringKey(transport.toggle == .pause ? "Pause Reading" : "Resume Reading")))
            .axLeaf("Toolbar.Button.ReadingPause")
            Button { Task { await model.skipReading(by: 1) } } label: {
                Label("Skip Sentence", systemImage: "forward.end.fill")
            }
            .disabled(!transport.stepEnabled)
            .help(blocked.map { Text($0) } ?? Text("Skip Sentence"))
            .axLeaf("Toolbar.Button.ReadingSkip")
            if !isCompact {
                speedMenu
            }
            Button { Task { await model.stopReading() } } label: {
                Label("Stop Reading", systemImage: "stop.fill")
            }
            .help("Stop Reading")
            .axLeaf("Toolbar.Button.ReadingStop")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .padding(.horizontal, isCompact ? 0 : DS.Spacing.snug)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now Reading")
        .accessibilityValue(sentenceValue)
        .axBranch("Toolbar.NowReading")
    }

    private var minimal: some View {
        let transport = model.readingTransport
        return Menu {
            if let waiting = transport.waitingMessage {
                Button(waiting) {}
                    .disabled(true)
                    .axLeaf("Toolbar.MenuItem.ReadingWaiting")
                Divider()
            }
            Button("Open") { Task { await model.openReading() } }
                .axLeaf("Toolbar.MenuItem.ReadingOpen")
            if let item = controller.item {
                Text(item.title)
                Text(sourceTitle)
            }
            Divider()
            Button(LocalizedStringKey(transport.toggle == .pause ? "Pause Reading" : "Resume Reading")) {
                Task { await model.toggleReading() }
            }
            .disabled(!transport.toggleEnabled)
            .axLeaf("Toolbar.MenuItem.ReadingPause")
            Button("Previous Sentence") { Task { await model.skipReading(by: -1) } }
                .disabled(!transport.stepEnabled)
                .axLeaf("Toolbar.MenuItem.ReadingBack")
            Button("Skip Sentence") { Task { await model.skipReading(by: 1) } }
                .disabled(!transport.stepEnabled)
                .axLeaf("Toolbar.MenuItem.ReadingSkip")
            Menu("Speed") { speedItems }
                .axLeaf("Toolbar.MenuItem.ReadingSpeed")
            Button("Stop Reading") { Task { await model.stopReading() } }
                .axLeaf("Toolbar.MenuItem.ReadingStop")
            readButtonItems
        } label: {
            Image(systemName: transport.toggle == .pause ? "waveform.circle.fill" : "pause.circle.fill")
                .frame(width: 18)
        } primaryAction: {
            Task { await model.toggleReading() }
        }
        .menuIndicator(.visible)
        .fixedSize()
        .help((transport.blockedMessage ?? transport.waitingMessage).map { Text($0) } ?? Text(minimalHelp))
        .accessibilityLabel("Now Reading")
        .accessibilityValue(stateValue)
        .axLeaf("Toolbar.Menu.ReadingMinimal")
    }

    private var minimalHelp: String {
        let action = String(localized: model.readingTransport.toggle == .pause ? "Pause Reading" : "Resume Reading")
        guard let item = controller.item else { return action }
        return "\(action) · \(item.title) · \(sourceTitle)"
    }

    private var compactHelp: String {
        let show = String(localized: "Show the text being read")
        guard let item = controller.item else { return show }
        return "\(show) · \(item.title) · \(sourceTitle)"
    }

    /// While the shown entry is read this item stands in for the read button, so its voice and start actions live here.
    @ViewBuilder
    private var readButtonItems: some View {
        if model.readingIsOfShownEntry, let kind = model.transcriptPaneMode.readKind {
            Divider()
            ReadAloudMenuItems(kind: kind, forReadingItem: true)
        }
    }

    private var sourceMenu: some View {
        Menu {
            Button("Open") { Task { await model.openReading() } }
                .axLeaf("Toolbar.MenuItem.ReadingOpen")
            if let item = controller.item {
                Text(item.title)
                Text(sourceTitle)
            }
            if isCompact {
                Menu("Speed") { speedItems }
                    .axLeaf("Toolbar.MenuItem.ReadingSpeed")
            }
            readButtonItems
        } label: {
            if isCompact {
                Image(systemName: "speaker.wave.2.fill")
            } else {
                Label(sourceTitle, systemImage: "speaker.wave.2.fill")
                    .labelStyle(.titleAndIcon)
            }
        }
        .menuIndicator(isCompact ? .hidden : .visible)
        .fixedSize()
        .help(isCompact ? Text(compactHelp) : Text("Show the text being read"))
        .accessibilityLabel(sourceTitle)
        .axLeaf("Toolbar.Menu.ReadingSource")
    }

    private var sourceTitle: String {
        controller.identity.map(Self.sourceTitle(of:)) ?? ""
    }

    static func sourceTitle(of identity: ReadAloudController.Identity) -> String {
        let source = ReadAloudController.label(of: identity.source)
        return identity.voiceName.isEmpty ? source : "\(source) · \(identity.voiceName)"
    }

    private var speedMenu: some View {
        Menu {
            speedItems
        } label: {
            Text(verbatim: Self.speedLabel(controller.speed))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Reading speed")
        .axLeaf("Toolbar.Menu.ReadingSpeed")
    }

    @ViewBuilder
    private var speedItems: some View {
        let allowed = controller.allowedSpeeds
        Picker("Speed", selection: Binding(get: { controller.speed }, set: { model.setReadingSpeed($0) })) {
            ForEach(ReadAloudController.speeds, id: \.self) { speed in
                Text(verbatim: Self.speedLabel(speed)).tag(speed).disabled(!allowed.contains(speed))
            }
        }
        .pickerStyle(.inline)
        if allowed.count < ReadAloudController.speeds.count {
            Text("Too fast for this voice")
        }
    }

    static func speedLabel(_ speed: Double, locale: Locale = .current) -> String {
        "\(speed.formatted(.number.precision(.fractionLength(0...2)).locale(locale)))×"
    }

    @ViewBuilder
    private var failure: some View {
        if case .failed(let line) = controller.state {
            let blocked = model.readingBlockedReason != nil
            Menu {
                Text(line)
                Button("Try Again") { Task { await model.retryReading() } }
                    .disabled(blocked)
                    .axLeaf("Toolbar.MenuItem.ReadingTryAgain")
                if controller.canUseBuiltInVoice {
                    Button("Use Built-in Voice") { Task { await model.retryReadingWithBuiltInVoice() } }
                        .disabled(blocked)
                        .axLeaf("Toolbar.MenuItem.ReadingBuiltIn")
                }
                Button("Stop Reading") { Task { await model.stopReading() } }
                    .axLeaf("Toolbar.MenuItem.ReadingStop")
            } label: {
                Image(systemName: "exclamationmark.triangle")
            }
            .fixedSize()
            .help(line)
            .accessibilityLabel(line)
            .axLeaf("Toolbar.Menu.ReadingFailed")
        }
    }
}
