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

    @MainActor
    static func importSettings(
        using picker: any FilePicker, defaults: UserDefaults = DefaultsStore.current
    ) async -> SettingsTransferFailure? {
        guard let url = await picker.chooseInputFiles(
            allowedTypes: [], allowsMultiple: false, message: String(localized: "Pick a .parola-settings file")
        ).first else { return nil }
        do {
            let data = try Data(contentsOf: url)
            guard let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return SettingsTransferFailure(operation: .restore, message: String(localized: "That isn't a Parola settings file. Choose one saved with Export…"))
            }
            apply(payload, defaults: defaults)
            return nil
        } catch {
            ParolaLog.error(.settings, "a settings file could not be read", [.error: .error(error)])
            return SettingsTransferFailure(operation: .restore, message: FailureText.known(error)
                ?? String(localized: "Parola couldn't read the file. Copy it to this Mac and try again."))
        }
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

    @MainActor
    static func apply(_ payload: [String: Any], defaults: UserDefaults = DefaultsStore.current) {
        let allowed = Set(exportedKeys)
        // Additive: only overwrite keys the file carries; absent keys keep their current value.
        for (key, raw) in payload where allowed.contains(key) {
            if let envelope = raw as? [String: Any],
               envelope["__type"] as? String == "data",
               let base64 = envelope["value"] as? String,
               let data = Data(base64Encoded: base64) {
                defaults.set(data, forKey: key)
            } else {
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
