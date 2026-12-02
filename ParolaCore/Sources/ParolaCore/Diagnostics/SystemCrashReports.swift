import Foundation

/// The crash and hang reports macOS wrote for Parola's own processes, read as they are for the diagnostics export.
/// They hold no transcript text, but they do hold file paths and the Mac's model, so the export says so.
public struct SystemCrashReports: Sendable, Equatable {
    public struct Report: Sendable, Equatable {
        public let name: String
        public let text: String

        public init(name: String, text: String) {
            self.name = name
            self.text = text
        }
    }

    public static let processNames = ["Parola", "ParolaQuickLook", "parola", "parola-mcp"]
    public static let reportExtensions: Set<String> = ["ips", "crash", "hang", "spin"]
    public static let maxAgeDays = 14
    public static let maxCount = 10
    public static let maxTotalBytes = 5_000_000

    public static var defaultDirectory: URL {
        URL.libraryDirectory.appending(path: "Logs/DiagnosticReports", directoryHint: .isDirectory)
    }

    /// Newest first.
    public var included: [Report]
    /// Reports from the period that the count or size cap kept out.
    public var leftOut: Int

    public init(included: [Report], leftOut: Int) {
        self.included = included
        self.leftOut = leftOut
    }

    /// A process name, then `-` or `_` and the report's date: `Parola-2026-11-30-101112.ips`, `Parola_2026-11-30-101112_Mac.hang`.
    public static func isReport(named name: String) -> Bool {
        guard let dot = name.lastIndex(of: "."), reportExtensions.contains(String(name[name.index(after: dot)...])) else { return false }
        return processNames.contains { process in
            guard name.hasPrefix(process) else { return false }
            let rest = name.dropFirst(process.count)
            guard let separator = rest.first, separator == "-" || separator == "_" else { return false }
            return rest.dropFirst().first?.isNumber == true
        }
    }

    /// The reports from the last `maxAgeDays` days, newest first, up to `maxCount` files and `maxTotalBytes` bytes;
    /// a report too big for what is left of the budget is skipped and an older one may still fit.
    public static func read(
        from directory: URL, now: Date = Date(), maxCount: Int = maxCount, maxTotalBytes: Int = maxTotalBytes
    ) -> SystemCrashReports {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        )) ?? []
        let oldest = now.addingTimeInterval(-Double(maxAgeDays) * 86_400)
        let recent = entries.compactMap { url -> (url: URL, date: Date, size: Int)? in
            guard isReport(named: url.lastPathComponent),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let date = values.contentModificationDate, date >= oldest else { return nil }
            return (url, date, values.fileSize ?? maxTotalBytes + 1)
        }
        .sorted { $0.date == $1.date ? $0.url.lastPathComponent > $1.url.lastPathComponent : $0.date > $1.date }

        var collected = SystemCrashReports(included: [], leftOut: 0)
        var budget = maxTotalBytes
        for file in recent {
            guard collected.included.count < maxCount, file.size <= budget,
                  let data = try? Data(contentsOf: file.url), data.count <= budget else {
                collected.leftOut += 1
                continue
            }
            budget -= data.count
            collected.included.append(Report(name: file.url.lastPathComponent, text: String(decoding: data, as: UTF8.self)))
        }
        return collected
    }
}
