import Foundation
import Testing
@testable import ParolaCore

@Suite("Folder permission")
struct FolderPermissionTests {
    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-folder-permission-\(UUID().uuidString)", isDirectory: true)
        for folder in ["Downloads", "Documents", "Music"] {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true
            )
        }
        return home
    }

    private func file(_ path: String, in home: URL) throws -> URL {
        let url = home.appendingPathComponent(path)
        try Data("RIFFstub".utf8).write(to: url)
        return url
    }

    private func permission(
        home: URL, evicted: Bool = false, openError: Int32 = 0
    ) -> FolderPermission {
        FolderPermission(home: home, isEvicted: { _ in evicted }, openError: { _ in openError })
    }

    @Test("a read that ran out of time in a guarded folder, or through a link into one, says access was refused")
    func timedOutReadInAGuardedFolder() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let memo = try file("Downloads/memo.m4a", in: home)
        let link = home.appendingPathComponent("Music/memo-link.m4a")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: memo)

        let direct = await permission(home: home).timedOutRead(of: memo, clock: TestClock())
        let linked = await permission(home: home).timedOutRead(of: link, clock: TestClock())

        guard case .fileAccessNotAllowed("memo.m4a", .downloads) = direct else {
            Issue.record("expected the Downloads folder to be named, got \(direct)")
            return
        }
        guard case .fileAccessNotAllowed("memo-link.m4a", .downloads) = linked else {
            Issue.record("expected the link to count as the Downloads folder, got \(linked)")
            return
        }
    }

    @Test("a read that ran out of time outside the guarded folders ran out of time, and one of a file still in the cloud says where the file is")
    func timedOutReadElsewhere() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let music = try file("Music/memo.m4a", in: home)
        let evicted = try file("Documents/memo.m4a", in: home)

        let outside = await permission(home: home).timedOutRead(of: music, clock: TestClock())
        let downloading = await permission(home: home, evicted: true).timedOutRead(of: evicted, clock: TestClock())

        guard case .fileReadTimedOut("memo.m4a") = outside, case .unreadableFile("memo.m4a", FixedFailureText.fileStillOnline) = downloading else {
            Issue.record("expected one read out of time and one file still online, got \(outside) and \(downloading)")
            return
        }
    }

    @Test("a look at the file that parks too falls back to where the path says the file is")
    func parkedLookFallsBackToThePath() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let memo = try file("Documents/memo.m4a", in: home)
        let music = try file("Music/memo.m4a", in: home)
        let unpark = DispatchSemaphore(value: 0)
        defer {
            unpark.signal()
            unpark.signal()
        }
        let parked = FolderPermission(home: home, isEvicted: { _ in unpark.wait(); return false }, openError: { _ in 0 })

        let clock = TestClock()
        let guarded = GuardedTask { await parked.timedOutRead(of: memo, clock: clock) }
        await clock.waitForSleeper()
        clock.advance(by: FolderPermission.lookDeadline)
        let found = try await guarded.value("the look to give up on a parked stat")

        guard case .fileAccessNotAllowed("memo.m4a", .documents)? = found else {
            Issue.record("expected the Documents folder from the path, got \(String(describing: found))")
            return
        }
        let secondClock = TestClock()
        let outside = GuardedTask { await parked.timedOutRead(of: music, clock: secondClock) }
        await secondClock.waitForSleeper()
        secondClock.advance(by: FolderPermission.lookDeadline)
        let elsewhere = try await outside.value("the second look to give up on a parked stat")
        guard case .fileReadTimedOut? = elsewhere else {
            Issue.record("expected a file outside the guarded folders to have run out of time, got \(String(describing: elsewhere))")
            return
        }
    }

    @Test("an open refused with EPERM in a guarded folder names the folder, any other failure leaves it out")
    func refusedOpen() async throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let memo = try file("Documents/memo.m4a", in: home)
        let music = try file("Music/memo.m4a", in: home)

        let refused = await permission(home: home, openError: EPERM).refusedRead(of: memo, clock: TestClock())
        let denied = await permission(home: home, openError: EACCES).refusedRead(of: memo, clock: TestClock())
        let opens = await permission(home: home).refusedRead(of: memo, clock: TestClock())
        let outside = await permission(home: home, openError: EPERM).refusedRead(of: music, clock: TestClock())

        guard case .fileAccessNotAllowed("memo.m4a", .documents)? = refused else {
            Issue.record("expected the Documents folder to be named, got \(String(describing: refused))")
            return
        }
        #expect(denied == nil)
        #expect(opens == nil)
        #expect(outside == nil)
    }
}
