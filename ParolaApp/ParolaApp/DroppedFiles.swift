import Foundation
import ParolaCore

/// The one answer to "what did the user just hand us". Every intake path — the window drop,
/// Open With, the Services menu, the open panel, the bridge — sorts its URLs through here, so
/// a `.mkv` or a Safari link means the same thing whichever pane is on screen.
enum DroppedFiles {

    enum Kind: Equatable, Sendable {
        case media(count: Int)
        case subtitles(count: Int)
        case projects(count: Int)
        case links(count: Int)
        case mixed(count: Int)
        case unsupported

        var name: String {
            switch self {
            case .media: "media"
            case .subtitles: "subtitles"
            case .projects: "projects"
            case .links: "links"
            case .mixed: "mixed"
            case .unsupported: "unsupported"
            }
        }

        var count: Int {
            switch self {
            case .media(let count), .subtitles(let count), .projects(let count),
                 .links(let count), .mixed(let count):
                count
            case .unsupported:
                0
            }
        }
    }

    static func kind(named name: String, count: Int) -> Kind? {
        switch name {
        case "media": .media(count: count)
        case "subtitles": .subtitles(count: count)
        case "projects": .projects(count: count)
        case "links": .links(count: count)
        case "mixed": .mixed(count: count)
        case "unsupported": .unsupported
        default: nil
        }
    }

    /// Hovering classifies shallow (it runs on every drag entering the window); the drop itself
    /// walks the whole tree and, like a watched folder, leaves packages such as a Photos library shut.
    enum FolderDepth: Sendable {
        case shallow
        case recursive
    }

    /// A file handed over directly that intake turned away, or a folder it found nothing in.
    struct Refusal: Equatable, Sendable {
        enum Reason: Equatable, Sendable {
            case notMedia
            case unreadableType
            case transportStreamOrCode
            case emptyFolder
            case needsFFmpeg
        }

        let url: URL
        let reason: Reason
    }

    struct Classification: Equatable, Sendable {
        var media: [URL] = []
        var subtitles: [URL] = []
        var projects: [URL] = []
        var links: [URL] = []
        var refused: [Refusal] = []
        /// Media files handed over more than once, which count once above.
        var repeatedMedia = 0

        var isEmpty: Bool {
            media.isEmpty && subtitles.isEmpty && projects.isEmpty && links.isEmpty
        }

        /// Every file and link found, for an intake that classifies again: no folders are left to walk.
        var all: [URL] {
            links + media + subtitles + projects
        }

        /// What becomes of each part of a mixed drop, "3 to transcribe · 1 subtitle file to import"; nil when nothing but media came.
        var mixSummary: String? {
            guard !media.isEmpty, !(subtitles.isEmpty && projects.isEmpty && links.isEmpty) else { return nil }
            var parts = [String(localized: "\(media.count) to transcribe")]
            if !subtitles.isEmpty {
                parts.append(subtitles.count == 1
                    ? String(localized: "1 subtitle file to import")
                    : String(localized: "\(subtitles.count) subtitle files to import"))
            }
            if !projects.isEmpty {
                parts.append(projects.count == 1
                    ? String(localized: "1 project to open")
                    : String(localized: "\(projects.count) projects to open"))
            }
            if !links.isEmpty {
                parts.append(links.count == 1
                    ? String(localized: "1 link to transcribe")
                    : String(localized: "\(links.count) links to transcribe"))
            }
            return parts.joined(separator: " · ")
        }

        var kind: Kind {
            if isEmpty { return .unsupported }
            if !media.isEmpty {
                let others = subtitles.count + projects.count + links.count
                return others == 0 ? .media(count: media.count) : .mixed(count: media.count + others)
            }
            if !subtitles.isEmpty { return .subtitles(count: subtitles.count) }
            if !projects.isEmpty { return .projects(count: projects.count) }
            return .links(count: links.count)
        }
    }

    static let projectExtension = "parola"

    /// `hasFFmpeg` is asked once, and only for a file macOS can't open: without ffmpeg such a file is refused here, not failed later.
    /// A file handed over by itself whose name says nothing of media is taken by its content; files inside a folder go by name.
    static func classify(
        _ urls: [URL], folders: FolderDepth = .recursive, hasFFmpeg: () -> Bool = { MediaConversion.ffmpegPath() != nil }
    ) -> Classification {
        var result = Classification()
        var seen = Set<String>()
        var ffmpegFound: Bool?
        func take(_ file: URL, converting: Bool) {
            guard converting else {
                result.media.append(file)
                return
            }
            let found = ffmpegFound ?? hasFFmpeg()
            ffmpegFound = found
            if found {
                result.media.append(file)
            } else {
                result.refused.append(Refusal(url: file, reason: .needsFFmpeg))
            }
        }
        for url in urls {
            guard url.isFileURL else {
                guard url.isYtDlpSupported || url.isDirectMediaLink else { continue }
                if seen.insert(url.absoluteString).inserted { result.links.append(url) }
                continue
            }
            let found = expand(url, folders: folders)
            if found.isEmpty { result.refused.append(Refusal(url: url, reason: .emptyFolder)) }
            for file in found {
                guard seen.insert(file.standardizedFileURL.path).inserted else {
                    if role(of: file) == .media { result.repeatedMedia += 1 }
                    continue
                }
                switch role(of: file) {
                case .media: take(file, converting: MediaConversion.needsConversion(file))
                case .subtitle: result.subtitles.append(file)
                case .project: result.projects.append(file)
                case nil where file == url:
                    if let found = MediaSniff.correctedExtension(for: file) {
                        take(file, converting: MediaConversion.needsConversion(file.appendingPathExtension(found)))
                    } else {
                        result.refused.append(Refusal(url: file, reason: refusalReason(of: file)))
                    }
                case nil: break
                }
            }
        }
        return result
    }

    /// On GCD, not `Task.detached`, for the enumerator crash FolderWatcher.scanOffActor describes.
    static func classifyOffMain(
        _ urls: [URL], hasFFmpeg: @escaping @Sendable () -> Bool = { MediaConversion.ffmpegPath() != nil }
    ) async -> Classification {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: classify(urls, hasFFmpeg: hasFFmpeg))
            }
        }
    }

    static func isProject(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == projectExtension
    }

    private enum Role {
        case media
        case subtitle
        case project
    }

    private static func role(of url: URL) -> Role? {
        if isProject(url) { return .project }
        if AppModel.isSubtitleImport(url) { return .subtitle }
        if FolderWatcher.isMediaFile(url) { return .media }
        return nil
    }

    private static func refusalReason(of file: URL) -> Refusal.Reason {
        switch MediaFileKind(url: file) {
        case .unreadable: .unreadableType
        case .ambiguousTransportStream: .transportStreamOrCode
        case .media, .notMedia: .notMedia
        }
    }

    private static func expand(_ url: URL, folders: FolderDepth) -> [URL] {
        guard isDirectory(url), !isProject(url), !isPackage(url) else { return [url] }
        let found = switch folders {
        case .shallow: topLevel(of: url)
        case .recursive: walk(url)
        }
        return found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private static func topLevel(of url: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return contents.filter { role(of: $0) != nil }
    }

    private static func walk(_ url: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        var found: [URL] = []
        for case let child as URL in walker {
            if isProject(child) {
                walker.skipDescendants()
                found.append(child)
            } else if !isDirectory(child), role(of: child) != nil {
                found.append(child)
            }
        }
        return found
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    private static func isPackage(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }
}

extension DroppedFiles {

    /// What the split drop overlay offers for a payload, once the build's features and the
    /// current phase have had their say.
    enum ZonePlan: Equatable, Sendable {
        case split(count: Int)
        case transcribeOnly(count: Int)
        case queueOnly(count: Int)
        case importSubtitles(count: Int)
        case openProjects(count: Int)
        case transcribeLinks(count: Int)
        case none

        var name: String {
            switch self {
            case .split: "split"
            case .transcribeOnly: "transcribeOnly"
            case .queueOnly: "queueOnly"
            case .importSubtitles: "importSubtitles"
            case .openProjects: "openProjects"
            case .transcribeLinks: "transcribeLink"
            case .none: "none"
            }
        }
    }

    static func plan(
        for kind: Kind,
        batchEnabled: Bool,
        youtubeEnabled: Bool,
        arrivalsDeferred: Bool
    ) -> ZonePlan {
        switch kind {
        case .unsupported:
            return .none
        case .subtitles(let count):
            return .importSubtitles(count: count)
        case .projects(let count):
            return .openProjects(count: count)
        case .links(let count):
            guard youtubeEnabled else { return .none }
            if arrivalsDeferred { return parkedPlan(count: count, batchEnabled: batchEnabled) }
            return .transcribeLinks(count: count)
        case .media(let count), .mixed(let count):
            if arrivalsDeferred { return parkedPlan(count: count, batchEnabled: batchEnabled) }
            return batchEnabled ? .split(count: count) : .transcribeOnly(count: count)
        }
    }

    private static func parkedPlan(count: Int, batchEnabled: Bool) -> ZonePlan {
        batchEnabled ? .queueOnly(count: count) : .transcribeOnly(count: count)
    }
}
