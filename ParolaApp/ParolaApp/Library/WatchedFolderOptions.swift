import Foundation
import ParolaCore

struct WatchedFolderOptions: Codable, Hashable, Sendable {
    var autoTranscribes = true
    var includesSubfolders = true
    var savesToLibrary = true
    var exportPresetIDs: [UUID] = []
    var exportsToAutoExportFolder = false
    /// The library folder this watched folder's transcripts are filed in; one that no longer exists means none.
    var libraryFolderID: UUID?
    /// Turns Settings › Translation on or off for this folder's transcripts; nil follows Settings.
    var translates: Bool?
    /// The language this folder's transcripts are translated into; nil uses the one in Settings.
    var translationTarget: String?
    /// True sends this folder's transcripts to `destinationIDs`, false sends them nowhere; nil follows Send To.
    var sends: Bool?
    var destinationIDs: [UUID] = []
    /// The online service every new file in this folder is sent to, by its id in AI Services; nil transcribes on this Mac.
    var transcriptionServiceID: UUID?
    /// Copies each new file to the Auto-Export folder; Settings' switch copies takes only.
    var exportsRecording = false
    /// Turns Settings' summary export on or off for this folder's transcripts; nil follows Settings.
    var exportsSummary: Bool?

    static let `default` = WatchedFolderOptions()

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        autoTranscribes = try container.decodeIfPresent(Bool.self, forKey: .autoTranscribes) ?? true
        includesSubfolders = try container.decodeIfPresent(Bool.self, forKey: .includesSubfolders) ?? true
        savesToLibrary = try container.decodeIfPresent(Bool.self, forKey: .savesToLibrary) ?? true
        exportPresetIDs = try container.decodeIfPresent([UUID].self, forKey: .exportPresetIDs) ?? []
        exportsToAutoExportFolder = try container.decodeIfPresent(Bool.self, forKey: .exportsToAutoExportFolder) ?? false
        libraryFolderID = try container.decodeIfPresent(UUID.self, forKey: .libraryFolderID)
        translates = try container.decodeIfPresent(Bool.self, forKey: .translates)
        translationTarget = try container.decodeIfPresent(String.self, forKey: .translationTarget)
        sends = try container.decodeIfPresent(Bool.self, forKey: .sends)
        destinationIDs = try container.decodeIfPresent([UUID].self, forKey: .destinationIDs) ?? []
        transcriptionServiceID = try container.decodeIfPresent(UUID.self, forKey: .transcriptionServiceID)
        exportsRecording = try container.decodeIfPresent(Bool.self, forKey: .exportsRecording) ?? false
        exportsSummary = try container.decodeIfPresent(Bool.self, forKey: .exportsSummary)
    }

    /// The destinations a transcript from this folder is sent to; nil leaves it to each destination's own Send Automatically.
    var sendTargets: Set<UUID>? {
        sends.map { $0 ? Set(destinationIDs) : [] }
    }

    var isDefault: Bool { self == .default }

    func writesSummary(setting: Bool) -> Bool { exportsSummary ?? setting }

    var exportsFiles: Bool { !exportPresetIDs.isEmpty }

    /// A transcript with nowhere to go but the library is saved there, whatever the switch says.
    var keepsTranscriptInLibrary: Bool { savesToLibrary || !exportsFiles }

    var libraryToggleIsEnabled: Bool { exportsFiles }

    func offersAutoExportFolder(chosen: Bool) -> Bool { exportsFiles && chosen }

    /// What the options mean once they are consistent: no formats means nothing to save to the library instead of.
    var normalized: WatchedFolderOptions {
        var copy = self
        if copy.exportPresetIDs.isEmpty {
            copy.savesToLibrary = true
            copy.exportsToAutoExportFolder = false
        }
        return copy
    }

    func presets(in library: [ExportPreset]) -> [ExportPreset] {
        exportPresetIDs.compactMap { id in library.first { $0.id == id } }
    }

    /// One line under the folder's name for anything that isn't a default; nil when everything is.
    /// `serviceName` is the online service the folder's audio goes to, first so a narrow row still shows it.
    func summary(
        presets library: [ExportPreset], batchIsEnabled: Bool = true, folderName: String? = nil,
        destinationNames: [UUID: String] = [:], serviceName: String? = nil, aiIsEnabled: Bool = true, bundle: Bundle = .main
    ) -> String? {
        var parts: [String] = []
        if let serviceName { parts.append(String(localized: "Audio sent to \(serviceName)", bundle: bundle)) }
        if !autoTranscribes, batchIsEnabled { parts.append(String(localized: "Waits in the Queue", bundle: bundle)) }
        if !includesSubfolders { parts.append(String(localized: "Only this folder", bundle: bundle)) }
        let formats = presets(in: library).map { $0.spec.format.fileExtension.uppercased() }
        if !formats.isEmpty {
            var seen = Set<String>()
            let list = formats.filter { seen.insert($0).inserted }.joined(separator: ", ")
            parts.append(
                exportsToAutoExportFolder
                    ? String(localized: "Exports \(list) to the Auto-Export folder", bundle: bundle)
                    : String(localized: "Exports \(list)", bundle: bundle)
            )
        }
        if exportsRecording { parts.append(String(localized: "Exports the recording", bundle: bundle)) }
        switch aiIsEnabled ? exportsSummary : nil {
        case true?: parts.append(String(localized: "Exports the summary", bundle: bundle))
        case false?: parts.append(String(localized: "Summary not exported", bundle: bundle))
        case nil: break
        }
        switch translates {
        case true?:
            let language = translationTarget.map { SupportedLanguages.displayName(for: $0) }
            parts.append(language.map { String(localized: "Translates into \($0)", bundle: bundle) }
                ?? String(localized: "Translates", bundle: bundle))
        case false?:
            parts.append(String(localized: "Not translated", bundle: bundle))
        case nil:
            break
        }
        if let sends {
            let names = sends ? destinationIDs.compactMap { destinationNames[$0] } : []
            parts.append(names.isEmpty
                ? String(localized: "Not sent", bundle: bundle)
                : String(localized: "Sends to \(names.joined(separator: ", "))", bundle: bundle))
        }
        if !keepsTranscriptInLibrary {
            parts.append(String(localized: "Not saved to Library", bundle: bundle))
        } else if let folderName {
            parts.append(String(localized: "Into \(folderName)", bundle: bundle))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
