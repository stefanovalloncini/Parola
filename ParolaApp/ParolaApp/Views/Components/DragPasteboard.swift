import AppKit
import ParolaCore
import UniformTypeIdentifiers

/// What a drag over the window carries, read off the drag pasteboard so hover can answer at once.
enum DragPasteboard {

    /// The pasteboard type a source that hands its files over later (Photos, Voice Memos) writes next to each promise.
    static let promisedContentType = UTType("com.apple.pasteboard.promised-file-content-type")

    static let dropTypes: [UTType] = [.fileURL, .url] + [promisedContentType].compactMap { $0 } + [.audiovisualContent]

    static func urls(on pasteboard: NSPasteboard) -> [URL] {
        let objects = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: false]
        )
        return (objects as? [URL]) ?? []
    }

    static func mediaPromises(on pasteboard: NSPasteboard) -> [NSFilePromiseReceiver] {
        let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver]
        return (receivers ?? []).filter { receiver in
            receiver.fileTypes.contains { MediaFileKind(typeIdentifier: $0).isMedia }
        }
    }

    /// Starts every promise on its way into its own folder under the scratch directory and returns at once; each file goes to `deliver` on the main actor as it lands.
    static func receive(_ receivers: [NSFilePromiseReceiver], deliver: @escaping @MainActor (URL) -> Void) {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        for receiver in receivers {
            guard let folder = try? ReceivedFiles.newFolder() else {
                ParolaLog.error(.library, "a promised file had nowhere to land")
                continue
            }
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { @Sendable file, error in
                if let error {
                    ParolaLog.error(.library, "a promised file could not be received", [.error: .error(error)])
                    return
                }
                Task { @MainActor in deliver(file) }
            }
        }
    }

    @MainActor private static var lastLoggedChange = -1

    /// A drag that carries nothing intake can read leaves its type identifiers in the diagnostics, once per drag, so a source that fails by hand shows what it offered.
    @MainActor
    static func logUnreadable(_ pasteboard: NSPasteboard) {
        guard pasteboard.changeCount != lastLoggedChange else { return }
        lastLoggedChange = pasteboard.changeCount
        let types = (pasteboard.types ?? []).map(\.rawValue)
        ParolaLog.notice(.library, "a drag carried no files or media promises", [.format: .safe(TypeIdentifiers(types))])
    }
}

/// Pasteboard type identifiers are names a program chose, so only ones shaped like a reverse-DNS identifier are echoed.
struct TypeIdentifiers: LogSafe {
    let logToken: String

    init(_ identifiers: [String]) {
        let pattern = #"^[A-Za-z0-9.-]{1,80}$"#
        let tokens = identifiers.map { id in
            id.range(of: pattern, options: .regularExpression) != nil ? id : "unrecognized"
        }
        logToken = tokens.isEmpty ? "none" : tokens.joined(separator: ",")
    }
}
