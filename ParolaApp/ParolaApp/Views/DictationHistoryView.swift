import AppKit
import ParolaCore
import ParolaDictation
import SwiftUI

struct DictationHistoryGroup: Identifiable, Equatable, Sendable {
    let id: Date
    let title: String
    let records: [DictationRecord]
}

enum DictationHistoryRows {
    nonisolated static func matches(_ record: DictationRecord, query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        return [record.finalText, record.rawText, record.edit?.original ?? "", record.appName ?? "", record.host ?? ""].contains {
            $0.range(of: needle, options: options) != nil
        }
    }

    nonisolated static func groups(
        of records: [DictationRecord], matching query: String, now: Date, calendar: Calendar, locale: Locale
    ) -> [DictationHistoryGroup] {
        let edges = LibraryDateGroups.Edges(now: now, calendar: calendar)
        var groups: [DictationHistoryGroup] = []
        var day: Date?
        var rows: [DictationRecord] = []
        func flush() {
            guard let day, !rows.isEmpty else { return }
            groups.append(DictationHistoryGroup(
                id: day, title: dayTitle(day, edges: edges, calendar: calendar, locale: locale), records: rows
            ))
        }
        for record in records where matches(record, query: query) {
            let start = calendar.startOfDay(for: record.date)
            if start != day {
                flush()
                day = start
                rows = []
            }
            rows.append(record)
        }
        flush()
        return groups
    }

    private nonisolated static func dayTitle(_ day: Date, edges: LibraryDateGroups.Edges, calendar: Calendar, locale: Locale) -> String {
        switch edges.bucket(for: day) {
        case .today: return LibraryDateGroups.title(for: .today, now: edges.now, calendar: calendar, locale: locale)
        case .yesterday: return LibraryDateGroups.title(for: .yesterday, now: edges.now, calendar: calendar, locale: locale)
        default:
            let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: edges.now)
            let style: Date.FormatStyle = sameYear
                ? .dateTime.weekday(.wide).day().month(.wide)
                : .dateTime.weekday(.wide).day().month(.wide).year()
            return day.formatted(LibraryRowFormat.style(style, calendar: calendar, locale: locale))
        }
    }
}

extension DictationHistoryRetention {
    var span: String? {
        switch self {
        case .oneDay: String(localized: "1 day")
        case .sevenDays: String(localized: "7 days")
        case .thirtyDays: String(localized: "30 days")
        case .forever: nil
        }
    }

    var pickerTitle: String {
        switch self {
        case .oneDay: String(localized: "1 Day")
        case .sevenDays: String(localized: "7 Days")
        case .thirtyDays: String(localized: "30 Days")
        case .forever: String(localized: "Forever")
        }
    }
}

extension DictationCleanupFailure {
    /// One line for the HUD and the History row: why the text was left as spoken.
    func note(bundle: Bundle = .main) -> String {
        switch self {
        case .timedOut: String(localized: "Not cleaned up: it took too long", bundle: bundle)
        case .modelUnavailable: String(localized: "Not cleaned up: the on-device model isn't available right now", bundle: bundle)
        case .fallbackUnavailable:
            String(localized: "Not cleaned up: your AI service can't be used now, and the on-device model isn't available", bundle: bundle)
        case .modelStopped: String(localized: "Not cleaned up: the on-device model couldn't finish", bundle: bundle)
        case .serviceFailed(let service?): String(localized: "Not cleaned up: \(service) refused or didn't answer", bundle: bundle)
        case .serviceFailed(nil): String(localized: "Not cleaned up: the AI service refused or didn't answer", bundle: bundle)
        case .emptyReply: String(localized: "Not cleaned up: the reply was empty", bundle: bundle)
        case .snippetNotKept: String(localized: "Not cleaned up: the reply didn't keep a snippet", bundle: bundle)
        case .factsNotKept: String(localized: "Not cleaned up: the reply changed what you said", bundle: bundle)
        case .replyCutOff: String(localized: "Not cleaned up: the reply was cut off", bundle: bundle)
        case .notTranslated(let reason): reason.note(bundle: bundle)
        case .unknown: String(localized: "Not cleaned up", bundle: bundle)
        }
    }
}

extension DictationTranslationFailure {
    /// One line for the HUD and the History row: why the words went in as spoken and not in the other language.
    func note(bundle: Bundle = .main) -> String {
        switch self {
        case .languagesMissing(let source, let target):
            String(localized: "Not translated: \(Self.name(source, target)) isn't on this Mac. Download it in Settings ▸ Shortcuts.", bundle: bundle)
        case .unsupported(let source, let target):
            String(localized: "Not translated: this Mac can't translate \(Self.name(source, target))", bundle: bundle)
        case .timedOut: String(localized: "Not translated: it took too long", bundle: bundle)
        case .incomplete: String(localized: "Not translated: the translation didn't finish", bundle: bundle)
        case .numbersNotKept: String(localized: "Not translated: the translation changed a number", bundle: bundle)
        case .replyCutOff: String(localized: "Not translated: the reply was cut off", bundle: bundle)
        case .serviceFailed(let service?): String(localized: "Not translated: \(service) refused or didn't answer", bundle: bundle)
        case .serviceFailed(nil): String(localized: "Not translated: the AI service refused or didn't answer", bundle: bundle)
        }
    }

    private static func name(_ source: String, _ target: String) -> String {
        AppModel.pairName(AutoTranslationQueue.Pair(source: source, target: target))
    }
}

extension DictationOutcome {
    var chipTitle: String? {
        switch self {
        case .onClipboard: String(localized: "On Clipboard")
        case .notInserted: String(localized: "Not Inserted")
        case .inserted, .empty: nil
        }
    }

    @MainActor var chipTokens: (fill: Color, text: Color)? {
        switch self {
        case .onClipboard: DS.Color.neutralChip
        case .notInserted: DS.Color.warningChip
        case .inserted, .empty: nil
        }
    }
}

struct DictationsPagePicker: View {
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        if let model {
            picker(model)
        }
    }

    // Drawn in SwiftUI: with an accessibility client attached, a system segmented control in this header hung the app when the page went away.
    private func picker(_ model: AppModel) -> some View {
        HStack(spacing: 1) {
            segment("History", page: .history, model: model)
            segment("Saved", page: .saved, model: model)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DS.Palette.pillFill))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Dictations")
        .axLeaf("Picker.DictationsPage")
    }

    private func segment(_ title: LocalizedStringKey, page: DictationsPage, model: AppModel) -> some View {
        let selected = model.dictationsPage == page
        return Button { model.dictationsPage = page } label: {
            Text(title)
                .font(DS.Font.secondary)
                .foregroundStyle(selected ? DS.Color.primaryText : DS.Color.secondaryText)
                .padding(.horizontal, 10)
                .frame(height: 18)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(DS.Palette.page)
                            .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(QuietButtonStyle(reach: .zero, isChosen: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The Dictations section's History page: every dictation kept on this Mac, newest first, grouped by day.
struct DictationHistoryPage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var groups: [DictationHistoryGroup] = []
    @State private var keptCount = 0
    @State private var titleInToolbar = false
    @State private var confirmingClear = false
    @State private var now = Date()

    private static let titleScrollThreshold: CGFloat = 56

    private var history: DictationHistoryModel { model.dictationHistory }
    private var query: String { model.dictationHistoryQuery }

    private struct RefreshKey: Equatable {
        var revision: Int
        var query: String
        var now: Date
        var on: Bool
    }

    private var refreshKey: RefreshKey {
        RefreshKey(revision: history.revision, query: query, now: now, on: model.dictationHistoryIsOn)
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(DS.Palette.page)
            .task(id: refreshKey) { await refresh() }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    CompactPageTitle(
                        title: String(localized: "Dictations"), count: keptCount, isShown: $titleInToolbar, hidden: false
                    )
                }
                .sharedBackgroundVisibility(.hidden)
            }
            .confirmationDialog("Clear dictation history?", isPresented: $confirmingClear) {
                Button("Clear History", role: .destructive) { model.clearDictationHistory() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The \(keptCount) dictations on this Mac and their recordings are deleted. This can't be undone.")
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in now = Date() }
            .onDisappear { model.stopDictationAudio() }
            .axBranch("DictationHistory")
    }

    @ViewBuilder
    private var content: some View {
        if !model.dictationHistoryIsOn {
            pageWithMessage { offState }
        } else if keptCount == 0, model.libraryCounts.count(of: .dictation) > 0 {
            pageWithMessage { nothingRecentState }
        } else if keptCount == 0 {
            pageWithMessage { emptyState }
        } else if groups.isEmpty {
            pageWithMessage {
                NoResultsView(systemImage: "magnifyingglass") { model.dictationHistoryQuery = "" }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            list
        }
    }

    private var subtitle: String? {
        guard model.dictationHistoryIsOn, keptCount > 0 else { return nil }
        if history.hasUnsavedRecords {
            return String(localized: "Parola couldn't save some of these dictations to disk, so they'll be gone when it quits.")
        }
        guard let span = model.settings.dictationHistoryRetention.span else {
            return String(localized: "Kept on this Mac · \(keptCount) dictations")
        }
        return String(localized: "Kept on this Mac for \(span) · \(keptCount) dictations")
    }

    private var header: some View {
        PageHeader(title: "Dictations", subtitle: subtitle) {
            DictationsPagePicker()
        } trailing: {
            DictationsMoreMenu(clear: model.dictationHistoryIsOn && keptCount > 0 ? { confirmingClear = true } : nil)
        }
    }

    private func pageWithMessage<Message: View>(@ViewBuilder _ message: () -> Message) -> some View {
        VStack(spacing: 0) {
            header
                .readingColumnMargins()
                .padding(.top, DS.Layout.pageHeaderTop)
            message()
        }
    }

    private var offState: some View {
        EmptyStateView(
            systemImage: "clock.arrow.circlepath",
            title: "Dictation History Is Off",
            message: "Turn on “Keep dictation history” in Dictation settings to find a dictation again."
        ) {
            Button { model.openSettings(route: .dictation) } label: {
                Label("Dictation Settings", systemImage: "gearshape")
            }
            .buttonStyle(DSPillButtonStyle(kind: .primary))
            .axLeaf("Button.DictationSettings")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var nothingRecentState: some View {
        EmptyStateView(
            systemImage: "clock.arrow.circlepath",
            title: nothingRecentTitle,
            message: "The dictations you saved to the library are under Saved."
        ) {
            Button { model.dictationsPage = .saved } label: {
                Label("Show Saved", systemImage: "tray.full")
            }
            .buttonStyle(DSPillButtonStyle(kind: .primary))
            .axLeaf("Button.ShowSaved")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var nothingRecentTitle: LocalizedStringKey {
        switch model.settings.dictationHistoryRetention {
        case .oneDay: "Nothing Dictated in the Last Day"
        case .sevenDays: "Nothing Dictated in the Last 7 Days"
        case .thirtyDays: "Nothing Dictated in the Last 30 Days"
        case .forever: "No Dictations in History"
        }
    }

    /// The key as it is set, once dictation is on and there is one to press.
    private var howToDictate: LocalizedStringKey {
        let settings = model.settings
        guard settings.dictationEnabled else { return "Speak, and Parola types it in the app you're using." }
        let key = HotkeyDisplay.description(keyCode: settings.dictationKeyCode, modifiers: settings.dictationModifierFlags)
        return settings.dictationMode == .toggle
            ? "Press \(key) in any app and speak. Press it again, and the text goes in where you're typing."
            : "Hold \(key) in any app and speak. Let go, and the text goes in where you're typing."
    }

    private var emptyState: some View {
        let actions = LibraryListContent.emptyActions(for: .dictation, features: model.features)
        return EmptyStateView(
            systemImage: "keyboard",
            title: "No Dictations Yet",
            message: howToDictate,
            note: model.settings.dictationHistoryRetention == .forever
                ? "Dictations you make anywhere on this Mac appear here."
                : "Dictations you make anywhere on this Mac appear here for \(model.settings.dictationHistoryRetention.span ?? "")."
        ) {
            ForEach(Array(actions.enumerated()), id: \.offset) { index, action in
                Button {
                    switch action {
                    case .startDictation: model.startDictationFromIntent()
                    default: model.openSettings(route: .dictation)
                    }
                } label: {
                    Label(action.title, systemImage: action.systemImage)
                }
                .buttonStyle(DSPillButtonStyle(kind: index == 0 ? .primary : .secondary))
                .axLeaf(action.axLeaf)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        @Bindable var model = model
        let selection = model.dictationHistorySelection
        return ScrollViewReader { proxy in
            List(selection: $model.dictationHistorySelection) {
                header
                    .pageHeaderInListRow()
                    .padding(.top, DS.Layout.pageHeaderTopInList)
                    .listRowInsets(EdgeInsets(top: 0, leading: DS.Spacing.small, bottom: 0, trailing: DS.Spacing.small))
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                ForEach(groups) { group in
                    SectionCaption(Text(verbatim: group.title))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, DS.Spacing.large)
                        .listRowInsets(EdgeInsets(top: 0, leading: DS.Spacing.small, bottom: 0, trailing: DS.Spacing.small))
                        .listRowSeparator(.hidden)
                        .selectionDisabled()
                    ForEach(group.records) { record in
                        row(record, selection: selection, endsGroup: record.id == group.records.last?.id)
                            .id(record.id)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .readingColumn()
            .headerBandSource()
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > Self.titleScrollThreshold
            } action: { _, scrolledAway in
                titleInToolbar = scrolledAway
            }
            .tint(DS.Color.accentFill)
            .onDeleteCommand { model.deleteDictations(Set(visibleOrder(of: model.dictationHistorySelection))) }
            .onCommand(#selector(NSText.copy(_:))) { model.copyDictations(visibleOrder(of: model.dictationHistorySelection)) }
            .animation(reduceMotion ? nil : DS.Motion.listRows, value: groups.flatMap(\.records).map(\.id))
            .onAppear { reveal(selection.first, with: proxy) }
            .onChange(of: model.dictationHistorySelection) { _, new in reveal(new.first, with: proxy) }
        }
    }

    private func reveal(_ id: UUID?, with proxy: ScrollViewProxy) {
        guard let id else { return }
        proxy.scrollTo(id)
    }

    private func visibleOrder(of ids: Set<UUID>) -> [UUID] {
        groups.flatMap(\.records).map(\.id).filter(ids.contains)
    }

    private func row(_ record: DictationRecord, selection: Set<UUID>, endsGroup: Bool) -> some View {
        DictationHistoryRow(
            record: record,
            isSelected: selection.contains(record.id),
            isExpanded: selection == [record.id],
            endsGroup: endsGroup,
            hasAudio: history.hasAudio(record),
            isTranscribing: history.transcribing.contains(record.id),
            notice: history.notices[record.id],
            styleName: record.styleID.flatMap { model.dictationPrompt(id: $0) == nil ? nil : model.dictationStyleName(id: $0) },
            isPlayingAudio: model.dictationAudio.playingID == record.id,
            canInsert: model.canInsertAgain(record),
            now: now,
            transcribeModels: history.hasAudio(record) ? transcribeModels(for: record) : [],
            actions: DictationHistoryRowActions(
                copy: { model.copyDictations([record.id]) },
                copyOriginal: { model.copyDictations([record.id], original: true) },
                insertAgain: { Task { await model.insertDictationAgain(record.id) } },
                transcribeAgain: { Task { await model.transcribeDictationAgain(record.id) } },
                transcribeWith: { id in Task { await model.transcribeDictationAgain(record.id, model: id) } },
                cleanUpAgain: { Task { await model.cleanUpDictationAgain(record.id) } },
                saveToLibrary: { Task { await model.saveDictationToLibrary(record.id) } },
                showInLibrary: { model.showDictationInLibrary(record) },
                playAudio: { Task { await model.toggleDictationAudio(record.id) } },
                exportAudio: { Task { await model.exportDictationAudio(record.id) } },
                delete: { model.deleteDictations(selection.contains(record.id) ? Set(visibleOrder(of: selection)) : [record.id]) }
            )
        )
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
    }

    private func transcribeModels(for record: DictationRecord) -> [ModelVariant] {
        let installed = Set(model.availableModels.filter(\.isInstalled).map(\.name))
        let language = record.language ?? model.dictationBaseLanguage()
        let current = ModelCatalog.dictationModel(
            picked: model.dictationPickedModel, language: language, isInstalled: { installed.contains($0) }
        ).model
        let variants = ModelCatalog.dictationVariants(language: language, isInstalled: { installed.contains($0) })
            .filter { installed.contains($0.id) }
        return variants.filter { $0.id == current } + variants.filter { $0.id != current }
    }

    private func refresh() async {
        guard model.dictationHistoryIsOn else {
            groups = []
            keptCount = 0
            model.stopDictationAudio()
            return
        }
        let kept = history.visibleRecords(now: now)
        let query = query
        let day = now
        let calendar = Calendar.current
        let locale = AppFormat.locale
        keptCount = kept.count
        groups = await Task.detached(priority: .userInitiated) {
            DictationHistoryRows.groups(of: kept, matching: query, now: day, calendar: calendar, locale: locale)
        }.value
        model.stopDictationAudioIfGone(shown: Set(groups.flatMap(\.records).map(\.id)))
    }
}

/// More on the Dictations header, shared by the History and Saved pages.
struct DictationsMoreMenu: View {
    @Environment(AppModel.self) private var model: AppModel?
    var clear: (() -> Void)?

    var body: some View {
        if let clear {
            Menu {
                Group {
                    Button("Clear History…", systemImage: "trash", action: clear)
                        .axLeaf("MenuItem.ClearDictationHistory")
                    Button { model?.openSettings(route: .dictation) } label: {
                        Label("Dictation Settings…", systemImage: "gearshape")
                    }
                    .axLeaf("MenuItem.DictationSettings")
                }
                .menuIcons()
            } label: {
                Text(Image(systemName: "ellipsis"))
            }
            .labelStyle(.titleAndIcon)
            .filterChip(showsChevron: false)
            .help("More")
            .accessibilityLabel("More")
            .axLeaf("Menu.More")
        } else {
            DictationSettingsChip()
        }
    }
}

/// Dictation Settings… as a gear chip, where a More menu would hold nothing else.
struct DictationSettingsChip: View {
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        Button { model?.openSettings(route: .dictation) } label: {
            // Set in a line of text, so the chip is as tall as the others.
            Text(Image(systemName: "gearshape"))
        }
        .buttonStyle(FilterChipStyle(showsChevron: false))
        .fixedSize()
        .help("Dictation Settings…")
        .accessibilityLabel("Dictation Settings…")
        .axLeaf("Button.DictationSettings")
    }
}
