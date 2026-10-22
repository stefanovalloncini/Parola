import Foundation
import AppKit
import UniformTypeIdentifiers

protocol FilePicker: Sendable {
    func chooseInputFiles(allowedTypes: [UTType], allowsMultiple: Bool, message: String?) async -> [URL]
    func chooseSaveDestination(suggestedName: String, allowedTypes: [UTType], message: String?) async -> URL?
    func chooseFolder(message: String?, startingAt: URL?, canCreateDirectories: Bool, prompt: String?) async -> URL?
    func chooseApplication(startingAt: URL, message: String?) async -> URL?
}

extension FilePicker {
    func chooseApplication(startingAt: URL) async -> URL? {
        await chooseApplication(startingAt: startingAt, message: nil)
    }

    func chooseApplication(startingAt: URL, message: String?) async -> URL? {
        await chooseInputFiles(allowedTypes: [.applicationBundle], allowsMultiple: false, message: message).first
    }

    func chooseFolder(message: String? = nil, startingAt: URL? = nil, canCreateDirectories: Bool = false) async -> URL? {
        await chooseFolder(message: message, startingAt: startingAt, canCreateDirectories: canCreateDirectories, prompt: nil)
    }

    func chooseInputFiles(allowedTypes: [UTType], allowsMultiple: Bool) async -> [URL] {
        await chooseInputFiles(allowedTypes: allowedTypes, allowsMultiple: allowsMultiple, message: nil)
    }

    func chooseSaveDestination(suggestedName: String, allowedTypes: [UTType]) async -> URL? {
        await chooseSaveDestination(suggestedName: suggestedName, allowedTypes: allowedTypes, message: nil)
    }
}

@MainActor
final class SystemFilePicker: FilePicker {
    nonisolated init() {}

    func chooseInputFiles(allowedTypes: [UTType], allowsMultiple: Bool, message: String?) async -> [URL] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = allowedTypes
        panel.allowsMultipleSelection = allowsMultiple
        if let message { panel.message = message }
        guard panel.runModal() == .OK else { return [] }
        return panel.urls
    }

    func chooseApplication(startingAt: URL, message: String?) async -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = false
        panel.directoryURL = startingAt
        if let message { panel.message = message }
        return panel.runModal() == .OK ? panel.url : nil
    }

    func chooseSaveDestination(suggestedName: String, allowedTypes: [UTType], message: String?) async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = allowedTypes
        panel.nameFieldStringValue = suggestedName
        if let message { panel.message = message }
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    func chooseFolder(message: String?, startingAt: URL?, canCreateDirectories: Bool, prompt: String?) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = canCreateDirectories
        if let message { panel.message = message }
        if let prompt { panel.prompt = prompt }
        if let startingAt { panel.directoryURL = startingAt }
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}

final actor TestFilePicker: FilePicker {
    private var inputResponses: [[URL]] = []
    private var saveResponses: [URL?] = []
    private(set) var saveRequests: [SaveRequest] = []

    struct SaveRequest: Equatable, Sendable {
        let suggestedName: String
        let allowedTypes: [UTType]
    }
    private var folderResponses: [URL?] = []

    func queueInputResponse(_ urls: [URL]) { inputResponses.append(urls) }
    func queueSaveResponse(_ url: URL?) { saveResponses.append(url) }
    func queueFolderResponse(_ url: URL?) { folderResponses.append(url) }

    func chooseInputFiles(allowedTypes: [UTType], allowsMultiple: Bool, message: String?) async -> [URL] {
        guard !inputResponses.isEmpty else { return [] }
        return inputResponses.removeFirst()
    }

    func chooseSaveDestination(suggestedName: String, allowedTypes: [UTType], message: String?) async -> URL? {
        saveRequests.append(SaveRequest(suggestedName: suggestedName, allowedTypes: allowedTypes))
        guard !saveResponses.isEmpty else { return nil }
        return saveResponses.removeFirst()
    }

    func chooseFolder(message: String?, startingAt: URL?, canCreateDirectories: Bool, prompt: String?) async -> URL? {
        guard !folderResponses.isEmpty else { return nil }
        return folderResponses.removeFirst()
    }
}
