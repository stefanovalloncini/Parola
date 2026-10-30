#if os(macOS)
import Foundation
import os
import Testing
@testable import ParolaCore

@Suite("Link tools installer", .timeLimit(.minutes(1)))
struct LinkToolsInstallerTests {
    private static let ytDlpV1 = FakeReleases.script(printing: "2026.10.21")
    private static let ytDlpV2 = FakeReleases.script(printing: "2026.11.02")
    private static let denoV1 = FakeReleases.denoScript(version: "2.9.8")

    private func failure(of operation: () async throws -> Void) async -> LinkToolsFailure? {
        do {
            try await operation()
        } catch let failure as LinkToolsFailure {
            return failure
        } catch {
            Issue.record("expected a link tools failure, got \(error)")
        }
        return nil
    }

    private func fileBytes(_ url: URL) -> Data? {
        try? Data(contentsOf: url)
    }

    @Test("a first setup installs both tools, runs them once and records their checksums")
    func firstSetup() async throws {
        let scratch = try LinkToolsScratch()
        let releases = FakeReleases(scratch: scratch.root)
        try releases.publish(.ytDlp, tag: "2026.10.21", build: Self.ytDlpV1)
        try releases.publish(.deno, tag: "v2.9.8", build: Self.denoV1)
        let reports = OSAllocatedUnfairLock<[LinkToolsProgress]>(initialState: [])

        try await scratch.installer(releases).setUp { report in reports.withLock { $0.append(report) } }

        let status = scratch.folder.status()
        #expect(status.isComplete)
        #expect(status.ytDlpTag == "2026.10.21")
        #expect(status.denoTag == "v2.9.8")
        #expect(fileBytes(scratch.folder.file(for: .ytDlp)) == Self.ytDlpV1)
        #expect(fileBytes(scratch.folder.file(for: .deno)) == Self.denoV1)
        let manifest = scratch.folder.manifest()
        #expect(manifest[.ytDlp]?.sha256 == FakeReleases.sha256(Self.ytDlpV1))
        #expect(manifest[.deno]?.sha256 == FakeReleases.sha256(Self.denoV1))
        #expect(manifest[.deno]?.asset == "deno-aarch64-apple-darwin.zip")
        #expect(manifest[.ytDlp]?.asset == "yt-dlp_macos.zip")
        #expect(fileBytes(scratch.folder.unit(for: .ytDlp).appending(path: "_internal/library.so")) == Data("a library".utf8))
        #expect(Set(scratch.executableFiles()) == ["yt-dlp_macos", "deno"])
        #expect(scratch.stagingFolders().isEmpty)
        let seen = reports.withLock { $0 }
        #expect(seen.map(\.tool).contains(.ytDlp) && seen.map(\.tool).contains(.deno))
        #expect(seen.allSatisfy { $0.steps == 2 })
    }

    @Test("a checksum mismatch on a first setup leaves nothing to run, no staging and no record")
    func mismatchOnFirstSetup() async throws {
        let scratch = try LinkToolsScratch()
        let releases = FakeReleases(scratch: scratch.root)
        try releases.publish(.ytDlp, tag: "2026.10.21", build: Self.ytDlpV1, served: FakeReleases.script(printing: "tampered"))
        try releases.publish(.deno, tag: "v2.9.8", build: Self.denoV1)

        let thrown = await failure { try await scratch.installer(releases).setUp() }

        #expect(thrown == .checksumMismatch(.ytDlp))
        #expect(scratch.executableFiles().isEmpty)
        #expect(scratch.stagingFolders().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: scratch.folder.manifestFile.path))
        #expect(!scratch.folder.status().isComplete)
    }

    @Test("a checksum mismatch on an update leaves the old copy as it was, still runnable and still recorded")
    func mismatchOnUpdate() async throws {
        let scratch = try LinkToolsScratch()
        let releases = FakeReleases(scratch: scratch.root)
        try releases.publish(.ytDlp, tag: "2026.10.21", build: Self.ytDlpV1)
        try releases.publish(.deno, tag: "v2.9.8", build: Self.denoV1)
        let installer = scratch.installer(releases)
        try await installer.setUp()
        let recorded = try Data(contentsOf: scratch.folder.manifestFile)

        try releases.publish(.ytDlp, tag: "2026.11.02", build: Self.ytDlpV2, served: FakeReleases.script(printing: "tampered"))
        let thrown = await failure { try await installer.update() }

        #expect(thrown == .checksumMismatch(.ytDlp))
        #expect(fileBytes(scratch.folder.file(for: .ytDlp)) == Self.ytDlpV1)
        #expect(FileManager.default.isExecutableFile(atPath: scratch.folder.file(for: .ytDlp).path))
        #expect(try Data(contentsOf: scratch.folder.manifestFile) == recorded)
        #expect(scratch.folder.manifest()[.ytDlp]?.tag == "2026.10.21")
        #expect(scratch.stagingFolders().isEmpty)
        #expect(Set(scratch.executableFiles()) == ["yt-dlp_macos", "deno"])
    }

    @Test("a download that checks out but doesn't start is never installed")
    func downloadThatDoesNotRun() async throws {
        let scratch = try LinkToolsScratch()
        let releases = FakeReleases(scratch: scratch.root)
        try releases.publish(.ytDlp, tag: "2026.10.21", build: FakeReleases.script(printing: "broken", exitStatus: 1))
        try releases.publish(.deno, tag: "v2.9.8", build: Self.denoV1)

        let thrown = await failure { try await scratch.installer(releases).setUp() }

        #expect(thrown == .doesNotRun(.ytDlp))
        #expect(scratch.executableFiles().isEmpty)
        #expect(scratch.stagingFolders().isEmpty)
    }

    @Test("setting up again fetches only the tool that failed, and a copy that no longer matches its record is fetched anew")
    func setUpFetchesOnlyWhatIsMissing() async throws {
        let scratch = try LinkToolsScratch()
        let releases = FakeReleases(scratch: scratch.root)
        try releases.publish(.ytDlp, tag: "2026.10.21", build: Self.ytDlpV1)
        try releases.publish(.deno, tag: "v2.9.8", build: Self.denoV1, served: FakeReleases.denoScript(version: "tampered"))
        let installer = scratch.installer(releases)

        let thrown = await failure { try await installer.setUp() }
        #expect(thrown == .checksumMismatch(.deno))
        #expect(!scratch.folder.status().isComplete)
        #expect(scratch.folder.manifest()[.ytDlp] != nil)

        try releases.publish(.deno, tag: "v2.9.8", build: Self.denoV1)
        try await installer.setUp()
        #expect(scratch.folder.status().isComplete)
        #expect(releases.requests(for: "yt-dlp_macos.zip") == 1)
        #expect(releases.requests(for: "deno-aarch64-apple-darwin.zip") == 2)

        try Data("changed".utf8).write(to: scratch.folder.file(for: .ytDlp))
        try await installer.setUp()
        #expect(fileBytes(scratch.folder.file(for: .ytDlp)) == Self.ytDlpV1)
        #expect(releases.requests(for: "yt-dlp_macos.zip") == 2)
        #expect(releases.requests(for: "deno-aarch64-apple-darwin.zip") == 2)
    }

    @Test("an update installs a newer yt-dlp and ignores a new Deno patch release")
    func updatePolicy() async throws {
        let scratch = try LinkToolsScratch()
        let releases = FakeReleases(scratch: scratch.root)
        try releases.publish(.ytDlp, tag: "2026.10.21", build: Self.ytDlpV1)
        try releases.publish(.deno, tag: "v2.9.8", build: Self.denoV1)
        let installer = scratch.installer(releases)
        try await installer.setUp()

        try releases.publish(.ytDlp, tag: "2026.11.02", build: Self.ytDlpV2)
        try releases.publish(.deno, tag: "v2.9.9", build: FakeReleases.denoScript(version: "2.9.9"))
        let offered = try await installer.checkForUpdates()
        #expect(offered == LinkToolsInstaller.Updates(ytDlp: "2026.11.02", deno: nil))

        try await installer.update()
        #expect(fileBytes(scratch.folder.file(for: .ytDlp)) == Self.ytDlpV2)
        #expect(scratch.folder.manifest()[.ytDlp]?.tag == "2026.11.02")
        #expect(scratch.folder.manifest()[.deno]?.tag == "v2.9.8")

        try releases.publish(.deno, tag: "v2.10.0", build: FakeReleases.denoScript(version: "2.10.0"))
        let minor = try await installer.checkForUpdates()
        #expect(minor == LinkToolsInstaller.Updates(ytDlp: nil, deno: "v2.10.0"))
    }

    enum UnsafeArchive: CaseIterable {
        case symlinkPointingOut
        case parentPath
        case absolutePath

        var archive: Data {
            let program = (name: "yt-dlp_macos", mode: UInt32(0o100755), content: LinkToolsInstallerTests.ytDlpV2)
            switch self {
            case .symlinkPointingOut:
                return FakeReleases.rawZip([program, (name: "_internal/lib", mode: 0o120777, content: Data("/etc/passwd".utf8))])
            case .parentPath:
                return FakeReleases.rawZip([program, (name: "../escaped", mode: 0o100644, content: Data("x".utf8))])
            case .absolutePath:
                return FakeReleases.rawZip([program, (name: "/tmp/escaped", mode: 0o100644, content: Data("x".utf8))])
            }
        }
    }

    @Test("an archive with a symlink, a .. path or an absolute path is refused whole, and the old copy keeps working", arguments: UnsafeArchive.allCases)
    func unsafeArchiveIsRefused(kind: UnsafeArchive) async throws {
        let scratch = try LinkToolsScratch()
        let releases = FakeReleases(scratch: scratch.root)
        try releases.publish(.ytDlp, tag: "2026.10.21", build: Self.ytDlpV1)
        try releases.publish(.deno, tag: "v2.9.8", build: Self.denoV1)
        let installer = scratch.installer(releases)
        try await installer.setUp()
        let recorded = try Data(contentsOf: scratch.folder.manifestFile)

        let archive = kind.archive
        try releases.publish(.ytDlp, tag: "2026.11.02", archive: archive)
        #expect(!ArchiveGuard.isSafe(try archiveFile(archive, in: scratch)))
        let thrown = await failure { try await installer.update() }

        #expect(thrown == .doesNotRun(.ytDlp))
        #expect(fileBytes(scratch.folder.file(for: .ytDlp)) == Self.ytDlpV1)
        #expect(try Data(contentsOf: scratch.folder.manifestFile) == recorded)
        #expect(scratch.stagingFolders().isEmpty)
    }

    private func archiveFile(_ data: Data, in scratch: LinkToolsScratch) throws -> URL {
        let url = scratch.root.appending(path: "archive-\(UUID().uuidString).zip")
        try data.write(to: url)
        return url
    }

    @Test("a new yt-dlp that doesn't start leaves the old folder whole and recorded")
    func newFolderThatDoesNotRunKeepsTheOldOne() async throws {
        let scratch = try LinkToolsScratch()
        let releases = FakeReleases(scratch: scratch.root)
        try releases.publish(.ytDlp, tag: "2026.10.21", build: Self.ytDlpV1)
        try releases.publish(.deno, tag: "v2.9.8", build: Self.denoV1)
        let installer = scratch.installer(releases)
        try await installer.setUp()
        let recorded = try Data(contentsOf: scratch.folder.manifestFile)

        try releases.publish(.ytDlp, tag: "2026.11.02", build: FakeReleases.script(printing: "broken", exitStatus: 1))
        let thrown = await failure { try await installer.update() }

        #expect(thrown == .doesNotRun(.ytDlp))
        #expect(fileBytes(scratch.folder.file(for: .ytDlp)) == Self.ytDlpV1)
        #expect(fileBytes(scratch.folder.unit(for: .ytDlp).appending(path: "_internal/library.so")) == Data("a library".utf8))
        #expect(try Data(contentsOf: scratch.folder.manifestFile) == recorded)
        #expect(scratch.stagingFolders().isEmpty)
    }

    @Test("a yt-dlp from before the folder build keeps working, then an update swaps the folder in and deletes the file")
    func singleFileInstallIsReplacedByTheFolder() async throws {
        let scratch = try LinkToolsScratch()
        let releases = FakeReleases(scratch: scratch.root)
        try releases.publish(.ytDlp, tag: "2026.10.21", build: Self.ytDlpV1)
        try releases.publish(.deno, tag: "v2.9.8", build: Self.denoV1)
        let installer = scratch.installer(releases)
        try await installer.setUp()
        try FileManager.default.removeItem(at: scratch.folder.unit(for: .ytDlp))
        let legacy = scratch.folder.unit(for: .ytDlp)
        try Self.ytDlpV1.write(to: legacy)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: legacy.path)
        var manifest = scratch.folder.manifest()
        manifest[.ytDlp]?.asset = "yt-dlp_macos"
        try scratch.folder.write(manifest)

        #expect(scratch.folder.status().isComplete)
        let before = await YtDlpLocator(folder: scratch.folder, systemDirectories: []).locateWorking()
        #expect(before?.path == legacy.path)

        let offered = try await installer.checkForUpdates()
        #expect(offered == LinkToolsInstaller.Updates(ytDlp: "2026.10.21", deno: nil))
        try await installer.update()

        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: legacy.path, isDirectory: &isFolder) && isFolder.boolValue)
        #expect(fileBytes(scratch.folder.file(for: .ytDlp)) == Self.ytDlpV1)
        #expect(scratch.folder.manifest()[.ytDlp]?.asset == "yt-dlp_macos.zip")
        #expect(scratch.stagingFolders().isEmpty)
        let after = await YtDlpLocator(folder: scratch.folder, systemDirectories: []).locateWorking()
        #expect(after?.path == scratch.folder.file(for: .ytDlp).path)
        let again = try await installer.checkForUpdates()
        #expect(again.isEmpty)
    }
}
#endif
