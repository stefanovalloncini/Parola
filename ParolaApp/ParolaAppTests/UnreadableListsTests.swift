import Foundation
import Testing
@testable import Parola
import ParolaCore
import ParolaDictation
import ParolaTestSupport

@MainActor
@Suite("A list whose stored bytes don't decode")
struct UnreadableListsTests {
    enum StoredList: String, CaseIterable, CustomTestStringConvertible {
        case snippets, wordRules, autoExportRules, ignoredSegmentRules, exportPresets, destinations, aiServices

        var testDescription: String { rawValue }

        var key: String {
            switch self {
            case .snippets: SettingKey.snippets.rawValue
            case .wordRules: SettingKey.wordRules.rawValue
            case .autoExportRules: SettingKey.autoExportRules.rawValue
            case .ignoredSegmentRules: SettingKey.ignoredSegmentRules.rawValue
            case .exportPresets: SettingKey.exportPresets.rawValue
            case .destinations: SettingKey.destinations.rawValue
            case .aiServices: SettingKey.aiServices.rawValue
            }
        }

        /// The list as the model holds it, encoded as its save encodes it.
        @MainActor
        func saved(by model: AppModel) throws -> Data {
            switch self {
            case .snippets: try JSONEncoder().encode(model.ruleLists.snippets)
            case .wordRules: try JSONEncoder().encode(model.ruleLists.wordRules)
            case .autoExportRules: try JSONEncoder().encode(model.autoExportRules)
            case .ignoredSegmentRules: try JSONEncoder().encode(model.ruleLists.ignoredSegmentRules)
            case .exportPresets: try JSONEncoder().encode(model.exportPresets)
            case .destinations: try JSONEncoder().encode(model.delivery.destinations.filter(\.isPersistable))
            case .aiServices: try JSONEncoder().encode(model.aiServices.filter { !$0.isManaged })
            }
        }

        /// The list before anything is loaded into it, encoded the same way.
        func initial() throws -> Data {
            switch self {
            case .snippets: try JSONEncoder().encode([Snippet]())
            case .wordRules: try JSONEncoder().encode([FindReplaceRule]())
            case .autoExportRules: try JSONEncoder().encode([AutoExportRule]())
            case .ignoredSegmentRules: try JSONEncoder().encode([IgnoredSegmentRule]())
            case .exportPresets: try JSONEncoder().encode(ExportPreset.builtIns)
            case .destinations: try JSONEncoder().encode([AnyDestination]())
            case .aiServices: try JSONEncoder().encode([AIServiceConfig]())
            }
        }

        @MainActor
        func edit(_ model: AppModel) {
            switch self {
            case .snippets:
                model.ruleLists.snippets.append(Snippet(trigger: "brb", replacement: "be right back"))
            case .wordRules:
                model.ruleLists.wordRules.append(FindReplaceRule(find: "parola", replace: "Parola", wholeWord: true))
            case .autoExportRules:
                model.autoExportRules.append(AutoExportRule(sourceExtensions: ["wav"], presetIDs: []))
            case .ignoredSegmentRules:
                model.ruleLists.addIgnoredPhrases(fromList: "see you next week")
            case .exportPresets:
                model.addExportPreset(name: "Mine", spec: .standard(for: .txt))
            case .destinations:
                model.delivery.addDestination(.obsidianFolder(ObsidianVaultFolderDestination(
                    name: "Vault", vaultBookmark: Data([0x01]), vaultPath: "/tmp/parola-unreadable-lists/Vault"
                )))
            case .aiServices:
                model.addAIService(AIServiceConfig(kind: .openAI, name: "Work OpenAI", endpoint: nil, model: "gpt-4o-mini"))
            }
        }
    }

    private let unreadable = Data(#"{"format":2,"items":[]}"#.utf8)

    /// Two runs of JSONEncoder may order an object's keys differently, so encodings are compared as JSON.
    private func sameJSON(_ lhs: Data?, _ rhs: Data) throws -> Bool {
        guard let lhs else { return false }
        return try (JSONSerialization.jsonObject(with: lhs) as? NSObject) == (JSONSerialization.jsonObject(with: rhs) as? NSObject)
    }

    private func makeModel(_ defaults: UserDefaults) -> AppModel {
        AppModel(
            skipBootstrap: true,
            defaults: defaults,
            libraryURL: makeTempLibraryURL("unreadable-lists"),
            features: Set(ParolaFeature.allCases)
        )
    }

    @Test("launch and reload leave the bytes where they were, and the first edit sets them aside", arguments: StoredList.allCases)
    func unreadableBytesWaitForTheFirstEdit(_ list: StoredList) throws {
        let defaults = temporaryDefaults()
        let aside = UserDefaults.unreadableKey(for: list.key)
        defaults.set(unreadable, forKey: list.key)

        let model = makeModel(defaults)

        #expect(defaults.data(forKey: list.key) == unreadable)
        #expect(defaults.object(forKey: aside) == nil)
        #expect(try sameJSON(list.saved(by: model), list.initial()))

        model.reloadSettings()

        #expect(defaults.data(forKey: list.key) == unreadable)
        #expect(defaults.object(forKey: aside) == nil)
        #expect(try sameJSON(list.saved(by: model), list.initial()))

        list.edit(model)

        let edited = try list.saved(by: model)
        #expect(try !sameJSON(edited, list.initial()))
        #expect(try sameJSON(defaults.data(forKey: list.key), edited))
        #expect(defaults.data(forKey: aside) == unreadable)
    }

    @Test("with nothing stored, launch saves the list as it did", arguments: StoredList.allCases)
    func absentKeySavesTheFallback(_ list: StoredList) throws {
        let defaults = temporaryDefaults()

        let model = makeModel(defaults)

        let stored = try #require(defaults.data(forKey: list.key))
        #expect(try sameJSON(stored, list.saved(by: model)))
        #expect(defaults.object(forKey: UserDefaults.unreadableKey(for: list.key)) == nil)
    }
}
