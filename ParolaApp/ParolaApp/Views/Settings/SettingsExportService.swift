import Foundation
import ParolaCore

struct SettingsTransferFailure: Identifiable {
    enum Operation {
        case export
        case restore
    }

    let id = UUID()
    let operation: Operation
    let message: String
}

/// A settings file that was read and not yet taken over.
struct SettingsFile: Identifiable {
    let id = UUID()
    let payload: [String: Any]
    /// Where it would start sending transcripts or audio.
    let newPlaces: [String]
}

enum SettingsExportService {
    private static let exportedKeys = SettingKey.backedUpKeys

    @MainActor
    static func exportSettings(using picker: any FilePicker) async -> SettingsTransferFailure? {
        guard let url = await picker.chooseSaveDestination(
            suggestedName: "parola.parola-settings", allowedTypes: [], message: String(localized: "Save Parola settings")
        ) else { return nil }
        let payload = exportPayload()
        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url, options: .atomic)
            return nil
        } catch {
            ParolaLog.error(.settings, "settings were not exported", [.error: .error(error)])
            return SettingsTransferFailure(operation: .export, message: FailureText.known(error)
                ?? String(localized: "Parola couldn't save the file. Choose another folder and try again."))
        }
    }

    /// What a chosen settings file came to. Reading one changes nothing yet.
    enum ReadFile {
        case cancelled
        case failed(SettingsTransferFailure)
        case read(SettingsFile)
    }

    @MainActor
    static func readSettings(using picker: any FilePicker, defaults: UserDefaults = DefaultsStore.current) async -> ReadFile {
        guard let url = await picker.chooseInputFiles(
            allowedTypes: [], allowsMultiple: false, message: String(localized: "Pick a .parola-settings file")
        ).first else { return .cancelled }
        do {
            let data = try Data(contentsOf: url)
            guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .failed(SettingsTransferFailure(operation: .restore, message: String(localized: "That isn't a Parola settings file. Choose one saved with Export…")))
            }
            return .read(SettingsFile(payload: payload, newPlaces: newPlaces(in: payload, defaults: defaults)))
        } catch {
            ParolaLog.error(.settings, "a settings file could not be read", [.error: .error(error)])
            return .failed(SettingsTransferFailure(operation: .restore, message: FailureText.known(error)
                ?? String(localized: "Parola couldn't read the file. Copy it to this Mac and try again.")))
        }
    }

    /// The places off this Mac the file's settings send to and today's don't, by name.
    static func newPlaces(in payload: [String: Any], defaults: UserDefaults) -> [String] {
        let known = Set(places { defaults.data(forKey: $0.rawValue) })
        var names: [String] = []
        for place in places({ data(in: payload[$0.rawValue]) }) where !known.contains(place) && !names.contains(place.name) {
            names.append(place.name)
        }
        return names
    }

    private static func places(_ stored: (SettingKey) -> Data?) -> [OutsidePlace] {
        func decoded<T: Decodable>(_ type: T.Type, _ key: SettingKey) -> T? {
            stored(key).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        let selection = decoded(LanguageModelSelection.self, .languageModelSelection)
        return (decoded([AnyDestination].self, .destinations) ?? []).compactMap(\.outsidePlace)
            + (decoded([AIServiceConfig].self, .aiServices) ?? []).compactMap(\.choice.outsidePlace)
            + LanguageModelTask.allCases.compactMap { selection?[$0].outsidePlace }
    }

    static func exportPayload(defaults: UserDefaults = DefaultsStore.current) -> [String: Any] {
        var payload: [String: Any] = [:]
        for key in exportedKeys {
            guard let value = defaults.object(forKey: key) else { continue }
            payload[key] = encode(value)
        }
        return payload
    }

    private static func encode(_ value: Any) -> Any {
        if let data = value as? Data {
            return ["__type": "data", "value": data.base64EncodedString()]
        }
        return value
    }

    private static func data(in raw: Any?) -> Data? {
        guard let envelope = raw as? [String: Any], envelope["__type"] as? String == "data" else { return nil }
        return (envelope["value"] as? String).flatMap { Data(base64Encoded: $0) }
    }

    @MainActor
    static func apply(_ payload: [String: Any], defaults: UserDefaults = DefaultsStore.current) {
        let allowed = Set(exportedKeys)
        // Additive: only overwrite keys the file carries; absent keys keep their current value.
        for (key, raw) in payload where allowed.contains(key) {
            if let data = data(in: raw) {
                defaults.set(data, forKey: key)
            } else if PropertyListSerialization.propertyList(raw, isValidFor: .binary) {
                defaults.set(raw, forKey: key)
            }
        }
        let carriesOldLists = payload.keys.contains(SettingKey.correctionRules.rawValue) || payload.keys.contains(SettingKey.findReplaceRules.rawValue)
        if carriesOldLists, !payload.keys.contains(SettingKey.wordRules.rawValue) {
            defaults.removeObject(forKey: RuleListsController.wordRulesMigratedKey)
        }
        NotificationCenter.default.post(name: .parolaSettingsReset, object: nil)
    }
}
