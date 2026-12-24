import SwiftUI
import ParolaCore

/// The column beside the text, in the order you open it for; the reference rows wait closed at the bottom.
struct TranscriptInspector: View {
    @Environment(AppModel.self) private var model
    @State private var facts = TranscriptFacts()
    @State private var factsTask: Task<Void, Never>?
    @AppStorage(SettingKey.inspectorDetailsExpanded.rawValue, store: DefaultsStore.current) private var detailsExpanded = SettingKey.inspectorDetailsExpanded.defaultBool
    @AppStorage(SettingKey.inspectorInsightsExpanded.rawValue, store: DefaultsStore.current) private var insightsExpanded = SettingKey.inspectorInsightsExpanded.defaultBool

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: DS.Spacing.medium) {
                    OverviewSections()
                    if model.transcript != nil {
                        referenceRows
                    }
                }
                .padding(.horizontal, DS.Spacing.regular)
                .padding(.top, DS.Spacing.medium)
                .padding(.bottom, DS.Spacing.large)
            }
            .headerBandSource(isActive: model.transcriptPaneMode == .transcript)
            // The window's hard edge style draws a line under this column's toolbar strip even at rest.
            .scrollEdgeEffectStyle(.soft, for: .top)
            .task(id: model.inspectorReveal) { await reveal(with: proxy) }
        }
        .background(DS.Palette.page)
        .onChange(of: model.transcriptVersion, initial: true) { recomputeFacts() }
        .onDisappear { factsTask?.cancel() }
    }

    private var referenceRows: some View {
        InspectorWell {
            DisclosureGroup(isExpanded: $detailsExpanded) {
                InspectorHairline()
                TranscriptDetails(facts: facts)
            } label: {
                SectionCaption("Details", tint: DS.Color.primaryText)
            }
            .disclosureGroupStyle(InspectorDisclosureStyle(leaf: "Inspector.Disclosure.Details"))
            if facts.hasInsights {
                DisclosureGroup(isExpanded: $insightsExpanded) {
                    TranscriptInsights(facts: facts)
                        .inspectorDisclosureContent()
                } label: {
                    SectionCaption("Insights", tint: DS.Color.primaryText)
                }
                .disclosureGroupStyle(InspectorDisclosureStyle(leaf: "Inspector.Disclosure.Insights"))
            }
        }
    }

    private func reveal(with proxy: ScrollViewProxy) async {
        guard let section = model.inspectorReveal else { return }
        // A column that has just appeared lays its sections out on the next pass.
        await Task.yield()
        proxy.scrollTo(section, anchor: .top)
        model.inspectorReveal = nil
    }

    private func recomputeFacts() {
        factsTask?.cancel()
        guard let transcript = model.transcript else {
            facts = TranscriptFacts()
            return
        }
        let textVersion = model.transcriptTextVersion
        let version = model.transcriptVersion
        let knownText = facts.textVersion == textVersion ? facts.text : nil
        guard transcript.segments.count > TranscriptDerive.synchronousCap else {
            if let computed = try? TranscriptFacts.derive(transcript: transcript, textVersion: textVersion, knownText: knownText) {
                facts = computed
            }
            model.inspectorOutline = TranscriptOutline.entries(for: transcript, chapters: [])
            return
        }
        factsTask = Task {
            let work = Task.detached(priority: .userInitiated) {
                (
                    try TranscriptFacts.derive(transcript: transcript, textVersion: textVersion, knownText: knownText),
                    TranscriptOutline.entries(for: transcript, chapters: [])
                )
            }
            let computed = try? await withTaskCancellationHandler {
                try await work.value
            } onCancel: {
                work.cancel()
            }
            guard let computed, !Task.isCancelled, model.transcriptVersion == version else { return }
            facts = computed.0
            model.inspectorOutline = computed.1
        }
    }
}

/// The gist, where things are, what to do, who spoke and how it's filed, in that order.
struct OverviewSections: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Show Chapters keeps the section up for this transcript after its request clears, even with nothing to list.
    @State private var chaptersAsked = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.medium) {
            if showsSummary {
                OverviewSummary()
            }
            if showsChapters {
                OverviewChapters()
                    .id(InspectorAnchor.chapters)
                    .transition(.opacity)
            }
            if OverviewActionItems.shows(model) {
                OverviewActionItems()
                    .id(InspectorAnchor.actionItems)
                    .transition(.opacity)
            }
            if model.hasDetectedSpeakers {
                OverviewPeople()
                    .id(InspectorAnchor.people)
            } else if model.offersSpeakerDetection {
                OverviewDetectSpeakers()
                    .id(InspectorAnchor.people)
            }
            LabelsSection()
        }
        .animation(reduceMotion ? nil : DS.Motion.listRows, value: showsChapters)
        .animation(reduceMotion ? nil : DS.Motion.listRows, value: OverviewActionItems.shows(model))
        .onChange(of: model.inspectorReveal, initial: true) { _, reveal in
            if reveal == .chapters { chaptersAsked = true }
        }
        .onChange(of: model.selectedEntryID) { chaptersAsked = false }
    }

    private var showsChapters: Bool {
        chaptersAsked || model.inspectorReveal == .chapters || OverviewChapters.shows(model)
    }

    /// The Summary pane already shows the whole summary, and a transcript with no words has nothing to sum up.
    private var showsSummary: Bool {
        model.features.isEnabled(.ai) && model.transcript != nil && !model.transcriptIsEmpty
            && model.transcriptPaneMode != .summary
    }
}

/// The ⋯ beside a section's caption, named for VoiceOver after the section it acts on.
struct SectionMenu {
    let label: LocalizedStringKey
    let leaf: String
}

/// A caption over a well of rows, with, when there is something to do, a ⋯ menu of the section's own actions on the caption's line.
struct OverviewSection<Content: View, Actions: View>: View {
    private let title: Text
    private let menu: SectionMenu?
    private let content: Content
    private let actions: Actions

    init(title: Text, menu: SectionMenu?, @ViewBuilder content: () -> Content, @ViewBuilder actions: () -> Actions) {
        self.title = title
        self.menu = menu
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            SectionCaption(title, tint: DS.Color.primaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, DS.Spacing.regular)
                // An overlay, so a section with a menu keeps the same caption line as one without.
                .overlay(alignment: .trailing) {
                    if let menu {
                        menuButton(menu)
                    }
                }
            InspectorWell {
                content
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func menuButton(_ menu: SectionMenu) -> some View {
        Menu {
            actions
                .menuIcons()
        } label: {
            Image(systemName: "ellipsis")
                .font(DS.Font.secondary)
        }
        .menuStyle(.button)
        .buttonStyle(GlyphButtonStyle(side: 24))
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text(menu.label))
        .accessibilityLabel(Text(menu.label))
        .axLeaf(menu.leaf)
        .padding(.trailing, DS.Spacing.snug)
    }
}

extension OverviewSection where Actions == EmptyView {
    init(title: Text, @ViewBuilder content: () -> Content) {
        self.init(title: title, menu: nil, content: content, actions: { EmptyView() })
    }
}

struct InspectorSection<Content: View>: View {
    private let titleText: Text
    private let level: SectionCaption.Level
    private let content: Content

    init(title: LocalizedStringKey, level: SectionCaption.Level = .section, @ViewBuilder content: () -> Content) {
        self.titleText = Text(title)
        self.level = level
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.small) {
            SectionCaption(titleText, level: level)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A running AI job beside its Stop, as each section shows one.
struct OverviewProgressRow: View {
    let text: LocalizedStringKey
    let leaf: String
    let stop: () -> Void

    var body: some View {
        HStack(spacing: DS.Spacing.small) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.secondaryText)
            Spacer()
            Button("Stop", action: stop)
                .controlSize(.small)
                .axLeaf(leaf)
        }
        .inspectorRow(vertical: DS.Spacing.hair)
    }
}

/// A reference row in its well: the whole row opens it, lights under the pointer, and carries a quiet chevron at its end.
struct InspectorDisclosureStyle: DisclosureGroupStyle {
    let leaf: String

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            DisclosureRow(configuration: configuration, leaf: leaf)
            if configuration.isExpanded {
                configuration.content
            }
        }
    }

    private struct DisclosureRow: View {
        let configuration: DisclosureGroupStyleConfiguration
        let leaf: String

        @State private var hovering = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            ZStack(alignment: .leading) {
                Button {
                    configuration.isExpanded.toggle()
                } label: {
                    Color.clear
                        .frame(maxWidth: .infinity, minHeight: DS.Layout.inspectorRowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel { _ in configuration.label }
                .accessibilityValue(configuration.isExpanded ? Text("Expanded") : Text("Collapsed"))
                .axLeaf(leaf)
                HStack(spacing: DS.Spacing.small) {
                    configuration.label
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(DS.Font.caption)
                        .foregroundStyle(DS.Color.secondaryText)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, DS.Spacing.regular)
                .allowsHitTesting(false)
            }
            .inspectorRowHover(hovering)
            .onHover { hovering = $0 }
            .rowStateAnimation(hovering)
            .animation(reduceMotion ? nil : DS.Motion.rowState, value: configuration.isExpanded)
        }
    }
}
