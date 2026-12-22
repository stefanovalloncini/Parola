import Foundation
import Observation
import UniformTypeIdentifiers

/// NSItemProvider is documented as safe to use from any thread.
private struct ProviderBox: @unchecked Sendable {
    let provider: NSItemProvider
}

@MainActor
@Observable
final class ShareModel {
    struct Candidate: Identifiable {
        let id = UUID()
        fileprivate let box: ProviderBox
        let typeIdentifier: String
        var name: String
        var seconds: Double?
    }

    enum State: Equatable {
        case ready
        case saving
        case saved(count: Int)
        case unsupported
        case unavailable
        case failed
    }

    private(set) var candidates: [Candidate] = []
    private(set) var state = State.ready
    @ObservationIgnored var finish: () -> Void = {}
    @ObservationIgnored var cancel: () -> Void = {}
    @ObservationIgnored var inboxRoot: () -> URL? = { ShareInbox.defaultRoot }

    func load(_ providers: [NSItemProvider]) {
        candidates = providers.compactMap { provider in
            guard let type = provider.registeredTypeIdentifiers.first(where: Self.isMedia) else { return nil }
            let suggested = provider.suggestedName ?? String(localized: "Audio")
            let ext = UTType(type)?.preferredFilenameExtension
            let name = ShareInboxFormats.accepts(fileName: suggested) ? suggested : ext.map { "\(suggested).\($0)" } ?? suggested
            guard ShareInboxFormats.accepts(fileName: name) else { return nil }
            return Candidate(box: ProviderBox(provider: provider), typeIdentifier: type, name: name)
        }
        if candidates.isEmpty { state = .unsupported }
        for candidate in candidates where UTType(candidate.typeIdentifier)?.conforms(to: .audio) == true {
            Task { await inspect(candidate) }
        }
    }

    func save() async {
        guard state == .ready, let root = inboxRoot() else {
            if state == .ready { state = .unavailable }
            return
        }
        state = .saving
        var added: [ShareInboxItem] = []
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            ShareInbox.removeStaleStaging(root: root)
            for candidate in candidates {
                added.append(try await Self.copy(candidate, into: root))
            }
            state = .saved(count: candidates.count)
        } catch {
            added.forEach(ShareInbox.remove)
            state = .failed
        }
    }

    func retry() { state = .ready }

    private static func isMedia(_ identifier: String) -> Bool {
        guard let type = UTType(identifier) else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .movie)
    }

    private func inspect(_ candidate: Candidate) async {
        let found = await Self.read(candidate)
        guard let index = candidates.firstIndex(where: { $0.id == candidate.id }) else { return }
        if let name = found.name, ShareInboxFormats.accepts(fileName: name) {
            candidates[index].name = name
        }
        candidates[index].seconds = found.seconds
    }

    private nonisolated static func read(_ candidate: Candidate) async -> (name: String?, seconds: Double?) {
        let box = candidate.box
        return await withCheckedContinuation { continuation in
            box.provider.loadInPlaceFileRepresentation(forTypeIdentifier: candidate.typeIdentifier) { url, inPlace, _ in
                guard let url else { return continuation.resume(returning: (nil, nil)) }
                continuation.resume(returning: (url.lastPathComponent, inPlace ? ShareInboxFormats.lengthSeconds(of: url) : nil))
            }
        }
    }

    private nonisolated static func copy(_ candidate: Candidate, into root: URL) async throws -> ShareInboxItem {
        let box = candidate.box
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ShareInboxItem, Error>) in
            box.provider.loadFileRepresentation(forTypeIdentifier: candidate.typeIdentifier) { url, error in
                guard let url else { return continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
                do {
                    continuation.resume(returning: try ShareInbox.add(copying: url, named: candidate.name, root: root))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
