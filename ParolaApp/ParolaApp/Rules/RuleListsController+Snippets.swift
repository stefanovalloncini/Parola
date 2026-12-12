import Foundation
import AppKit
import ParolaCore
import ParolaDictation

extension RuleListsController {

    static let snippetsDefaultsKey = SettingKey.snippets.rawValue

    func loadSnippets() {
        if let stored = defaults.storedJSON([Snippet].self, for: .snippets).loaded(ifAbsent: []) { snippets = stored }
    }

    func saveSnippets() {
        defaults.writeJSON(snippets, for: .snippets)
    }

    func exportSnippetsToFile() async {
        guard let host else { return }
        guard let url = await filePicker.chooseSaveDestination(suggestedName: "parola-snippets.json", allowedTypes: [.json]) else { return }
        let items = snippets
        do {
            try await OffMain.io {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(items).write(to: url, options: .atomic)
            }
        } catch {
            ParolaLog.error(.export, "snippets export failed", [.error: .error(error)])
            host.exportNotice = .failed(error)
        }
    }

    func importSnippetsFromFile() async {
        guard let host else { return }
        guard let url = await filePicker.chooseInputFiles(allowedTypes: [.json], allowsMultiple: false).first else { return }
        do {
            let imported = try await OffMain.io {
                try JSONDecoder().decode([Snippet].self, from: Data(contentsOf: url))
            }
            let existing = Set(snippets.map { $0.trigger.lowercased() })
            snippets += imported.filter { !existing.contains($0.trigger.lowercased()) }
        } catch {
            host.phase = .failed(message: String(localized: "Import failed: \(FailureText.message(for: error))"))
        }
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
