import Foundation

public struct CrashReport: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let receivedAt: Date
    public var seen: Bool
    public let payload: String
}

/// Keeps the newest few crash or hang payloads as small JSON files, so the next launch can offer them.
public struct CrashReportStore: Sendable {
    public static let defaultLimit = 5

    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Parola/CrashReports", directoryHint: .isDirectory)
    }

    private let directory: URL
    private let limit: Int

    public init(directory: URL = Self.defaultDirectory, limit: Int = Self.defaultLimit) {
        self.directory = directory
        self.limit = limit
    }

    @discardableResult
    public func add(payload: Data, receivedAt: Date = Date()) throws -> CrashReport {
        let report = CrashReport(
            id: UUID().uuidString,
            receivedAt: receivedAt,
            seen: false,
            payload: String(decoding: payload, as: UTF8.self)
        )
        try write(report)
        for stale in all().dropFirst(limit) { try? FileManager.default.removeItem(at: url(for: stale.id)) }
        return report
    }

    /// Newest first.
    public func all() -> [CrashReport] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { (try? Data(contentsOf: $0)).flatMap { try? decoder.decode(CrashReport.self, from: $0) } }
            .sorted { $0.receivedAt > $1.receivedAt }
    }

    public func newestUnseen() -> CrashReport? {
        all().first { !$0.seen }
    }

    public func markSeen(_ id: String) {
        guard var report = all().first(where: { $0.id == id }), !report.seen else { return }
        report.seen = true
        try? write(report)
    }

    /// A file for the share sheet; the payload is JSON already.
    public func exportFile(for report: CrashReport) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "parola-crash-\(report.id)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "Parola crash report.json")
        try Data(report.payload.utf8).write(to: file, options: .atomic)
        return file
    }

    private func url(for id: String) -> URL {
        directory.appending(path: "\(id).json")
    }

    private func write(_ report: CrashReport) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(report).write(to: url(for: report.id), options: .atomic)
    }
}
