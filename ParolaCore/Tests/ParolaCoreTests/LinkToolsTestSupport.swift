#if os(macOS)
import CryptoKit
import Foundation
import os
@testable import ParolaCore

/// Fake releases of yt-dlp and Deno, held in memory and served by URL, the way the installer meets GitHub's.
final class FakeReleases: LinkToolsNetwork {
    private struct State {
        var tags: [String: String] = [:]
        var files: [URL: Data] = [:]
        var requests: [URL] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let scratch: URL

    init(scratch: URL) {
        self.scratch = scratch
    }

    var requests: [URL] { state.withLock { $0.requests } }

    /// The requests made for one release asset, by its file name.
    func requests(for name: String) -> Int {
        requests.filter { $0.lastPathComponent == name }.count
    }

    /// Publishes a release whose checksum is that of `build`. `served` is what a download actually gets.
    func publish(_ tool: LinkTool, tag: String, build: Data, served: Data? = nil) throws {
        let release = tool.release
        let asset = tool == .deno ? try zip(deno: build) : build
        let sums: String
        switch tool {
        case .ytDlp:
            sums = "\(Self.sha256(Data("other".utf8)))  yt-dlp\n\(Self.sha256(asset))  \(release.asset)\n"
                + "\(Self.sha256(Data("zip".utf8)))  yt-dlp_macos.zip\n"
        case .deno:
            sums = "\(Self.sha256(asset))  \(release.asset)\n"
        }
        let servedAsset = try served.map { tool == .deno ? try zip(deno: $0) : $0 } ?? asset
        state.withLock { state in
            state.tags[release.repository] = tag
            state.files[release.assetURL(tag: tag)] = servedAsset
            state.files[release.checksumURL(tag: tag)] = Data(sums.utf8)
        }
    }

    /// A tool that prints `output` for `--version`, like the real ones do.
    static func script(printing output: String, exitStatus: Int = 0) -> Data {
        Data("#!/bin/sh\necho '\(output)'\nexit \(exitStatus)\n".utf8)
    }

    static func denoScript(version: String) -> Data {
        script(printing: "deno \(version) (stable, release, aarch64-apple-darwin)")
    }

    func latestTag(of repository: String) async throws -> String {
        guard let tag = state.withLock({ $0.tags[repository] }) else { throw LinkToolsFailure.unreachable }
        return tag
    }

    func download(
        _ url: URL, to file: URL, progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let data = state.withLock { state -> Data? in
            state.requests.append(url)
            return state.files[url]
        }
        guard let data else { throw LinkToolsFailure.refused(httpStatus: 404) }
        try data.write(to: file)
        progress(Int64(data.count), Int64(data.count))
    }

    /// A Deno archive: `deno` at the top with a sibling and a folder beside it, as the real one is laid out.
    private func zip(deno: Data) throws -> Data {
        let folder = scratch.appending(path: "zip-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try deno.write(to: folder.appending(path: "deno"))
        try Data("not the runtime".utf8).write(to: folder.appending(path: "denort"))
        let archive = scratch.appending(path: "deno-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: archive) }
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", folder.path, archive.path]
        try ditto.run()
        ditto.waitUntilExit()
        return try Data(contentsOf: archive)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// A scratch folder with a Tools folder inside it, removed when the test is done.
final class LinkToolsScratch {
    let root: URL
    let folder: LinkToolsFolder

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "parola-link-tools-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        folder = LinkToolsFolder(root: root.appending(path: "Tools", directoryHint: .isDirectory))
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    /// Every file under the Tools folder that the system would run.
    func executableFiles() -> [String] {
        guard let walker = FileManager.default.enumerator(at: folder.root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return []
        }
        return walker.compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
            .filter { FileManager.default.isExecutableFile(atPath: $0.path) }
            .map(\.lastPathComponent)
    }

    func stagingFolders() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.root.path)) ?? []).filter { $0.hasPrefix(".staging-") }
    }

    func installer(_ network: some LinkToolsNetwork, now: @escaping @Sendable () -> Date = { Date() }) -> LinkToolsInstaller {
        LinkToolsInstaller(folder: folder, network: network, probeBudget: .seconds(30), now: now)
    }
}
#endif
