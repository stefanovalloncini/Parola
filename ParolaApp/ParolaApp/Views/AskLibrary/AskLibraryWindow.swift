import SwiftUI
import ParolaCore

/// Questions across many recordings, on a page drawn like Chat's: the conversation, then the field with the question's scope in it.
struct AskLibraryWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.transcriptTextStep) private var textStep
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var pendingService: AIServiceConfig?
    @State private var confirmingClear = false
    @State private var focusAction = FocusChatComposerAction()
    @FocusState private var fieldFocused: Bool

    private var ask: AskLibraryModel { model.askLibrary }
    private var unavailableReason: String? { model.libraryQuestionsUnavailableReason }
    private var fieldHasKeyboard: Bool { fieldFocused && controlActiveState == .key }

    var body: some View {
        VStack(spacing: 0) {
            if ask.turns.isEmpty {
                start
            } else {
                AskLibraryConversation(ask: ask)
                if let unavailableReason {
                    VStack(alignment: .leading, spacing: DS.Spacing.small) {
                        Text(verbatim: unavailableReason)
                            .fixedSize(horizontal: false, vertical: true)
                        wayToAModel
                    }
                    .font(DS.Font.secondary)
                    .foregroundStyle(DS.Color.secondaryText)
                    .readingColumnFrame(textStep)
                    .padding(.top, DS.Spacing.small)
                }
            }
            composer
            if unavailableReason == nil { modelLine }
        }
        .frame(minWidth: 520, minHeight: 420)
        .background(DS.Palette.page)
        .headerBand()
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar { toolbar }
        .task { model.refreshAIAvailability() }
        .onAppear {
            ask.refreshSuggestions()
            fieldFocused = true
        }
        .onChange(of: model.libraryVersion) { _, _ in ask.refreshSuggestions() }
        .onChange(of: model.libraryFolders) { _, _ in ask.refreshSuggestions() }
        .onChange(of: model.peopleController.people) { _, _ in ask.refreshSuggestions() }
        .onChange(of: fieldHasKeyboard, initial: true) { _, has in ask.composerHasKeyboard = has }
        .onDisappear { ask.composerHasKeyboard = false }
        .focusedSceneValue(\.focusChatComposer, focusAction)
        .onChange(of: focusAction.requests) { _, _ in fieldFocused = true }
        .sheet(item: $pendingService) { service in
            RemoteAIAcknowledgementSheet(
                serviceName: service.name,
                onAccept: {
                    model.acknowledgeRemoteAI()
                    model.setLanguageModel(service.choice, for: .libraryQuestions)
                    pendingService = nil
                },
                onCancel: { pendingService = nil }
            )
        }
        .axBranch("AskLibrary")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // Holds the toolbar's height, so Clear doesn't move the page when it comes and goes.
        ToolbarItem(placement: .principal) {
            Color.clear
                .frame(width: 1, height: 1)
                .accessibilityHidden(true)
        }
        .sharedBackgroundVisibility(.hidden)
        if !ask.turns.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                Button(role: .destructive) { confirmingClear = true } label: {
                    Label("Clear conversation", systemImage: "trash")
                }
                .help("Clear conversation")
                .axLeaf("Button.Clear")
                .confirmationDialog("Clear this conversation?", isPresented: $confirmingClear) {
                    Button("Clear Conversation", role: .destructive) { ask.clear() }
                        .axLeaf("Button.ConfirmClear")
                } message: {
                    Text("The messages can't be brought back.")
                }
            }
        }
    }

    // MARK: - Before the first question

    private var start: some View {
        OpticalCentre {
            VStack(spacing: DS.Spacing.medium) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(DS.Color.secondaryText)
                    .accessibilityHidden(true)
                if model.libraryLoaded, ask.suggestions.isEmpty {
                    if model.libraryEntries.isEmpty {
                        heading("No recordings yet", Text("Record something or open a file. Then ask about it here."))
                    } else {
                        heading("Nothing to ask about yet", Text("None of your recordings has a transcript with words. Transcribe one or open a file."))
                    }
                    Button("Open Files…") { model.presentOpenPanel() }
                        .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                        .axLeaf("Button.OpenFiles")
                } else {
                    if let unavailableReason {
                        heading("Ask about your recordings", Text(verbatim: unavailableReason))
                        VStack(spacing: DS.Spacing.small) { wayToAModel }
                            .font(DS.Font.secondary)
                            .foregroundStyle(DS.Color.secondaryText)
                    } else {
                        heading("Ask about your recordings", Text("Each answer links to the lines it comes from."))
                        suggestions
                    }
                }
            }
            .padding(.horizontal, DS.Spacing.large)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func heading(_ title: LocalizedStringKey, _ line: Text) -> some View {
        VStack(spacing: DS.Spacing.tight) {
            Text(title)
                .font(DS.Font.heading)
                .foregroundStyle(DS.Color.primaryText)
                .accessibilityAddTraits(.isHeader)
            line
                .font(DS.Font.body)
                .foregroundStyle(DS.Color.secondaryText)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 440)
    }

    /// Gone while the field holds the user's own words, which a click here would replace.
    private var suggestions: some View {
        ViewThatFits(in: .horizontal) {
            suggestionRows.fixedSize(horizontal: true, vertical: false)
            suggestionRows
        }
        .frame(maxWidth: 440)
        .opacity(ask.draftIsTyped ? 0 : 1)
        .disabled(ask.draftIsTyped)
        .accessibilityHidden(true, isEnabled: ask.draftIsTyped)
        .rowStateAnimation(ask.draftIsTyped)
    }

    private var suggestionRows: some View {
        AskSuggestionRows(ask: ask) { fieldFocused = true }
    }

    // MARK: - The field

    private var composer: some View {
        @Bindable var ask = ask
        return ChatComposer(
            input: $ask.draft,
            isReplying: ask.isRunning,
            isSendDisabled: isSendDisabled,
            focused: $fieldFocused,
            onSend: { if !isSendDisabled { ask.ask() } },
            onStop: ask.stop
        ) {
            AskLibraryScopePicker()
            if ask.scope != .all {
                ComposerPromptsMenu(
                    presets: model.promptsOverEntries.map { ChatPreset($0) },
                    isDisabled: ask.isRunning || unavailableReason != nil,
                    onSend: ask.run
                )
            }
        }
    }

    private var isSendDisabled: Bool {
        ChatPane.isSendDisabled(input: ask.draft, isReplying: ask.isRunning) || unavailableReason != nil
    }

    private var modelLine: some View {
        Text(verbatim: modelNote)
            .font(DS.Font.secondary)
            .foregroundStyle(DS.Color.secondaryText)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, DS.Spacing.large)
            .padding(.top, -DS.Spacing.snug)
            .padding(.bottom, DS.Spacing.regular)
            .axLeaf("Label.Model")
    }

    private var modelNote: String {
        let choice = model.resolvedLanguageModelChoice(for: .libraryQuestions)
        guard choice != .onDevice else {
            return String(localized: "Answers come from Apple Intelligence, on this Mac.")
        }
        let name = model.aiService(for: choice)?.name ?? model.languageModelLabel(for: choice)
        guard choice.isRemote else { return String(localized: "Answers come from \(name).") }
        return String(localized: "Answers come from \(name). Passages from the recordings each question reads are sent to it.")
    }

    // MARK: - No model to ask

    /// The service that could answer instead, or the way to AI Settings.
    @ViewBuilder
    private var wayToAModel: some View {
        if let service = model.libraryQuestionsOfferedService {
            Button("Use \(service.name) for Library Questions") { use(service) }
                .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
                .axLeaf("Button.UseService")
            if service.choice.isRemote {
                Text("Passages from the recordings each question reads are sent to \(service.name).")
            } else {
                Text("\(service.name) answers instead of Apple Intelligence.")
            }
        } else {
            OpenAISettingsButton(leaf: "Button.OpenAISettings")
                .buttonStyle(DSPillButtonStyle(kind: .secondary, size: .compact))
        }
    }

    private func use(_ service: AIServiceConfig) {
        guard model.needsRemoteAIAcknowledgement(for: service.choice) else {
            model.setLanguageModel(service.choice, for: .libraryQuestions)
            return
        }
        pendingService = service
    }
}

/// Which recordings the next question reads: the whole library, a folder, a person, recent days, or the ones picked in the list.
struct AskLibraryScopePicker: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let ask = model.askLibrary
        let name = model.askScopeName(ask.scope) ?? ""
        Menu {
            Picker("Recordings", selection: Binding(get: { ask.scope }, set: { ask.setScope($0) })) {
                Text("Whole Library").tag(AskLibraryModel.ScopeChoice.all)
                if case .entries = ask.scope {
                    Text(verbatim: name).tag(ask.scope)
                }
                Divider()
                ForEach(AskLibraryModel.dayRanges, id: \.self) { days in
                    Text("Last \(days) Days").tag(AskLibraryModel.ScopeChoice.lastDays(days))
                }
                let folders = model.libraryFolders.paths()
                if !folders.isEmpty {
                    Divider()
                    ForEach(folders, id: \.folder.id) { folder in
                        Text(verbatim: folder.path).tag(AskLibraryModel.ScopeChoice.folder(folder.folder.id))
                    }
                }
                if !model.peopleController.people.isEmpty {
                    Divider()
                    ForEach(model.peopleController.people) { person in
                        Text(verbatim: person.name).tag(AskLibraryModel.ScopeChoice.person(person.id))
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            WidthCap(width: 150) {
                Text(verbatim: name)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FilterChipStyle(isActive: ask.scope != .all))
        .frame(height: 28)
        .help("Which recordings the question reads")
        .accessibilityLabel("Recordings")
        .accessibilityValue(name)
        .axLeaf("Picker.Scope")
    }
}

/// As wide as its content up to `width`, where `frame(maxWidth:)` would take the whole of it.
private struct WidthCap: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(capped(proposal)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: capped(proposal))
    }

    private func capped(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: min(proposal.width ?? width, width), height: proposal.height)
    }
}

/// The suggested questions; a click puts one in the field.
struct AskSuggestionRows: View {
    let ask: AskLibraryModel
    let onPick: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.hair) {
            ForEach(Array(ask.suggestions.enumerated()), id: \.element.id) { index, suggestion in
                Button {
                    ask.pick(suggestion)
                    onPick()
                } label: {
                    HStack(spacing: DS.Spacing.small) {
                        Image(systemName: suggestion.symbol)
                            .font(DS.Font.secondary)
                            .foregroundStyle(DS.Color.secondaryText)
                            .frame(width: 20)
                            .accessibilityHidden(true)
                        Text(verbatim: suggestion.question)
                            .font(DS.Font.body)
                            .foregroundStyle(DS.Color.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, DS.Spacing.small)
                    .padding(.vertical, DS.Spacing.snug)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(QuietButtonStyle(reach: .zero))
                .help("Put this question in the field")
                .axLeaf("Button.Suggestion.\(index)")
            }
        }
    }
}
