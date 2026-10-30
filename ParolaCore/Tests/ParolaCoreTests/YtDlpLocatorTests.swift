#if os(macOS)
import Foundation
import Testing
@testable import ParolaCore

@Suite("yt-dlp locator order", .timeLimit(.minutes(1)))
struct YtDlpLocatorTests {
    /// A Mac in a temporary folder: a `bin` for the user's own yt-dlp, and Parola's Tools folder.
    private struct Mac {
        let scratch: LinkToolsScratch
        let bin: URL

        var folder: LinkToolsFolder { scratch.folder }
        var locator: YtDlpLocator { YtDlpLocator(folder: folder, systemDirectories: [bin.path]) }
        var systemCopy: String { bin.appending(path: "yt-dlp").path }

        init() throws {
            scratch = try LinkToolsScratch()
            bin = scratch.root.appending(path: "bin", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        }

        func installSystemCopy(_ script: Data) throws {
            try write(script, to: bin.appending(path: "yt-dlp"))
        }

        /// Parola's two tools as an install leaves them. `denoRecorded` and `denoOnDisk` take its Deno away.
        func installParolaCopy(denoRecorded: Bool = true, denoOnDisk: Bool = true) throws {
            try FileManager.default.createDirectory(at: folder.unit(for: .ytDlp), withIntermediateDirectories: true)
            try write(FakeReleases.script(printing: "2026.10.21"), to: folder.file(for: .ytDlp))
            if denoOnDisk { try write(FakeReleases.denoScript(version: "2.9.8"), to: folder.file(for: .deno)) }
            var manifest = LinkToolsManifest()
            manifest[.ytDlp] = entry(tag: "2026.10.21", asset: "yt-dlp_macos.zip")
            if denoRecorded { manifest[.deno] = entry(tag: "v2.9.8", asset: "deno-aarch64-apple-darwin.zip") }
            try folder.write(manifest)
        }

        private func entry(tag: String, asset: String) -> LinkToolsManifest.Entry {
            LinkToolsManifest.Entry(tag: tag, asset: asset, sha256: "00", size: 1, installedAt: Date())
        }

        private func write(_ script: Data, to url: URL) throws {
            try script.write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
    }

    @Test("a system copy that runs comes before Parola's")
    func workingSystemCopyWins() async throws {
        let mac = try Mac()
        try mac.installSystemCopy(FakeReleases.script(printing: "2026.01.01"))
        try mac.installParolaCopy()

        let tool = await mac.locator.locateWorking()

        #expect(tool?.origin == .system)
        #expect(tool?.path == mac.systemCopy)
        #expect(tool?.version?.text == "2026.01.01")
        #expect(tool?.arguments == [])
        #expect(tool?.environment["DENO_DIR"] == nil)
    }

    @Test("a system copy that exits with an error is skipped for Parola's, which is told where its Deno and cache are")
    func brokenSystemCopyIsSkipped() async throws {
        let mac = try Mac()
        try mac.installSystemCopy(FakeReleases.script(printing: "broken", exitStatus: 1))
        try mac.installParolaCopy()
        #expect(mac.locator.locate()?.origin == .system)

        let tool = await mac.locator.locateWorking()

        #expect(tool?.origin == .parola)
        #expect(tool?.path == mac.folder.file(for: .ytDlp).path)
        #expect(tool?.version?.text == "2026.10.21")
        #expect(tool?.arguments == [
            "--js-runtimes", "deno:\(mac.folder.file(for: .deno).path)", "--cache-dir", mac.folder.ytDlpCache.path,
        ])
        #expect(tool?.environment["DENO_DIR"] == mac.folder.denoCache.path)
        #expect(tool?.environment["DENO_NO_UPDATE_CHECK"] == "1")
        #expect(mac.locator.locate()?.origin == .parola)
    }

    enum MissingDeno: CaseIterable {
        case notRecorded
        case notOnDisk
    }

    @Test("Parola's yt-dlp is not used without its Deno", arguments: MissingDeno.allCases)
    func parolaCopyNeedsItsDeno(missing: MissingDeno) async throws {
        let mac = try Mac()
        try mac.installParolaCopy(denoRecorded: missing != .notRecorded, denoOnDisk: missing != .notOnDisk)

        #expect(mac.locator.locate() == nil)
        let tool = await mac.locator.locateWorking()
        #expect(tool == nil)
    }

    @Test("with nothing usable on the Mac there is nothing to locate")
    func nothingUsable() async throws {
        let empty = try Mac()
        #expect(empty.locator.locate() == nil)
        let none = await empty.locator.locateWorking()
        #expect(none == nil)

        let broken = try Mac()
        try broken.installSystemCopy(FakeReleases.script(printing: "broken", exitStatus: 1))
        let skipped = await broken.locator.locateWorking()
        #expect(skipped == nil)
        #expect(broken.locator.locate() == nil)
    }

    @Test("a copy that resolves into the Tools folder is Parola's, wherever it was found")
    func symlinkIntoTheToolsFolder() async throws {
        let mac = try Mac()
        try mac.installParolaCopy()
        try FileManager.default.createSymbolicLink(
            atPath: mac.systemCopy, withDestinationPath: mac.folder.file(for: .ytDlp).path
        )

        let tool = await mac.locator.locateWorking()

        #expect(tool?.origin == .parola)
        #expect(tool?.path == mac.systemCopy)
        #expect(YtDlpUpdateRoute(ytDlpPath: mac.systemCopy, folder: mac.folder) == .parola)
    }
}
#endif
