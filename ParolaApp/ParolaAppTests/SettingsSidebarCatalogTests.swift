import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Parola
import ParolaCore

@Suite("Settings sidebar catalog")
struct SettingsSidebarCatalogTests {
    @Test("repeated evaluations produce the same groups")
    func repeatedEvaluationsMatch() {
        let first = SettingsSidebarCatalog.visibleGroups(features: .all, search: "")
        let second = SettingsSidebarCatalog.visibleGroups(features: .all, search: "")
        #expect(first.map(\.id) == second.map(\.id))
        #expect(first.map(\.routes) == second.map(\.routes))
    }

    @Test("App wears grey, every other group a colour of its own")
    func everyGroupHasATint() {
        let ids = SettingsSidebarCatalog.all.map(\.id)
        let coloured = ids.filter { $0 != "start" }
        let tints = coloured.map { DS.settingsGroupTint(for: $0) }
        #expect(Set(tints).count == coloured.count)
        #expect(!tints.contains(.gray))
        #expect(DS.settingsGroupTint(for: "start") == .gray)
    }

    @Test("no group's tile is red, the colour that means recording")
    func noGroupIsRed() {
        for id in SettingsSidebarCatalog.all.map(\.id) {
            let tint = NSColor(DS.settingsGroupTint(for: id)).usingColorSpace(.sRGB)
            let hue = tint?.hueComponent ?? 0
            let saturation = tint?.saturationComponent ?? 0
            #expect(saturation < 0.3 || (hue > 0.04 && hue < 0.94), "\(id): hue \(hue)")
        }
    }

    @Test("an id the catalog never uses falls back to the neutral tint")
    func unknownGroupIsNeutral() {
        #expect(DS.settingsGroupTint(for: "nope") == .gray)
    }

    @Test("group ids are unique")
    func groupIDsAreUnique() {
        let ids = SettingsSidebarCatalog.all.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test("a filtered group keeps its id when its first route drops out")
    func filteringKeepsGroupIDs() {
        let unfiltered = SettingsSidebarCatalog.visibleGroups(features: .all, search: "")
        let filtered = SettingsSidebarCatalog.visibleGroups(features: .all, search: "translation")
        #expect(unfiltered.contains { $0.id == "transcription" && $0.routes.first == .localModels })
        let hit = filtered.first { $0.routes.contains(.translation) }
        #expect(hit?.id == "transcription")
        #expect(hit?.routes.first != .localModels)
    }

    @Test("typing one character at a time never renames a surviving group")
    func incrementalTypingKeepsGroupIDs() {
        let query = "export"
        var typed = ""
        for character in query {
            typed.append(character)
            let groups = SettingsSidebarCatalog.visibleGroups(features: .all, search: typed)
            for group in groups {
                #expect(SettingsSidebarCatalog.all.contains { $0.id == group.id })
            }
        }
        #expect(SettingsSidebarCatalog.visibleGroups(features: .all, search: typed)
            .contains { $0.id == "sharing" })
    }

    @Test("hiding features drops groups without renaming the rest")
    func featureGatingKeepsGroupIDs() {
        let groups = SettingsSidebarCatalog.visibleGroups(features: FeatureSet(enabled: []), search: "")
        #expect(!groups.contains { $0.id == "dictation" })
        #expect(groups.first { $0.id == "transcription" }?.routes.last == .words, "Words stays reachable for transcripts")
        let everything = SettingsSidebarCatalog.visibleGroups(features: .all, search: "")
        #expect(everything.first { $0.id == "dictation" }?.routes == [.dictation, .words, .snippets])
        #expect(everything.first { $0.id == "transcription" }?.routes.contains(.words) == false)
        #expect(!groups.contains { $0.id == "capture" })
        #expect(groups.contains { $0.id == "start" && $0.routes.first == .general })
        #expect(groups.first { $0.id == "start" }?.routes.contains(.advanced) == true)
    }

    @Test("every pane is on one page, and 18 pages hold them all")
    func everyPaneHasAPage() {
        let pages = SettingsSidebarCatalog.all.flatMap(\.pages)
        #expect(pages.count == 18)
        #expect(pages.flatMap(\.parts).sorted { $0.rawValue < $1.rawValue } == SettingsRoute.allCases.sorted { $0.rawValue < $1.rawValue })
        for route in SettingsRoute.allCases {
            #expect(SettingsSidebarCatalog.page(of: route, features: .all).parts.contains(route))
        }
    }

    @Test("a page left with one part in a build goes by that pane's name")
    func onePartKeepsItsName() {
        let lean = FeatureSet(enabled: [])
        #expect(SettingsSidebarCatalog.page(of: .words, features: .all).label == String(localized: "Words and Snippets"))
        #expect(SettingsSidebarCatalog.page(of: .words, features: lean).label == SettingsRoute.words.label)
        #expect(SettingsSidebarCatalog.path(of: .snippets, features: .all) == "\(String(localized: "Words and Snippets")) ▸ \(SettingsRoute.snippets.label)")
        #expect(SettingsSidebarCatalog.path(of: .general, features: .all) == SettingsRoute.general.label)
        #expect(SettingsSidebarCatalog.path(of: .people, features: .all) == SettingsRoute.people.label)
    }

    @Test("a page opens on the part it showed last, and on its first one before that or when that part is gone")
    func pagesRememberTheirPart() {
        let page = SettingsSidebarCatalog.page(of: .exportFormats, features: .all)
        var parts = SettingsParts(stored: "{}")
        #expect(parts.part(of: page) == .exportFormats)
        let isNews = parts.note(.autoExport, on: page)
        #expect(isNews)
        let isNewsAgain = parts.note(.autoExport, on: page)
        #expect(!isNewsAgain)
        #expect(SettingsParts(stored: parts.stored).part(of: page) == .autoExport)
        #expect(SettingsParts(stored: #"{"exportFormats":"gone"}"#).part(of: page) == .exportFormats)
        #expect(SettingsParts(stored: "not a table").part(of: page) == .exportFormats)
        let single = parts.note(.people, on: SettingsSidebarCatalog.page(of: .people, features: .all))
        #expect(!single, "a pane of its own has nothing to remember")
    }

    @Test("search covers labels, extra keywords and scope keywords")
    func searchCoversEveryTermSource() {
        #expect(SettingsSidebarCatalog.matches(route: .dictation, query: "dictation"))
        #expect(SettingsSidebarCatalog.matches(route: .localModels, query: "parakeet"))
        #expect(SettingsSidebarCatalog.matches(route: .exportFormats, query: "srt"))
        #expect(!SettingsSidebarCatalog.matches(route: .advanced, query: "srt"))
    }

    @Test("a page's own name finds its parts, and a part's name finds that part alone")
    func searchFindsPagesByName() {
        func found(_ query: String) -> [SettingsRoute] {
            SettingsSidebarCatalog.visibleGroups(features: .all, search: query).flatMap(\.routes)
        }
        #expect(found(String(localized: "Words and Snippets")) == [.words, .snippets])
        #expect(found(String(localized: "Files and Links")) == [.watchedFolders, .integrations])
        #expect(!found(SettingsRoute.general.label).contains(.advanced))
        #expect(found("snippet") == [.snippets])
    }

    @Test("every sidebar glyph stays inside its tile with a margin, and the plain ones keep today's size")
    @MainActor
    func glyphsFitTheirTiles() {
        let box = SettingsIconTile.glyphBox(side: 20)
        for route in SettingsRoute.allCases {
            let size = SettingsIconTile.glyphSize(route.symbol, side: 20)
            let drawn = SettingsIconTile.drawnSize(route.symbol, pointSize: size)
            #expect(drawn.width <= box.width + 1 && drawn.height <= box.height + 1, "\(route.symbol) draws \(drawn) in a \(box) box")
        }
        for symbol in ["mic", "command", "gearshape", "waveform", "cpu"] {
            #expect(abs(SettingsIconTile.glyphSize(symbol, side: 20) - 20 * 0.55) < 0.001, "\(symbol) keeps its size")
        }
        #expect(SettingsIconTile.glyphSize("person.2.wave.2", side: 20) < 11)
        #expect(SettingsIconTile.glyphSize("folder.badge.gearshape", side: 20) < 11)
    }
}

@Suite("Settings pane summaries")
struct SettingsPaneSummaryTests {
    @Test("every pane explains itself in one sentence")
    func everyRouteHasASummary() {
        for route in SettingsRoute.allCases {
            let summary = route.summary
            #expect(!summary.isEmpty, "\(route.rawValue) has no summary")
            #expect(summary != route.label, "\(route.rawValue) summary repeats its title")
            #expect(summary.hasSuffix("."), "\(route.rawValue) summary is not a sentence")
        }
    }

    @Test("summaries are searchable from the sidebar")
    func summaryFeedsSearch() {
        let hits = SettingsSidebarCatalog.visibleGroups(features: .all, search: "hotkey")
            .flatMap(\.routes)
        #expect(hits.contains(.dictation))
    }
}
