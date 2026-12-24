import CryptoKit
import Foundation

/// Minimal HuggingFace snapshot downloader for non-WhisperKit engines.
/// Fetches the file tree for a public repo, downloads each file with a per-file
/// progress aggregate, and writes to `destination/<filename>`. Until every file has landed a
/// `.parola-download.json` sidecar says which ones have, and `.parola-parts` holds the one under
/// way, so the next attempt goes on from there. A file already in place that matches the listing
/// is kept, which makes a download over a damaged or older install fetch only what differs.
package enum HuggingFaceDownloader {
    package static let sidecarFilename = ".parola-download.json"
    static let revisionFilename = ".parola-revision"
    /// The files a finished download left, with their sizes, so one that goes missing later is noticed.
    static let manifestFilename = ".parola-files.json"
    static let partsDirectoryName = ".parola-parts"

    /// `include` keeps the files it names, relative to `subpath`: a folder when an entry ends in "/", else one file.
    package static func snapshot(
        repo: String,
        subpath: String?,
        include: [String]? = nil,
        destination: URL,
        revision: String = "main",
        urlSession: URLSession = .shared,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        var files = try await listFiles(repo: repo, path: subpath, revision: revision, urlSession: urlSession)
        if let include {
            let named = try included(
                files.map { ListedFile(path: $0.relativeName, relativeName: $0.relativeName, size: $0.size, expectedSHA256: nil, blobID: nil) },
                by: include, repo: repo, revision: revision
            )
            let kept = Set(named.map(\.relativeName))
            files = files.filter { kept.contains($0.relativeName) }
        }
        guard !files.isEmpty else {
            ParolaLog.error(.models, "repo listing was empty")
            throw ParolaError.modelDownloadFailed(repo, underlying: "No files listed for repo")
        }

        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let sidecarURL = destination.appendingPathComponent(sidecarFilename)
        try await fetch(
            files,
            repo: repo,
            revision: revision,
            into: destination,
            sidecar: resumableSidecar(at: sidecarURL, in: destination, repo: repo, revision: revision),
            urlSession: urlSession,
            progress: progress
        )
        try finish(at: destination)
    }

    /// Downloads the files of `repo` at commit `revision` that `include` names (a subtree when an entry ends in "/", else one file) to their repo paths under `destination`, then marks it with the revision.
    package static func snapshot(
        repo: String,
        revision: String,
        include: [String],
        to destination: URL,
        urlSession: URLSession = .shared,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        guard isCommitHash(revision) else {
            throw ParolaError.modelDownloadFailed(repo, underlying: "Revision \(revision) is not a commit hash")
        }
        guard !include.isEmpty else {
            throw ParolaError.modelDownloadFailed(repo, underlying: "Nothing to include")
        }
        if let bad = include.first(where: { !isPlainRepoPath($0) }) {
            throw ParolaError.modelDownloadFailed(repo, underlying: "Bad include path \(bad)")
        }
        let progress = progress.map(DownloadProgressGate.gating)
        do {
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let sidecarURL = destination.appendingPathComponent(sidecarFilename)
            let sidecar = resumableSidecar(at: sidecarURL, in: destination, repo: repo, revision: revision)
            let markerURL = destination.appendingPathComponent(revisionFilename)
            try sidecar.write(to: sidecarURL)
            if FileManager.default.fileExists(atPath: markerURL.path) {
                try FileManager.default.removeItem(at: markerURL)
            }
            let listed = try await listFiles(repo: repo, path: nil, revision: revision, urlSession: urlSession)
            try await fetch(
                included(listed, by: include, repo: repo, revision: revision),
                repo: repo,
                revision: revision,
                into: destination,
                sidecar: sidecar,
                urlSession: urlSession,
                progress: progress
            )
            try Data(revision.utf8).write(to: markerURL, options: .atomic)
            try finish(at: destination)
            progress?(1.0)
        } catch let error where isCancellation(error) {
            throw CancellationError()
        }
    }

    /// The revision a finished include-list download left at `destination`; nil while one is unfinished or none ever finished.
    package static func installedRevision(at destination: URL) -> String? {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.appendingPathComponent(sidecarFilename).path),
              let data = fm.contents(atPath: destination.appendingPathComponent(revisionFilename).path),
              let revision = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !revision.isEmpty
        else { return nil }
        return revision
    }

    /// Every file is in place: the sidecar becomes the list a later look at the folder is held against, and what only the
    /// earlier list named goes.
    private static func finish(at destination: URL) throws {
        let fm = FileManager.default
        let sidecarURL = destination.appendingPathComponent(sidecarFilename)
        let manifestURL = destination.appendingPathComponent(manifestFilename)
        let landed = try DownloadSidecar.read(at: sidecarURL).files
        if let earlier = try? DownloadSidecar.read(at: manifestURL) {
            for name in earlier.files.keys where landed[name] == nil && isPlainRepoPath(name) {
                try? fm.removeItem(at: destination.appendingPathComponent(name))
            }
            try fm.removeItem(at: manifestURL)
        }
        try fm.moveItem(at: sidecarURL, to: manifestURL)
        try? fm.removeItem(at: destination.appendingPathComponent(partsDirectoryName))
    }

    /// False when a file the finished download left is gone or shorter than it was. A folder from before the list was kept passes.
    package static func holdsEveryFile(at destination: URL) -> Bool {
        guard let manifest = try? DownloadSidecar.read(at: destination.appendingPathComponent(manifestFilename)) else { return true }
        return manifest.files.allSatisfy { name, record in
            fileSize(at: destination.appendingPathComponent(name)).map { $0 >= record.size } ?? false
        }
    }

    package static func isUnfinished(at destination: URL) -> Bool {
        FileManager.default.fileExists(atPath: destination.appendingPathComponent(sidecarFilename).path)
    }

    /// Why a folder that isn't a whole install still has something to go on from; nil when it holds nothing.
    package static func incompleteReason(at destination: URL) -> IncompleteModel.Reason? {
        if let sidecar = try? DownloadSidecar.read(at: destination.appendingPathComponent(sidecarFilename)) {
            if sidecar.repairs == true { return .damaged }
            return sidecar.files.isEmpty && !holdsParts(at: destination) ? nil : .interrupted
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: destination.path)) ?? []
        return names.contains { !$0.hasPrefix(".") } ? .damaged : nil
    }

    /// Whether a file that was under way when its download stopped has bytes here.
    package static func holdsParts(at destination: URL) -> Bool {
        let parts = destination.appendingPathComponent(partsDirectoryName, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parts.path)) ?? []
        return names.contains { (fileSize(at: parts.appendingPathComponent($0)) ?? 0) > 0 }
    }

    /// Marks the folder as under way before anything lands in it, unless an earlier try did.
    static func markStarted(at destination: URL, repo: String) throws {
        let sidecarURL = destination.appendingPathComponent(sidecarFilename)
        guard !FileManager.default.fileExists(atPath: sidecarURL.path) else { return }
        try freshSidecar(in: destination, repo: repo, revision: "main").write(to: sidecarURL)
    }

    /// Model files nobody marked as a download were the person's before it began.
    private static func freshSidecar(in destination: URL, repo: String, revision: String) -> DownloadSidecar {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: destination.path)) ?? []
        let holdsModel = names.contains { !$0.hasPrefix(".") && !ModelStore.modelMetadataFilenames.contains($0.lowercased()) }
        return DownloadSidecar(repo: repo, revision: revision, files: [:], repairs: holdsModel ? true : nil)
    }

    enum ListCheck: Equatable {
        /// Every file is the one that came down.
        case whole
        case failed
        /// The folder has no list of its files, or one without their checksums.
        case unknown
    }

    /// Holds a finished folder against the checksums its download left, and marks it for its next download to mend unless it is whole.
    static func check(_ destination: URL, repo: String, revision: String) throws -> ListCheck {
        let manifest = try? DownloadSidecar.read(at: destination.appendingPathComponent(manifestFilename))
        var passed: [String: DownloadSidecar.FileRecord] = [:]
        var result = manifest == nil ? ListCheck.unknown : .whole
        for (name, record) in manifest?.files ?? [:] {
            switch try matches(destination.appendingPathComponent(name), record) {
            case true?: passed[name] = record
            case false?: result = .failed
            case nil: if result == .whole { result = .unknown }
            }
        }
        guard result != .whole else { return .whole }
        try DownloadSidecar(repo: repo, revision: revision, files: passed, repairs: true, nothingFailed: result == .unknown)
            .write(to: destination.appendingPathComponent(sidecarFilename))
        return result
    }

    /// Nil when the record holds no checksum to go by.
    private static func matches(_ file: URL, _ record: DownloadSidecar.FileRecord) throws -> Bool? {
        guard fileSize(at: file) == record.size else { return false }
        if let sha256 = record.sha256 { return try sha256Hex(of: file).caseInsensitiveCompare(sha256) == .orderedSame }
        guard let blob = record.blob else { return nil }
        return (try? Data(contentsOf: file)).map { gitBlobID(of: $0) == blob } ?? false
    }

    /// Removes what a download given up on had fetched. A folder that held a model before stays, and one whose check had found nothing
    /// wrong reads as installed again.
    package static func discardUnfinished(at destination: URL) throws {
        let fm = FileManager.default
        let sidecarURL = destination.appendingPathComponent(sidecarFilename)
        guard let sidecar = try? DownloadSidecar.read(at: sidecarURL) else { return }
        guard sidecar.repairs == true else {
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            return
        }
        let parts = destination.appendingPathComponent(partsDirectoryName)
        if fm.fileExists(atPath: parts.path) { try fm.removeItem(at: parts) }
        guard sidecar.nothingFailed == true else { return }
        if isCommitHash(sidecar.revision) {
            try Data(sidecar.revision.utf8).write(to: destination.appendingPathComponent(revisionFilename), options: .atomic)
        }
        try fm.removeItem(at: sidecarURL)
    }

    /// A download left by another revision is dropped with the files it recorded, so a pin bump never resumes into a mixed install.
    /// What a repair recorded was the person's, and is held against the new listing instead.
    private static func resumableSidecar(
        at url: URL,
        in destination: URL,
        repo: String,
        revision: String
    ) -> DownloadSidecar {
        guard let existing = try? DownloadSidecar.read(at: url) else { return freshSidecar(in: destination, repo: repo, revision: revision) }
        guard existing.revision != revision else { return existing }
        if existing.repairs != true {
            for name in existing.files.keys where isPlainRepoPath(name) {
                try? FileManager.default.removeItem(at: destination.appendingPathComponent(name))
            }
        }
        return DownloadSidecar(repo: repo, revision: revision, files: [:], repairs: existing.repairs, nothingFailed: existing.nothingFailed)
    }

    private static func fetch(
        _ files: [ListedFile],
        repo: String,
        revision: String,
        into destination: URL,
        sidecar: DownloadSidecar,
        urlSession: URLSession,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        var sidecar = sidecar
        let sidecarURL = destination.appendingPathComponent(sidecarFilename)
        let parts = destination.appendingPathComponent(partsDirectoryName, isDirectory: true)
        let totalBytes = files.reduce(Int64(0)) { $0 + ($1.size ?? 0) }
        var landedBytes = Int64(0), heldBytes = Int64(0)
        var missing: [ListedFile] = []
        let earlier = sidecar.files
        sidecar.files = [:]
        for entry in files {
            try Task.checkCancellation()
            let localURL = destination.appendingPathComponent(entry.relativeName)
            let size = fileSize(at: localURL)
            if let record = earlier[entry.relativeName], entry.matches(record), let size, size == record.size {
                sidecar.files[entry.relativeName] = record
                landedBytes += size
            } else if let size, try isWhole(localURL, as: entry) {
                sidecar.files[entry.relativeName] = entry.record(size: size)
                landedBytes += size
            } else {
                missing.append(entry)
                heldBytes += fileSize(at: parts.appendingPathComponent(partName(of: entry, revision: revision))) ?? 0
            }
        }
        if !missing.isEmpty { sidecar.nothingFailed = nil }
        try sidecar.write(to: sidecarURL)
        if totalBytes > 0 { progress?(min(1.0, Double(landedBytes + heldBytes) / Double(totalBytes))) }

        for entry in missing {
            try Task.checkCancellation()
            let localURL = destination.appendingPathComponent(entry.relativeName)
            // The bytes held for the files after this one count from the start, so the bar never steps back.
            heldBytes -= fileSize(at: parts.appendingPathComponent(partName(of: entry, revision: revision))) ?? 0
            try await fetch(
                entry, repo: repo, revision: revision, to: localURL, through: parts, finished: sidecar.files.count, urlSession: urlSession
            ) { [settled = landedBytes + heldBytes] written in
                guard totalBytes > 0 else { return }
                progress?(min(1.0, Double(settled + written) / Double(totalBytes)))
            }
            let size = fileSize(at: localURL) ?? entry.size ?? 0
            landedBytes += size
            sidecar.files[entry.relativeName] = entry.record(size: size)
            try sidecar.write(to: sidecarURL)
            if totalBytes > 0 { progress?(min(1.0, Double(landedBytes + heldBytes) / Double(totalBytes))) }
        }
    }

    /// Fetches one file through its part, checks it and moves it into place. Nothing that fails the check is ever put there.
    private static func fetch(
        _ entry: ListedFile, repo: String, revision: String, to localURL: URL, through parts: URL, finished: Int,
        urlSession: URLSession, onWritten: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: localURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: parts, withIntermediateDirectories: true)
        let part = parts.appendingPathComponent(partName(of: entry, revision: revision))
        let url = try resolveURL(repo: repo, path: entry.path, revision: revision)
        var wentOn = (fileSize(at: part) ?? 0) > 0
        while true {
            let answer: PartDownload.Answer
            do {
                answer = try await fetchFile(at: url, into: part, size: entry.size, urlSession: urlSession, onWritten: onWritten)
            } catch {
                // What a full disk has room for again is better given back than kept half done.
                if ModelDownloadFailure.isDiskFull(error) { try? fm.removeItem(at: parts) }
                throw error
            }
            guard (200..<300).contains(answer.status) else {
                ParolaLog.error(.models, "file download returned HTTP \(answer.status)", [.count: .int(finished)])
                throw ParolaError.modelDownloadFailed(
                    repo, underlying: ModelDownloadFailure.refusal("HTTP \(answer.status) for \(entry.path)", retryAfter: answer.retryAfter)
                )
            }
            guard let got = try mismatch(of: part, with: entry) else { break }
            ParolaLog.fault(.models, "checksum mismatch, file discarded", [.bytes: .bytes(fileSize(at: part) ?? 0)])
            try? fm.removeItem(at: part)
            // Bytes from two tries may not belong together, so the file gets one try from its start.
            guard wentOn else {
                throw ParolaError.modelChecksumMismatch(file: entry.relativeName, expected: entry.expectedSHA256 ?? "", got: got)
            }
            wentOn = false
        }
        if let expected = entry.size, let size = fileSize(at: part), size != expected {
            ParolaLog.error(.models, "short file rejected", [.bytes: .bytes(size)])
            try? fm.removeItem(at: part)
            throw ParolaError.modelDownloadFailed(repo, underlying: "Short file \(entry.relativeName): \(size)/\(expected) bytes")
        }
        try install(from: part, to: localURL)
    }

    /// The part's checksum when the listing names another; nil when they agree or the listing names none.
    private static func mismatch(of part: URL, with entry: ListedFile) throws -> String? {
        guard let expected = entry.expectedSHA256 else { return nil }
        let got = try sha256Hex(of: part)
        return got.caseInsensitiveCompare(expected) == .orderedSame ? nil : got
    }

    /// Whether the file in place is the listed one, so it needn't come down again. One that isn't stays until its replacement has landed.
    private static func isWhole(_ file: URL, as entry: ListedFile) throws -> Bool {
        guard let size = fileSize(at: file) else { return false }
        if size == entry.size {
            if let expected = entry.expectedSHA256 {
                if try sha256Hex(of: file).caseInsensitiveCompare(expected) == .orderedSame { return true }
            } else if let expected = entry.blobID, let data = try? Data(contentsOf: file), gitBlobID(of: data) == expected {
                return true
            }
        }
        return false
    }

    /// Named for the exact file, so a part never goes on as another revision's.
    private static func partName(of entry: ListedFile, revision: String) -> String {
        hex(SHA256.hash(data: Data("\(revision)/\(entry.path)/\(entry.expectedSHA256 ?? entry.blobID ?? "")".utf8)))
    }

    /// A lost connection goes on at once while bytes keep coming; one that brings none is tried three times.
    static func fetchFile(
        at url: URL, into part: URL, size: Int64?, urlSession: URLSession, onWritten: @escaping @Sendable (Int64) -> Void
    ) async throws -> PartDownload.Answer {
        var triesLeft = 3
        while true {
            let before = fileSize(at: part) ?? 0
            if let size, size > 0, before == size { return PartDownload.Answer(status: 200) }
            if let size, before > size { try? FileManager.default.removeItem(at: part) }
            var lost: URLError?
            do {
                let answer = try await PartDownload.run(url, into: part, session: urlSession, onWritten: onWritten)
                if answer.status == 416 {
                    try? FileManager.default.removeItem(at: part)
                } else if !(200..<300).contains(answer.status) || size == nil || (fileSize(at: part) ?? 0) >= size ?? 0 {
                    return answer
                }
            } catch let error as URLError where error.code == .networkConnectionLost || error.code == .timedOut {
                lost = error
            }
            let gained = (fileSize(at: part) ?? 0) > before
            if lost?.code == .timedOut, !gained, let lost { throw lost }
            triesLeft = gained ? 3 : triesLeft - 1
            guard triesLeft > 0 else {
                if let lost { throw lost }
                return PartDownload.Answer(status: 200)
            }
        }
    }

    private static func included(
        _ files: [ListedFile],
        by include: [String],
        repo: String,
        revision: String
    ) throws -> [ListedFile] {
        let candidates = files.filter { isPlainRepoPath($0.path) }
        for item in include where !candidates.contains(where: { matches($0.path, item) }) {
            ParolaLog.error(.models, "include path matched no file in the listing")
            throw ParolaError.modelDownloadFailed(repo, underlying: "No \(item) at revision \(revision)")
        }
        return candidates.filter { file in include.contains { matches(file.path, $0) } }
    }

    private static func matches(_ path: String, _ item: String) -> Bool {
        item.hasSuffix("/") ? path.hasPrefix(item) : path == item
    }

    private static func isPlainRepoPath(_ path: String) -> Bool {
        let trimmed = path.hasSuffix("/") ? path.dropLast() : Substring(path)
        guard !trimmed.isEmpty else { return false }
        return trimmed.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func isCommitHash(_ revision: String) -> Bool {
        revision.count == 40 && revision.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    private static func fileSize(at url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? Int64
    }

    /// The name git gives a file's contents, which the listing carries for the small files that have no checksum.
    static func gitBlobID(of data: Data) -> String {
        hex(Insecure.SHA1.hash(data: Data("blob \(data.count)\0".utf8) + data))
    }

    private static func hex(_ digest: some Sequence<UInt8>) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private struct LFSMeta: Decodable {
        let oid: String
    }

    private struct TreeEntry: Decodable {
        let type: String
        let path: String
        let size: Int64?
        let oid: String?
        let lfs: LFSMeta?
    }

    private struct ListedFile {
        let path: String
        let relativeName: String
        let size: Int64?
        let expectedSHA256: String?
        /// Git's name for the contents, for a file the listing gives no checksum.
        let blobID: String?

        /// Whether `record` was made of the very file listed today. A repository can change between two tries.
        func matches(_ record: DownloadSidecar.FileRecord) -> Bool {
            guard record.complete, size == nil || size == record.size else { return false }
            if let expectedSHA256 { return record.sha256?.caseInsensitiveCompare(expectedSHA256) == .orderedSame }
            return blobID == nil || record.blob == blobID
        }

        func record(size: Int64) -> DownloadSidecar.FileRecord {
            .init(size: size, sha256: expectedSHA256, blob: blobID, complete: true)
        }
    }

    private static func listFiles(
        repo: String,
        path: String?,
        revision: String,
        urlSession: URLSession = .shared
    ) async throws -> [ListedFile] {
        try RealDownloads.requireAllowed(for: repo, over: urlSession)
        let basePath = path.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 } ?? ""
        let endpoint = makeTreeURL(repo: repo, path: basePath, revision: revision)

        var entries: [TreeEntry] = []
        var cursor: String?
        var seenCursors: Set<String> = []
        repeat {
            try Task.checkCancellation()
            guard let page = treePageURL(endpoint, cursor: cursor) else {
                throw ParolaError.modelDownloadFailed(repo, underlying: "Bad tree page cursor")
            }
            let (data, response) = try await urlSession.data(for: .download(page))
            let http = response as? HTTPURLResponse
            guard let status = http?.statusCode, (200..<300).contains(status) else {
                throw ParolaError.modelDownloadFailed(
                    repo, underlying: ModelDownloadFailure.refusal("Tree HTTP \(http?.statusCode ?? -1)", retryAfter: http.flatMap(ModelDownloadFailure.retryAfter))
                )
            }
            guard let listed = try? JSONDecoder().decode([TreeEntry].self, from: data) else {
                throw ParolaError.modelDownloadFailed(repo, underlying: FixedFailureText.downloadIntercepted)
            }
            entries += listed
            cursor = try nextPageCursor(of: response, repo: repo)
            if let cursor, !seenCursors.insert(cursor).inserted {
                throw ParolaError.modelDownloadFailed(repo, underlying: "Tree listing repeats a page")
            }
        } while cursor != nil

        // The tree request is recursive=true, so nested files are already in this listing;
        // recursing into "directory" entries would double-count every nested file.
        return entries
            .filter { $0.type == "file" }
            .map { entry in
                ListedFile(
                    path: entry.path,
                    relativeName: entry.path.deletingPathPrefix(basePath.isEmpty ? "" : basePath + "/"),
                    size: entry.size,
                    expectedSHA256: entry.lfs.flatMap(extractSHA256),
                    blobID: entry.lfs == nil ? entry.oid : nil
                )
            }
    }

    // The tree API serves `oid` as bare hex; older payloads carried a "sha256:" prefix.
    private static func extractSHA256(from lfs: LFSMeta) -> String? {
        let oid = lfs.oid.hasPrefix("sha256:") ? String(lfs.oid.dropFirst("sha256:".count)) : lfs.oid
        guard oid.count == 64, oid.allSatisfy(\.isHexDigit) else { return nil }
        return oid
    }

    private static func makeTreeURL(repo: String, path: String, revision: String) -> URL {
        var components = URLComponents(string: "https://huggingface.co/api/models/\(repo)/tree/\(revision)")!
        if !path.isEmpty {
            components.path += "/" + path
        }
        components.queryItems = [URLQueryItem(name: "recursive", value: "true")]
        return components.url!
    }

    private static func treePageURL(_ endpoint: URL, cursor: String?) -> URL? {
        guard let cursor else { return endpoint }
        return URL(string: endpoint.absoluteString + "&cursor=" + cursor)
    }

    /// The tree API pages a long listing through a `Link: <…&cursor=…>; rel="next"` header.
    private static func nextPageCursor(of response: URLResponse, repo: String) throws -> String? {
        guard let links = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Link"),
              let next = links.split(separator: ",").first(where: {
                  $0.replacingOccurrences(of: "\"", with: "").contains("rel=next")
              })
        else { return nil }
        let target = next.drop { $0 != "<" }.dropFirst().prefix { $0 != ">" }
        guard let cursor = URLComponents(string: String(target))?
            .percentEncodedQueryItems?.first(where: { $0.name == "cursor" })?.value,
            !cursor.isEmpty
        else {
            throw ParolaError.modelDownloadFailed(repo, underlying: "Tree listing has a next page without a cursor")
        }
        return cursor
    }

    private static func resolveURL(repo: String, path: String, revision: String) throws -> URL {
        guard let url = URL(string: "https://huggingface.co/\(repo)/resolve/\(revision)/\(path)") else {
            throw ParolaError.modelDownloadFailed(repo, underlying: "Bad URL for \(path)")
        }
        return url
    }

    /// Lands a freshly downloaded temp file at its destination, overwriting any prior copy.
    /// Falls back to copy+delete when `moveItem` can't rename across volumes (EXDEV), which
    /// happens when the model store is on a different volume than the system temp dir.
    static func install(from tmp: URL, to localURL: URL) throws {
        try? FileManager.default.removeItem(at: localURL)
        do {
            try FileManager.default.moveItem(at: tmp, to: localURL)
        } catch {
            try FileManager.default.copyItem(at: tmp, to: localURL)
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        let chunkSize = 1 << 20
        while true {
            try Task.checkCancellation()
            let more = autoreleasepool { () -> Bool in
                let chunk = handle.readData(ofLength: chunkSize)
                guard !chunk.isEmpty else { return false }
                hasher.update(data: chunk)
                return true
            }
            if !more { break }
        }
        return hex(hasher.finalize())
    }
}

package struct DownloadSidecar: Codable, Equatable, Sendable {
    package struct FileRecord: Codable, Equatable, Sendable {
        package var size: Int64
        package var sha256: String?
        /// Git's name for the contents, for a file the listing gives no checksum.
        package var blob: String?
        package var complete: Bool

        package init(size: Int64, sha256: String?, blob: String? = nil, complete: Bool) {
            self.size = size
            self.sha256 = sha256
            self.blob = blob
            self.complete = complete
        }
    }

    package var repo: String
    package var revision: String
    package var files: [String: FileRecord]
    /// The folder held a model before, damaged or of an earlier revision, so giving up leaves it there.
    package var repairs: Bool?
    /// The model read as installed when its check began, and no file has failed since, so giving up makes it read so again.
    package var nothingFailed: Bool?

    package init(
        repo: String, revision: String, files: [String: FileRecord], repairs: Bool? = nil, nothingFailed: Bool? = nil
    ) {
        self.repo = repo
        self.revision = revision
        self.files = files
        self.repairs = repairs
        self.nothingFailed = nothingFailed
    }

    package static func read(at url: URL) throws -> DownloadSidecar {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(DownloadSidecar.self, from: data)
    }

    package func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try data.write(to: url, options: .atomic)
    }
}

private extension String {
    func deletingPathPrefix(_ prefix: String) -> String {
        guard !prefix.isEmpty, hasPrefix(prefix) else { return self }
        return String(dropFirst(prefix.count))
    }
}

/// Bridges `URLSessionDownloadDelegate` byte-level progress callbacks into a Swift closure.
/// Safe: immutable `let` closures, no mutable state — they may be called from any thread.
final class ProgressTrackingDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (_ written: Int64, _ expected: Int64) -> Void
    private let allowsRedirect: @Sendable (URL) -> Bool

    /// A redirect `allowsRedirect` refuses is not followed: the task ends with the redirect's own response.
    init(
        allowsRedirect: @escaping @Sendable (URL) -> Bool,
        onProgress: @escaping @Sendable (_ written: Int64, _ expected: Int64) -> Void
    ) {
        self.onProgress = onProgress
        self.allowsRedirect = allowsRedirect
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let target = request.url, allowsRedirect(target) else { return nil }
        return request
    }
}
