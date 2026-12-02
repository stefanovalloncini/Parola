import Foundation
import Testing
@testable import ParolaCore

@Suite("System crash reports in diagnostics")
struct SystemCrashReportsTests {
    private let now = Date(timeIntervalSince1970: 1_796_000_000)

    private func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("system-crash-reports-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ name: String, _ text: String, daysAgo: Double, in directory: URL) throws {
        let url = directory.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: url.path)
    }

    @Test("only the crash and hang reports of Parola's own processes count", arguments: [
        ("Parola-2026-11-30-101112.ips", true),
        ("Parola-2026-11-30-101112.crash", true),
        ("Parola_2026-11-30-101112_Mac.hang", true),
        ("Parola_2026-11-30-101112_Mac.spin", true),
        ("parola-2026-11-30-101112.ips", true),
        ("parola-mcp-2026-11-30-101112.ips", true),
        ("ParolaQuickLook-2026-11-30-101112.ips", true),
        ("Parola_2026-11-30-101112_Mac.cpu_resource.diag", false),
        ("Parolaccia-2026-11-30-101112.ips", false),
        ("Parola-helper.ips", false),
        ("Safari-2026-11-30-101112.ips", false),
        ("ParolaAppTests-2026-11-30-101112.ips", false),
        ("Parola-2026-11-30-101112.ips.txt", false),
    ])
    func names(name: String, counts: Bool) {
        #expect(SystemCrashReports.isReport(named: name) == counts)
    }

    @Test("reports from the last 14 days are read newest first and as they are, within the count and size caps")
    func readsRecentReports() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try write("Parola-2026-11-30-101112.ips", "{\"bug_type\":\"309\"}\nnewest", daysAgo: 1, in: directory)
        try write("Parola_2026-11-28-090000_Mac.hang", String(repeating: "h", count: 400), daysAgo: 3, in: directory)
        try write("parola-2026-11-27-080000.ips", "cli crash", daysAgo: 4, in: directory)
        try write("Parola-2026-11-26-070000.ips", "older", daysAgo: 5, in: directory)
        try write("Parola-2026-11-10-070000.ips", "too old", daysAgo: 15, in: directory)
        try write("Safari-2026-11-30-101112.ips", "not ours", daysAgo: 1, in: directory)

        let all = SystemCrashReports.read(from: directory, now: now)
        #expect(all.included.map(\.name) == [
            "Parola-2026-11-30-101112.ips", "Parola_2026-11-28-090000_Mac.hang",
            "parola-2026-11-27-080000.ips", "Parola-2026-11-26-070000.ips",
        ])
        #expect(all.included.first?.text == "{\"bug_type\":\"309\"}\nnewest")
        #expect(all.leftOut == 0)

        let counted = SystemCrashReports.read(from: directory, now: now, maxCount: 2)
        #expect(counted.included.map(\.name) == ["Parola-2026-11-30-101112.ips", "Parola_2026-11-28-090000_Mac.hang"])
        #expect(counted.leftOut == 2)

        let sized = SystemCrashReports.read(from: directory, now: now, maxTotalBytes: 100)
        #expect(sized.included.map(\.name) == [
            "Parola-2026-11-30-101112.ips", "parola-2026-11-27-080000.ips", "Parola-2026-11-26-070000.ips",
        ])
        #expect(sized.leftOut == 1)

        let missing = SystemCrashReports.read(from: directory.appendingPathComponent("absent"), now: now)
        #expect(missing.included.isEmpty)
    }

    @Test("the export counts the reports in its header, says what they hold, and copies each one at the end")
    func renderedIntoTheExport() throws {
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let environment = DiagnosticsEnvironment(osVersion: "26.1", arch: "arm64", physicalMemoryBytes: 17_179_869_184, localeIdentifier: "it_IT")
        let reports = SystemCrashReports(
            included: [
                .init(name: "Parola-2026-11-30-101112.ips", text: "{\"bug_type\":\"309\"}\n{\"pid\":42}\n"),
                .init(name: "Parola_2026-11-28-090000_Mac.hang", text: "Date/Time: 2026-11-28"),
            ],
            leftOut: 1
        )

        let text = DiagnosticsExport.render(directory: directory, environment: environment, crashReports: reports)
        let plain = DiagnosticsExport.render(directory: directory, environment: environment)
        let none = DiagnosticsExport.render(directory: directory, environment: environment, crashReports: SystemCrashReports(included: [], leftOut: 0))

        #expect(text.contains("Crash reports       2 from the last 14 days, 1 more left out over the cap"))
        #expect(text.contains("The crash reports at the end hold file paths and this Mac's model, and no transcript text."))
        #expect(text.contains("The log holds no transcript text, file names, or paths."))
        #expect(!text.contains("No transcript text, file names, or paths are included."))
        #expect(text.contains("==> Parola-2026-11-30-101112.ips <==\n{\"bug_type\":\"309\"}\n{\"pid\":42}\n"))
        #expect(text.contains("==> Parola_2026-11-28-090000_Mac.hang <==\nDate/Time: 2026-11-28"))
        #expect(!plain.contains("Crash reports"))
        #expect(plain.contains("No transcript text, file names, or paths are included."))
        #expect(none.contains("Crash reports       none from the last 14 days"))
        #expect(none.contains("No transcript text, file names, or paths are included."))
    }
}
