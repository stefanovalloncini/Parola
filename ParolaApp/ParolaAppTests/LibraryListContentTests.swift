import AppKit
import Foundation
import SwiftUI
import Testing
import ParolaCore
@testable import Parola
import ParolaTestSupport

@MainActor
@Suite("Library list content")
struct LibraryListContentTests {
    private static let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    private func entry(
        id: String,
        title: String,
        offset: TimeInterval,
        pinned: Bool = false,
        category: EntryCategory = .transcription,
        labels: [String] = [],
        language: String = "en",
        durationSeconds: Double? = nil
    ) -> LibraryEntry {
        let manifest = ParolaDocument.Manifest(
            createdAt: Self.baseDate.addingTimeInterval(offset),
            originalAudioName: "\(title).m4a",
            title: title,
            modelName: "stub",
            language: language,
            category: category,
            labels: labels,
            pinned: pinned,
            durationSeconds: durationSeconds
        )
        return LibraryEntry(
            id: id,
            bundleURL: URL(fileURLWithPath: "/tmp/LibraryListContentTests/\(id).parola"),
            manifest: manifest
        )
    }

    private func rows(_ entries: [LibraryEntry]) -> [LibraryEntry] {
        LibraryListContent.rows(
            from: entries,
            category: nil,
            labelFilter: nil,
            languageFilter: nil,
            dateRange: .all,
            personFilter: nil
        )
    }

    /// AppModel's init kicks off a library refresh; letting it land keeps it from clobbering the seeded entries.
    private func makeModel() async -> AppModel {
        let model = AppModel(
            skipBootstrap: true,
            defaults: temporaryDefaults(),
            libraryURL: makeTempLibraryURL("listcontent")
        )
        await model.libraryRefreshTask?.value
        return model
    }

    @Test("keeps the order the model sorted the entries into")
    func keepsModelOrder() {
        let sorted = [
            entry(id: "a", title: "Apple", offset: 100),
            entry(id: "b", title: "Banana", offset: 300),
            entry(id: "c", title: "Cherry", offset: 200),
        ]
        #expect(rows(sorted).map(\.id) == ["a", "b", "c"])
    }

    @Test("the Sort menu's order drives the rendered list")
    func sortOrderDrivesList() async {
        let model = await makeModel()
        model.libraryEntries = [
            entry(id: "a", title: "Banana", offset: 100),
            entry(id: "b", title: "apple", offset: 300),
            entry(id: "c", title: "Cherry", offset: 200),
        ]

        model.settings.librarySortOrder = .titleAZ
        #expect(rows(model.libraryEntries).map(\.id) == ["b", "a", "c"])

        model.settings.librarySortOrder = .oldest
        #expect(rows(model.libraryEntries).map(\.id) == ["a", "c", "b"])

        model.settings.librarySortOrder = .newest
        #expect(rows(model.libraryEntries).map(\.id) == ["b", "c", "a"])
    }

    /// The list holds these in state; `body` only reads them, so a row click no longer regroups the library.
    @Test("the groups the list holds follow its sort order and the Group by Date setting")
    func groupsFollowTheSortOrder() {
        let displays = [
            entry(id: "a", title: "Alpha", offset: 0),
            entry(id: "b", title: "Beta", offset: -3 * 86_400),
        ].map { LibraryRowDisplay(entry: $0) }
        func groups(_ sortOrder: LibrarySortOrder, byDate: Bool = true) -> [LibraryDateGroups.Group] {
            LibraryDateGroups.Headers(sortOrder: sortOrder, groupsByDate: byDate, now: Self.baseDate).groups(for: displays)
        }

        #expect(groups(.newest).map { $0.rows.map(\.id) } == [["a"], ["b"]])
        #expect(groups(.newest).map(\.id) == ["today", "week"])
        #expect(groups(.titleAZ).map(\.id) == ["all"])
        #expect(groups(.titleAZ).first?.title == nil)
        #expect(groups(.newest, byDate: false).map(\.id) == ["all"])
        #expect(groups(.newest, byDate: false).first?.rows.map(\.id) == ["a", "b"])
        #expect(LibraryDateGroups.Headers(sortOrder: .newest, groupsByDate: true).groups(for: []).isEmpty)
    }

    /// Rows name their language against the whole library, so a filtered all-Italian page still says so on each row.
    @Test("the usual language is the library's, whatever the page shows or the trash holds")
    func usualLanguageIsTheLibrarys() async {
        let model = await makeModel()
        model.libraryEntries = [
            entry(id: "a", title: "Alpha", offset: 0, language: "en"),
            entry(id: "b", title: "Beta", offset: 10, language: "en"),
            entry(id: "c", title: "Gamma", offset: 20, category: .meeting, language: "it"),
        ]
        model.deletedEntries = (0..<5).map { entry(id: "d\($0)", title: "Deleted \($0)", offset: 30, language: "it") }
        #expect(model.usualLanguage == "EN")

        model.libraryEntries += [
            entry(id: "e", title: "Epsilon", offset: 40, language: "it"),
            entry(id: "f", title: "Zeta", offset: 50, language: "it"),
        ]
        #expect(model.usualLanguage == "IT")
    }

    @Test("Group by Date starts on and is remembered across launches")
    func groupingByDateIsRemembered() async {
        let defaults = temporaryDefaults()
        let model = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("group-by-date"))
        await model.libraryRefreshTask?.value
        #expect(model.settings.libraryGroupsByDate)

        model.settings.libraryGroupsByDate = false
        let relaunched = AppModel(skipBootstrap: true, defaults: defaults, libraryURL: makeTempLibraryURL("group-by-date-2"))
        await relaunched.libraryRefreshTask?.value
        #expect(!relaunched.settings.libraryGroupsByDate)
    }

    /// The list recomputes on `libraryVersion`; that is how the sort menu reaches it without an `onChange` of its own.
    @Test("picking a sort order ticks the library version the list watches")
    func sortOrderTicksTheLibraryVersion() async {
        let model = await makeModel()
        model.libraryEntries = [
            entry(id: "a", title: "Banana", offset: 100),
            entry(id: "b", title: "apple", offset: 300),
        ]

        let before = model.libraryVersion
        model.settings.librarySortOrder = .titleAZ
        #expect(model.libraryVersion > before)

        let afterTitle = model.libraryVersion
        model.settings.librarySortOrder = .oldest
        #expect(model.libraryVersion > afterTitle)
    }

    @Test("pinned entries stay on top without reshuffling the rest")
    func pinnedStayOnTop() async {
        let model = await makeModel()
        model.libraryEntries = [
            entry(id: "a", title: "Banana", offset: 100),
            entry(id: "b", title: "apple", offset: 300, pinned: true),
            entry(id: "c", title: "Cherry", offset: 200),
            entry(id: "d", title: "Date", offset: 400, pinned: true),
        ]

        model.settings.librarySortOrder = .titleAZ
        #expect(rows(model.libraryEntries).map(\.id) == ["b", "d", "a", "c"])
    }

    @Test("filters by category, label, language and date range")
    func filters() {
        let entries = [
            entry(id: "a", title: "Alpha", offset: 100, labels: ["work"]),
            entry(id: "b", title: "Beta", offset: 200, category: .meeting, labels: ["Work"]),
            entry(id: "c", title: "Gamma", offset: 300, language: "it"),
        ]

        let byCategory = LibraryListContent.rows(
            from: entries, category: .meeting, labelFilter: nil, languageFilter: nil, dateRange: .all, personFilter: nil
        )
        #expect(byCategory.map(\.id) == ["b"])

        let byLabel = LibraryListContent.rows(
            from: entries, category: nil, labelFilter: "work", languageFilter: nil, dateRange: .all, personFilter: nil
        )
        #expect(byLabel.map(\.id) == ["a", "b"])

        let byLanguage = LibraryListContent.rows(
            from: entries, category: nil, labelFilter: nil, languageFilter: "IT", dateRange: .all, personFilter: nil
        )
        #expect(byLanguage.map(\.id) == ["c"])

        let byDate = LibraryListContent.rows(
            from: entries, category: nil, labelFilter: nil, languageFilter: nil, dateRange: .today, personFilter: nil
        )
        #expect(byDate.isEmpty)
    }

    @Test("a label's page leaves out a label that only sounds the same, as the sidebar counts them")
    func labelsThatCompareEqualStayApart() {
        let entries = [
            entry(id: "a", title: "Alpha", offset: 100, labels: ["Straße"]),
            entry(id: "b", title: "Beta", offset: 200, labels: ["strasse"]),
        ]
        let rows = LibraryListContent.rows(
            from: entries, category: nil, labelFilter: "Strasse", languageFilter: nil, dateRange: .all, personFilter: nil
        )
        #expect(rows.map(\.id) == ["b"])
    }

    @Test("a browse list waits under the results only where clearing the query would show it")
    func browseListUnderTheResults() {
        #expect(LibraryListContent.showsBrowseList(hasTranscript: false, failed: false))
        #expect(!LibraryListContent.showsBrowseList(hasTranscript: true, failed: false))
        #expect(LibraryListContent.showsBrowseList(hasTranscript: true, failed: true), "a failure draws the Library page over it")
    }

    /// The list now survives sidebar moves, so what a category switch leaves behind is what the user keeps.
    @Test("a category switch narrows the rows and drops the selection that left with them")
    func categorySwitchKeepsOnlyTheSurvivingSelection() {
        let entries = [
            entry(id: "a", title: "Alpha", offset: 100),
            entry(id: "b", title: "Beta", offset: 200, category: .meeting),
            entry(id: "c", title: "Gamma", offset: 300, category: .meeting),
        ]
        func ids(_ category: EntryCategory?) -> Set<LibraryEntry.ID> {
            Set(LibraryListContent.rows(
                from: entries, category: category, labelFilter: nil, languageFilter: nil, dateRange: .all, personFilter: nil
            ).map(\.id))
        }

        var selection: Set<LibraryEntry.ID> = ["a", "b"]
        selection.formIntersection(ids(.meeting))
        #expect(selection == ["b"])

        selection.formIntersection(ids(.transcription))
        #expect(selection.isEmpty)

        selection = ["a", "b", "c"]
        selection.formIntersection(ids(nil))
        #expect(selection == ["a", "b", "c"])
    }

    /// A width of this suite's own: a row keeps its one height at any width.
    private static let measuredRowWidth: CGFloat = 520

    private func mixedLibrary() -> [LibraryEntry] {
        [
            entry(id: "t1", title: "Alpha", offset: 100, labels: ["draft"], language: "it"),
            entry(id: "t2", title: "Beta", offset: 200, labels: ["draft", "shared"], language: "en"),
            entry(id: "m1", title: "Gamma", offset: 300, category: .meeting, labels: ["recap"], language: "en"),
            entry(id: "m2", title: "Delta", offset: 400, category: .meeting, labels: ["shared"], language: "en"),
        ]
    }

    @Test("a filter the new category has no row for is dropped on the way in")
    func filtersDroppedOnCategorySwitch() {
        let entries = mixedLibrary()
        let carried = LibraryListContent.ActiveFilters(label: "draft", language: "IT", dateRange: .today)

        let intoMeetings = LibraryListContent.filters(carried, survivingIn: .meeting, entries: entries)
        #expect(intoMeetings == LibraryListContent.ActiveFilters())

        let kept = LibraryListContent.filters(
            LibraryListContent.ActiveFilters(label: "shared", language: "EN"),
            survivingIn: .meeting,
            entries: entries
        )
        #expect(kept.label == "shared")
        #expect(kept.language == "EN")
    }

    @Test("a filter that survives on its own is kept even when combined it matches nothing")
    func combinedFiltersAreLeftToTheEmptyState() {
        let kept = LibraryListContent.filters(
            LibraryListContent.ActiveFilters(label: "recap", language: "IT"),
            survivingIn: .meeting,
            entries: mixedLibrary()
        )

        #expect(kept.label == "recap")
        #expect(kept.language == nil)
    }

    @Test("each category's empty state leads with an action that produces that kind of entry")
    func emptyActionsMatchTheCategory() {
        #expect(LibraryListContent.emptyActions(for: .dictation, features: .all).first == .startDictation)
        #expect(LibraryListContent.emptyActions(for: .meeting, features: .all).first == .recordSystemAudio)
        #expect(LibraryListContent.emptyActions(for: .transcription, features: .all).first == .recordMicrophone)
    }

    @Test("empty-state actions drop the ones their feature is gated off, and leave Open Files to the toolbar and the File menu")
    func emptyActionsRespectFeatures() {
        let noCapture = FeatureSet(enabled: [.batch])
        #expect(LibraryListContent.emptyActions(for: .transcription, features: noCapture) == [])
        #expect(LibraryListContent.emptyActions(for: .transcription, features: .all) == [.recordMicrophone])
        #expect(LibraryListContent.emptyActions(for: .meeting, features: noCapture) == [])
        #expect(LibraryListContent.emptyActions(for: .dictation, features: noCapture) == [])
    }

    @Test("the meeting and dictation empty states end on a way into their settings")
    func emptyActionsOfferTheirSettings() {
        #expect(LibraryListContent.emptyActions(for: .meeting, features: .all).last == .meetingSettings)
        #expect(LibraryListContent.emptyActions(for: .dictation, features: .all).last == .dictationSettings)
        #expect(!LibraryListContent.emptyActions(for: .transcription, features: .all).contains(.meetingSettings))
        #expect(!LibraryListContent.emptyActions(for: .transcription, features: .all).contains(.dictationSettings))
    }

    @Test("an empty state's actions wear the outline glyphs the + and Record menus use")
    func emptyActionsMatchTheMenus() {
        #expect(LibraryEmptyAction.recordMicrophone.systemImage == DS.Symbol.microphone)
        #expect(LibraryEmptyAction.recordSystemAudio.systemImage == DS.Symbol.systemAudio)
        #expect([DS.Symbol.openFiles, DS.Symbol.microphone, DS.Symbol.systemAudio] == ["doc.badge.plus", "mic", "speaker.wave.2"])
    }

    @Test("Start Dictation wears the dictation glyph the sidebar and rows use")
    func startDictationGlyph() {
        #expect(LibraryEmptyAction.startDictation.systemImage == DS.categorySymbol(for: .dictation))
    }

    @Test("a gated-off feature takes its settings shortcut with it")
    func settingsShortcutsFollowTheirFeature() {
        let noMeetings = FeatureSet(enabled: [.dictation])
        #expect(!LibraryListContent.emptyActions(for: .meeting, features: noMeetings).contains(.meetingSettings))
        #expect(LibraryListContent.emptyActions(for: .dictation, features: noMeetings).contains(.dictationSettings))
    }

    @Test("the totals caption hides for an empty library and pluralizes otherwise")
    func totalsLabelPluralizes() {
        let english = Locale(identifier: "en_US")
        #expect(LibraryListContent.totalsLabel(for: 0, locale: english) == nil)
        #expect(LibraryListContent.totalsLabel(for: 1, locale: english) == "1 transcript")
        #expect(LibraryListContent.totalsLabel(for: 3, locale: english) == "3 transcripts")
    }

    @Test("the search caption counts the entries and the hits inside them")
    func searchTotalsLabelCountsBoth() {
        let english = Locale(identifier: "en_US")
        #expect(LibraryListContent.searchTotalsLabel(entries: 0, matches: 0, locale: english) == nil)
        #expect(LibraryListContent.searchTotalsLabel(entries: 0, matches: 4, locale: english) == nil)
        #expect(
            LibraryListContent.searchTotalsLabel(entries: 10, matches: 14, locale: english)
                == "10 transcripts · 14 matches"
        )
        #expect(
            LibraryListContent.searchTotalsLabel(entries: 1, matches: 1, locale: english)
                == "1 transcript · 1 match"
        )
    }

    /// A query edit can leave the same entries matching a different number of times; the caption has to follow.
    @Test("the search caption follows the hit counts when the entry set does not change")
    func searchCaptionFollowsTheCounts() {
        let english = Locale(identifier: "en_US")
        let ids = ["a", "b"]
        func matches(_ counts: [Int]) -> [String: LibrarySearchIndex.Match] {
            Dictionary(uniqueKeysWithValues: zip(ids, counts).map { id, count in
                (id, LibrarySearchIndex.Match(entryID: id, score: 1, matchCount: count, snippet: "s"))
            })
        }
        #expect(
            LibraryListContent.searchTotalsLabel(for: ids, matches: matches([3, 4]), locale: english)
                == "2 transcripts · 7 matches"
        )
        #expect(
            LibraryListContent.searchTotalsLabel(for: ids, matches: matches([1, 1]), locale: english)
                == "2 transcripts · 2 matches"
        )
        #expect(LibraryListContent.searchTotalsLabel(for: [], matches: matches([3, 4]), locale: english) == nil)
    }

    /// An index written before the counts existed answers 0, and a caption reading "· 0 matches" would be a lie.
    @Test("the search caption drops the hit count when the index has none")
    func searchTotalsLabelWithoutCounts() {
        let english = Locale(identifier: "en_US")
        #expect(LibraryListContent.searchTotalsLabel(entries: 2, matches: 0, locale: english) == "2 transcripts")
    }

    @Test("a result row shows the time of its first hit, and nothing for a title-only match")
    func searchRowTimestamp() {
        func match(_ seconds: Double?) -> LibrarySearchIndex.Match {
            LibrarySearchIndex.Match(
                entryID: "a",
                score: 1,
                snippet: "s",
                firstHit: seconds.map { .init(seconds: $0, segmentIndex: 2, textOffset: 40) }
            )
        }
        #expect(SearchResultRow.timestamp(for: match(754)) == "12:34")
        #expect(SearchResultRow.timestamp(for: match(3754)) == "1:02:34")
        #expect(SearchResultRow.timestamp(for: match(nil)) == nil)
        #expect(SearchResultRow.timestamp(for: nil) == nil)
    }

    @Test("the timestamp column is kept for a list where something was spoken, and dropped where nothing was")
    func timestampSlotFollowsTheList() {
        let ids = ["a", "b"]
        func matches(_ seconds: [Double?]) -> [String: LibrarySearchIndex.Match] {
            Dictionary(uniqueKeysWithValues: zip(ids, seconds).map { id, at in
                (id, LibrarySearchIndex.Match(
                    entryID: id,
                    score: 1,
                    snippet: "s",
                    firstHit: at.map { .init(seconds: $0, segmentIndex: 1, textOffset: 8) }
                ))
            })
        }
        #expect(LibraryListContent.showsTimestampSlot(for: ids, matches: matches([12, 30])))
        #expect(LibraryListContent.showsTimestampSlot(for: ids, matches: matches([nil, 30])))
        #expect(!LibraryListContent.showsTimestampSlot(for: ids, matches: matches([nil, nil])))
        #expect(!LibraryListContent.showsTimestampSlot(for: [], matches: matches([12, 30])))
    }

    /// The slot is reserved on every row so the snippets line up; too narrow a one would truncate the longest clock.
    @Test("the reserved timestamp slot fits the longest time a row can show")
    func timestampSlotFitsTheLongestClock() {
        let caption = NSFont.preferredFont(forTextStyle: .caption1)
        let mono = NSFont.monospacedSystemFont(ofSize: caption.pointSize, weight: .regular)
        for font in [caption, mono] {
            let width = ("1:02:34" as NSString).size(withAttributes: [.font: font]).width
            #expect(width <= EntryRowMetrics.timecodeWidth)
        }
    }

    /// However long the snippet runs, the row is one height — that is what keeps a results list from stepping.
    @Test("a search result row is the same height whatever its snippet says")
    func searchRowHoldsOneHeight() async {
        let model = await makeModel()
        let display = LibraryRowDisplay(entry: entry(id: "a", title: "Alpha", offset: 0))
        func height(_ snippet: String, at seconds: Double? = nil) -> CGFloat {
            let match = LibrarySearchIndex.Match(
                entryID: "a",
                score: 1,
                matchCount: 2,
                snippet: snippet,
                firstHit: seconds.map { .init(seconds: $0, segmentIndex: 2, textOffset: 40) }
            )
            // The width has to be on the view: `fittingSize` proposes its own, and the snippet never wraps.
            let host = NSHostingView(
                rootView: SearchResultRow(display: display, match: match)
                    .environment(model)
                    .frame(width: Self.measuredRowWidth)
            )
            host.layoutSubtreeIfNeeded()
            return host.fittingSize.height
        }
        let long = height(String(repeating: "parola ", count: 40))
        #expect(long == EntryRowMetrics.height)
        #expect(long == height(String(repeating: "parola ", count: 400)))
        #expect(height("breve") == long)
        #expect(height("") == long)
        #expect(height("breve", at: 754) == long)
        #expect(height(String(repeating: "parola ", count: 400), at: 754) == long)
    }
}
