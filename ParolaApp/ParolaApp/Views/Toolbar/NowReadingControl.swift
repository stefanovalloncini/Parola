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

    private var stateValue: String {
        guard let item = controller.item else { return "" }
        return Self.spokenState(controller.state, sentence: min(item.unitIndex + 1, item.unitCount), of: item.unitCount)
    }

    static func spokenState(_ state: ReadAloudController.State, sentence: Int, of count: Int) -> String {
        switch state {
        case .preparing: String(localized: "Preparing…")
        case .reading: String(localized: "Playing, sentence \(sentence) of \(count)")
        case .waiting: String(localized: "Waiting for the voice, sentence \(sentence) of \(count)")
        case .paused: String(localized: "Paused, sentence \(sentence) of \(count)")
        case .idle, .failed, .noVoice: ""
        }
    }

    private var transport: some View {
        let transport = model.readingTransport
        let blocked = transport.blockedMessage
        return HStack(spacing: DS.Spacing.small) {
            sourceMenu
            HStack(spacing: DS.Spacing.hair) {
                if !isCompact {
                    stepButton(by: -1, title: "Previous Sentence", symbol: "backward.end.fill", leaf: "Toolbar.Button.ReadingBack")
                }
                Button { Task { await model.toggleReading() } } label: {
                    Label(
                        LocalizedStringKey(transport.toggle == .pause ? "Pause Reading" : "Resume Reading"),
                        systemImage: transport.toggle == .pause ? "pause.fill" : "play.fill"
                    )
                    .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(GlyphButtonStyle(side: Self.targetSide, form: .circle))
                .disabled(!transport.toggleEnabled)
                .help((blocked ?? transport.waitingMessage).map { Text($0) } ?? Text(LocalizedStringKey(transport.toggle == .pause ? "Pause Reading" : "Resume Reading")))
                .axLeaf("Toolbar.Button.ReadingPause")
                if !isCompact {
                    stepButton(by: 1, title: "Skip Sentence", symbol: "forward.end.fill", leaf: "Toolbar.Button.ReadingSkip")
                }
            }
            if !isCompact {
                speedMenu
            }
            Button { Task { await model.stopReading() } } label: {
                Label("Stop Reading", systemImage: "stop.fill")
            }
            .buttonStyle(GlyphButtonStyle(side: Self.targetSide, form: .circle))
            .help("Stop Reading")
            .axLeaf("Toolbar.Button.ReadingStop")
        }
        .labelStyle(.iconOnly)
        .toolbarInk()
        .padding(.horizontal, isCompact ? 0 : DS.Spacing.snug)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now Reading")
        .accessibilityValue(stateValue)
        .axBranch("Toolbar.NowReading")
    }

    static let targetSide: CGFloat = 26

    private func stepButton(by delta: Int, title: LocalizedStringKey, symbol: String, leaf: String) -> some View {
        let transport = model.readingTransport
        return Button { Task { await model.skipReading(by: delta) } } label: {
            Label(title, systemImage: symbol)
        }
        .buttonStyle(GlyphButtonStyle(side: Self.targetSide, form: .circle))
        .disabled(!transport.stepEnabled)
        .help(transport.blockedMessage.map { Text($0) } ?? Text(title))
        .axLeaf(leaf)
    }

    private var minimal: some View {
        let transport = model.readingTransport
        let toggleTitle = LocalizedStringKey(transport.toggle == .pause ? "Pause Reading" : "Resume Reading")
        return ToolbarSplit(
            action: { Task { await model.toggleReading() } },
            title: toggleTitle,
            help: (transport.blockedMessage ?? transport.waitingMessage).map { Text($0) } ?? Text(minimalHelp),
            leaf: "Toolbar.Button.ReadingMinimal",
            menuHelp: "Now Reading options",
            menuLeaf: "Toolbar.Menu.ReadingMinimal"
        ) {
            Image(systemName: transport.toggle == .pause ? "pause.fill" : "play.fill")
                .contentTransition(.symbolEffect(.replace))
        } menu: {
            Group {
                if let waiting = transport.waitingMessage {
                    Button(waiting) {}
                        .disabled(true)
                        .axLeaf("Toolbar.MenuItem.ReadingWaiting")
                    Divider()
                }
                Button { Task { await model.openReading() } } label: { Label("Open", systemImage: "arrow.up.forward.square") }
                    .axLeaf("Toolbar.MenuItem.ReadingOpen")
                if let item = controller.item {
                    Text(item.title)
                    Text(sourceTitle)
                }
                Divider()
                Button { Task { await model.toggleReading() } } label: {
                    Label(toggleTitle, systemImage: transport.toggle == .pause ? "pause" : "play")
                }
                .disabled(!transport.toggleEnabled)
                .axLeaf("Toolbar.MenuItem.ReadingPause")
                Button { Task { await model.skipReading(by: -1) } } label: { Label("Previous Sentence", systemImage: "backward.end") }
                    .disabled(!transport.stepEnabled)
                    .axLeaf("Toolbar.MenuItem.ReadingBack")
                Button { Task { await model.skipReading(by: 1) } } label: { Label("Skip Sentence", systemImage: "forward.end") }
                    .disabled(!transport.stepEnabled)
                    .axLeaf("Toolbar.MenuItem.ReadingSkip")
                Menu { speedItems } label: { Label("Speed", systemImage: "gauge.with.dots.needle.67percent") }
                    .axLeaf("Toolbar.MenuItem.ReadingSpeed")
                Button { Task { await model.stopReading() } } label: { Label("Stop Reading", systemImage: "stop.circle") }
                    .axLeaf("Toolbar.MenuItem.ReadingStop")
                readButtonItems
            }
            .menuIcons()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now Reading")
        .accessibilityValue(stateValue)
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
        let transport = model.readingTransport
        return Menu {
            Group {
                Button { Task { await model.openReading() } } label: { Label("Open", systemImage: "arrow.up.forward.square") }
                    .axLeaf("Toolbar.MenuItem.ReadingOpen")
                if let item = controller.item {
                    Text(item.title)
                    Text(sourceTitle)
                }
                if isCompact {
                    Divider()
                    Button { Task { await model.skipReading(by: -1) } } label: { Label("Previous Sentence", systemImage: "backward.end") }
                        .disabled(!transport.stepEnabled)
                        .axLeaf("Toolbar.MenuItem.ReadingBack")
                    Button { Task { await model.skipReading(by: 1) } } label: { Label("Skip Sentence", systemImage: "forward.end") }
                        .disabled(!transport.stepEnabled)
                        .axLeaf("Toolbar.MenuItem.ReadingSkip")
                    Menu { speedItems } label: { Label("Speed", systemImage: "gauge.with.dots.needle.67percent") }
                        .axLeaf("Toolbar.MenuItem.ReadingSpeed")
                }
                readButtonItems
            }
            .menuIcons()
        } label: {
            if isCompact {
                Image(systemName: DS.Symbol.readAloudActive)
            } else {
                Label(sourceTitle, systemImage: DS.Symbol.readAloudActive)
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
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Reading speed")
        .accessibilityLabel("Reading speed")
        .accessibilityValue(Self.speedLabel(controller.speed))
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
                Group {
                    Text(line)
                    Button { Task { await model.retryReading() } } label: { Label("Try Again", systemImage: "arrow.clockwise") }
                        .disabled(blocked)
                        .axLeaf("Toolbar.MenuItem.ReadingTryAgain")
                    if controller.canUseBuiltInVoice {
                        Button { Task { await model.retryReadingWithBuiltInVoice() } } label: { Label("Use Built-in Voice", systemImage: DS.Symbol.voice) }
                            .disabled(blocked)
                            .axLeaf("Toolbar.MenuItem.ReadingBuiltIn")
                    }
                    Button { Task { await model.stopReading() } } label: { Label("Stop Reading", systemImage: "stop.circle") }
                        .axLeaf("Toolbar.MenuItem.ReadingStop")
                }
                .menuIcons()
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
