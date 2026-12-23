import ArgumentParser
import Foundation
import ParolaCore

struct Library: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "library",
        abstract: "Search, read and check the local Parola library.",
        subcommands: [Search.self, Show.self, Export.self, Verify.self, Stats.self, Folders.self, Marks.self]
    )

    struct Stats: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "stats",
            abstract: "Report what the library holds and how long transcribing it took."
        )

        @Flag(help: "Output as JSON.")
        var json: Bool = false

        @Option(name: .long, help: "Library folder to read. Defaults to the app's library.")
        var library: String?

        @Option(name: .long, help: "Only count transcripts in this library folder and its subfolders, as a path such as Clients/Acme.")
        var folder: String?

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let store = try existingLibraryStore(at: library)
            let calendar = Calendar.current
            var entries = await store.list()
            if let folder {
                let tree = await LibraryFolderStore(libraryURL: store.libraryURL, role: .reader).tree
                let scope: Set<UUID>
                do {
                    scope = tree.subtree(of: try tree.resolve(path: folder).id)
                } catch {
                    throw usageError(error.localizedDescription)
                }
                entries = entries.filter { $0.folderID.map(scope.contains) ?? false }
            }
            let stats = LibraryStatistics.compute(entries: entries, calendar: calendar)
            print(json ? jsonOutput(stats, calendar: calendar) : LibraryStatsReport.text(stats))
        }

        private func jsonOutput(_ stats: LibraryStatistics, calendar: Calendar) -> String {
            struct ModelRow: Encodable {
                let model: String
                let runs: Int
                let audioSeconds: Double
                let transcriptionSeconds: Double
                let speed: Double?
            }
            struct ActivityDay: Encodable {
                let day: String
                let entries: Int
                let audioSeconds: Double
            }
            struct ActivityMonth: Encodable {
                let month: String
                let entries: Int
                let audioSeconds: Double
            }
            struct Payload: Encodable {
                let transcripts: Int
                let audioSeconds: Double
                let transcriptionSeconds: Double
                let words: Int
                let wordsCountedFor: Int
                let timed: Int
                let timedSince: String?
                let averageSpeed: Double?
                let longestRunSeconds: Double?
                let longestRunEntry: String?
                let longestTranscriptSeconds: Double?
                let longestTranscriptEntry: String?
                let fastestRunSpeed: Double?
                let fastestRunEntry: String?
                let last30DaysEntries: Int
                let last30DaysAudioSeconds: Double
                let byCategory: [String: Int]
                let byModel: [ModelRow]
                let dailyActivity: [ActivityDay]
                let monthlyActivity: [ActivityMonth]
            }
            let day = { (date: Date) -> String in
                let parts = calendar.dateComponents([.year, .month, .day], from: date)
                return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
            }
            let month = { (date: Date) -> String in
                let parts = calendar.dateComponents([.year, .month], from: date)
                return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
            }
            let payload = Payload(
                transcripts: stats.totals.entries,
                audioSeconds: stats.totals.audioSeconds,
                transcriptionSeconds: stats.totals.transcriptionSeconds,
                words: stats.totals.words,
                wordsCountedFor: stats.totals.wordsCountedFor,
                timed: stats.timed.count,
                timedSince: stats.timed.since.map { ISO8601DateFormatter().string(from: $0) },
                averageSpeed: stats.averageSpeed,
                longestRunSeconds: stats.longestRun?.seconds,
                longestRunEntry: stats.longestRun?.entryID,
                longestTranscriptSeconds: stats.longestTranscript?.seconds,
                longestTranscriptEntry: stats.longestTranscript?.entryID,
                fastestRunSpeed: stats.fastestRun?.speed,
                fastestRunEntry: stats.fastestRun?.entryID,
                last30DaysEntries: stats.last30Days.entries,
                last30DaysAudioSeconds: stats.last30Days.audioSeconds,
                byCategory: Dictionary(uniqueKeysWithValues: EntryCategory.allCases.map {
                    ($0.rawValue, stats.totals.count($0))
                }),
                byModel: stats.perModel.map {
                    ModelRow(
                        model: $0.modelName,
                        runs: $0.runs,
                        audioSeconds: $0.audioSeconds,
                        transcriptionSeconds: $0.transcriptionSeconds,
                        speed: $0.speed
                    )
                },
                dailyActivity: stats.dailyActivity.map {
                    ActivityDay(day: day($0.start), entries: $0.entries, audioSeconds: $0.audioSeconds)
                },
                monthlyActivity: stats.monthlyActivity.map {
                    ActivityMonth(month: month($0.start), entries: $0.entries, audioSeconds: $0.audioSeconds)
                }
            )
            let data = (try? JSONEncoder.pretty.encode(payload)) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
    }

    struct Marks: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "marks",
            abstract: "List a transcript's chapters and flags."
        )

        @Argument(help: "The entry's id, or the path to a .parola bundle.")
        var entry: String

        @Flag(help: "Output as JSON.")
        var json: Bool = false

        @Option(name: .long, help: "Library folder to read. Defaults to the app's library.")
        var library: String?

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let marks = EntryMarks(document: try await document())
            print(json ? marks.json : marks.text)
        }

        func document() async throws -> ParolaDocument {
            let path = URL(fileURLWithPath: entry).resolvingSymlinksInPath()
            if path.pathExtension == "parola", FileManager.default.fileExists(atPath: path.path) {
                return try ParolaDocument.read(at: path)
            }
            let store = try existingLibraryStore(at: library)
            do {
                return try await store.load(entry).document
            } catch {
                throw usageError("No transcript in the library has the id \(entry), and it is not a .parola bundle.")
            }
        }
    }

    struct Folders: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "folders",
            abstract: "List the library's folders as a tree, with how many transcripts each holds."
        )

        @Flag(help: "Output as JSON.")
        var json: Bool = false

        @Option(name: .long, help: "Library folder to read. Defaults to the app's library.")
        var library: String?

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let store = try existingLibraryStore(at: library)
            let tree = await LibraryFolderStore(libraryURL: store.libraryURL, role: .reader).tree
            let counts = tree.counts(for: await store.list())
            let rows = tree.paths()
            if json {
                struct Row: Encodable {
                    let id: String
                    let name: String
                    let path: String
                    let parentID: String?
                    let transcripts: Int
                }
                let payload = rows.map {
                    Row(
                        id: $0.folder.id.uuidString, name: $0.folder.name, path: $0.path,
                        parentID: $0.folder.parentID?.uuidString, transcripts: counts[$0.folder.id] ?? 0
                    )
                }
                print(String(decoding: (try? JSONEncoder.pretty.encode(payload)) ?? Data(), as: UTF8.self))
                return
            }
            guard !rows.isEmpty else {
                print("No folders yet.")
                return
            }
            for row in rows {
                let depth = row.path.split(separator: "/").count - 1
                print("\(String(repeating: "  ", count: depth))\(row.folder.name) (\(counts[row.folder.id] ?? 0))")
            }
        }
    }

    struct Verify: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "verify",
            abstract: "Walk every .parola bundle and report half-written or invalid ones."
        )

        @Flag(help: "Output as JSON.")
        var json: Bool = false

        @Option(name: .long, help: "Library folder to verify. Defaults to the app's library.")
        var library: String?

        func run() async throws {
            CLIDiagnostics.installIfWanted(alwaysOn: false)
            let store = try existingLibraryStore(at: library)
            let report = await store.verify()
            if json {
                print(jsonOutput(report))
            } else {
                print("Healthy: \(report.healthy.count)")
                print("Problems: \(report.problems.count)")
                for problem in report.problems {
                    print("  \(problem.bundleURL.lastPathComponent): \(describe(problem.issue))")
                }
            }
            if !report.problems.isEmpty {
                throw ExitCode(1)
            }
        }

        private func describe(_ issue: LibraryStore.VerificationReport.Issue) -> String {
            switch issue {
            case .missingManifest:    return "missing manifest.json"
            case .unreadableManifest: return "manifest.json could not be decoded"
            case .missingTranscript:  return "missing transcript.json"
            case .versionTooNew(let v): return "schema version \(v) is newer than this app"
            }
        }

        private func jsonOutput(_ report: LibraryStore.VerificationReport) -> String {
            struct Item: Encodable {
                let bundle: String
                let issue: String
            }
            let items = report.problems.map {
                Item(bundle: $0.bundleURL.path, issue: describe($0.issue))
            }
            struct Payload: Encodable {
                let healthy: Int
                let problems: [Item]
            }
            let payload = Payload(healthy: report.healthy.count, problems: items)
            let data = (try? JSONEncoder.pretty.encode(payload)) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
    }
}
