import Foundation
import AppKit
import ParolaCore
import ParolaDictation

extension AppModel {

    static let snippetsDefaultsKey = SettingKey.snippets.rawValue
    static let correctionRulesDefaultsKey = SettingKey.correctionRules.rawValue

    func loadSnippets() {
        snippets = readJSON([Snippet].self, for: .snippets) ?? []
    }

    func saveSnippets() {
        writeJSON(snippets, for: .snippets)
    }

    func exportSnippetsToFile() async {
        guard let url = await filePicker.chooseSaveDestination(suggestedName: "parola-snippets.json", allowedTypes: [.json]) else { return }
        let items = snippets
        do {
            try await AppModel.offMainIO {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(items).write(to: url, options: .atomic)
            }
        } catch {
            ParolaLog.error(.export, "snippets export failed", [.error: .error(error)])
            exportNotice = .failed(error)
        }
    }

    func importSnippetsFromFile() async {
        guard let url = await filePicker.chooseInputFiles(allowedTypes: [.json], allowsMultiple: false).first else { return }
        do {
            let imported = try await AppModel.offMainIO {
                try JSONDecoder().decode([Snippet].self, from: Data(contentsOf: url))
            }
            let existing = Set(snippets.map { $0.trigger.lowercased() })
            snippets += imported.filter { !existing.contains($0.trigger.lowercased()) }
        } catch {
            phase = .failed(message: String(localized: "Import failed: \(FailureText.message(for: error))"))
        }
    }

    func loadCorrectionRules() {
        correctionRules = readJSON([CorrectionRule].self, for: .correctionRules) ?? []
    }

    func saveCorrectionRules() {
        writeJSON(correctionRules, for: .correctionRules)
    }

    /// The new pairs of a pasted list go in at the end as one undo step; returns how many.
    @discardableResult
    func addCorrections(fromList text: String, undoManager: UndoManager?) -> Int {
        let added = CorrectionList(text, existing: correctionRules).pairs.map { CorrectionRule(from: $0.from, to: $0.to) }
        addRules(added, to: \.correctionRules, undoManager: undoManager, actionName: String(localized: "Add Corrections"))
        return added.count
    }

    func makeSnippetExpander() -> SnippetExpander {
        SnippetExpander(
            snippets: snippets,
            clipboard: NSPasteboardClipboardReader()
        )
    }
}

struct NSPasteboardClipboardReader: ClipboardReader {
    var pasteboardName: NSPasteboard.Name = .general

    func currentText() async -> String? {
        let name = pasteboardName
        return await MainActor.run { PendingPasteRestores.userText(on: name) }
    }
}
