import Foundation
import Testing
@testable import Parola

@Suite("Application mover")
struct ApplicationMoverTests {

    private final class Trash: @unchecked Sendable {
        // @unchecked is safe: a test drives one install at a time, and reads these after it returns.
        let folder: URL
        var trashed: [URL] = []
        var applicationsWhenTrashing: [String: String] = [:]

        init(folder: URL) { self.folder = folder }
    }

    private struct Rig {
        let root: URL
        let downloads: URL
        let applications: URL
        let trash: Trash

        var bundle: URL { downloads.appendingPathComponent("Parola.app") }
        var installed: URL { applications.appendingPathComponent("Parola.app") }

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("ApplicationMoverTests-\(UUID().uuidString)")
            downloads = root.appendingPathComponent("Downloads")
            applications = root.appendingPathComponent("Applications")
            trash = Trash(folder: root.appendingPathComponent(".Trash"))
            for folder in [downloads, applications, trash.folder] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
        }

        func makeBundle(at url: URL, marker: String) throws {
            let executable = url.appendingPathComponent("Contents/MacOS/Parola")
            try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(marker.utf8).write(to: executable)
        }

        func marker(of bundle: URL) -> String? {
            (try? String(contentsOf: bundle.appendingPathComponent("Contents/MacOS/Parola"), encoding: .utf8))
        }

        func quarantine(_ url: URL) {
            let value = "0083;00000000;Safari;"
            setxattr(url.path, ApplicationMover.quarantine, value, value.utf8.count, 0, 0)
        }

        func isQuarantined(_ url: URL) -> Bool {
            getxattr(url.path, ApplicationMover.quarantine, nil, 0, 0, XATTR_NOFOLLOW) >= 0
        }

        func mover() -> ApplicationMover {
            let rig = self
            return ApplicationMover { url in
                let beside = (try? FileManager.default.contentsOfDirectory(atPath: rig.applications.path)) ?? []
                for name in beside {
                    rig.trash.applicationsWhenTrashing[name] = rig.marker(of: rig.applications.appendingPathComponent(name))
                }
                let destination = rig.trash.folder.appendingPathComponent(UUID().uuidString)
                try FileManager.default.moveItem(at: url, to: destination)
                rig.trash.trashed.append(url)
                return destination
            }
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    @Test("the new copy is whole beside the old one before the old one goes to the Trash, and it carries no quarantine mark")
    func copyComesFirst() throws {
        let rig = try Rig()
        defer { rig.remove() }
        try rig.makeBundle(at: rig.bundle, marker: "new")
        try rig.makeBundle(at: rig.installed, marker: "old")
        rig.quarantine(rig.bundle)
        rig.quarantine(rig.bundle.appendingPathComponent("Contents/MacOS/Parola"))

        let result = try rig.mover().install(rig.bundle, into: rig.applications)

        #expect(result.standardizedFileURL == rig.installed.standardizedFileURL)
        #expect(rig.trash.trashed.map(\.lastPathComponent) == ["Parola.app"])
        #expect(Set(rig.trash.applicationsWhenTrashing.values) == ["old", "new"], "\(rig.trash.applicationsWhenTrashing)")
        #expect(rig.marker(of: rig.installed) == "new")
        #expect(!rig.isQuarantined(rig.installed))
        #expect(!rig.isQuarantined(rig.installed.appendingPathComponent("Contents/MacOS/Parola")))
        #expect(rig.marker(of: rig.bundle) == "new", "the original stays until the caller trashes it")
        #expect((try FileManager.default.contentsOfDirectory(atPath: rig.applications.path)) == ["Parola.app"])
    }

    @Test("a first install trashes nothing")
    func firstInstall() throws {
        let rig = try Rig()
        defer { rig.remove() }
        try rig.makeBundle(at: rig.bundle, marker: "new")

        _ = try rig.mover().install(rig.bundle, into: rig.applications)

        #expect(rig.trash.trashed.isEmpty)
        #expect(rig.marker(of: rig.installed) == "new")
    }

    @Test("a copy that fails trashes nothing and leaves no temporary folder behind")
    func failedCopyLeavesNothing() throws {
        let rig = try Rig()
        defer { rig.remove() }
        try rig.makeBundle(at: rig.installed, marker: "old")

        #expect(throws: (any Error).self) {
            try rig.mover().install(rig.downloads.appendingPathComponent("Missing.app"), into: rig.applications)
        }

        #expect(rig.trash.trashed.isEmpty)
        #expect(rig.marker(of: rig.installed) == "old")
        let items = try FileManager.default.contentsOfDirectory(atPath: rig.applications.path)
        #expect(items == ["Parola.app"], "\(items)")
    }
}
