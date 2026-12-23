import Foundation
import SwiftUI
import ParolaCore

extension AppModel {
    func handleIncoming(url: URL) async {
        if url.scheme?.lowercased() == "parola" {
            openParolaLink(url)
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        do {
            if url.pathExtension.lowercased() == "parola" {
                _ = try await library.adopt(parolaBundle: url)
                refreshLibrary()
            } else {
                let copy = TranscriptionCoordinator.importCopyURL(for: url)
                do {
                    try await FileCopier.copy(from: url, to: copy)
                } catch {
                    TranscriptionCoordinator.removeImportCopy(copy)
                    throw error
                }
                coordinator.startFileTranscriptionFromTrustedCopy(at: copy)
            }
        } catch {
            lastError = FailureText.message(for: error)
        }
    }

    private func openParolaLink(_ url: URL) {
        #if PAROLA_KEYBOARD
        if url.host?.lowercased() == "dictate" {
            Task { await dictation.open() }
            return
        }
        #endif
        guard url.host?.lowercased() == "open",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "entry" })?.value
        else { return }
        pendingOpenEntryID = id
    }
}
