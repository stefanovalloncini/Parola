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

    func importSnippetsFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { [weak self] in
            do {
                let imported = try await AppModel.offMainIO {
                    try JSONDecoder().decode([Snippet].self, from: Data(contentsOf: url))
                }
                guard let self else { return }
                let existing = Set(self.snippets.map { $0.trigger.lowercased() })
                self.snippets += imported.filter { !existing.contains($0.trigger.lowercased()) }
            } catch {
                self?.phase = .failed(message: String(localized: "Import failed: \(FailureText.message(for: error))"))
            }
        }
    }

    func loadCorrectionRules() {
        correctionRules = readJSON([CorrectionRule].self, for: .correctionRules) ?? []
    }

    func saveCorrectionRules() {
        writeJSON(correctionRules, for: .correctionRules)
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
