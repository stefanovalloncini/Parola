import CryptoKit
import Foundation

/// Where a source's sidecar files go and what the auto-export rules match it on.
public struct SidecarSource: Sendable, Hashable {
    public var fileExtension: String
    public var directory: URL
    public var baseName: String
    /// Whose files these are: a later run for the same owner replaces them, a file anyone else wrote is kept.
    public var owner: String
    /// A folder Parola picked may not exist yet; a source's own folder that is gone (an ejected drive) must not be recreated.
    public var createsDirectory: Bool
    /// The heading a document carries when the name above had characters taken out of it.
    public var documentTitle: String?

    /// Beside the file itself, under its own stem: `clip.mov` gets `clip.srt`.
    public init(besideFile url: URL) {
        fileExtension = url.pathExtension
        directory = url.deletingLastPathComponent()
        baseName = url.deletingPathExtension().lastPathComponent
        owner = url.lastPathComponent
        createsDirectory = false
    }

    /// Who owns the exports of `url` in a folder shared with other files. The mark travels with the file when it is synced or sent, so it holds a digest of the path, never the path itself.
    public static func sharedFolderOwner(of url: URL) -> String {
        let digest = SHA256.hash(data: Data(url.standardizedFileURL.resolvingSymlinksInPath().path.utf8))
        return "\(url.lastPathComponent)#\(digest.map { String(format: "%02x", $0) }.joined().prefix(16))"
    }

    /// Into a folder of the caller's choosing, for a source whose own folder nobody opens. The name is
    /// usually an entry title: a slash or colon in it becomes a dash, and a leading dot, which would
    /// hide the file, goes.
    public init(fileExtension: String, folder: URL, baseName: String, owner: String) {
        self.fileExtension = fileExtension
        self.directory = folder
        documentTitle = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = String(
            baseName
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .drop { $0 == "." }
        )
        self.baseName = cleaned.isEmpty ? "Transcript" : cleaned
        self.owner = owner
        createsDirectory = true
    }
}

/// One file to write: what to render and where. A job's name is `<baseName><nameTail>.<ext>`; when that
/// is taken, the runner numbers the base, `<baseName> (2)<nameTail>.<ext>`, the same for every job of one source.
public struct ExportJob: Sendable, Hashable {
    public var spec: ExportSpec
    public var directory: URL
    public var baseName: String
    public var nameTail: String
    public var owner: String
    public var createsDirectory: Bool

    public var target: URL { target(number: 1) }

    public init(spec: ExportSpec, target: URL, owner: String, createsDirectory: Bool = false) {
        self.init(
            spec: spec,
            directory: target.deletingLastPathComponent(),
            baseName: target.deletingPathExtension().lastPathComponent,
            nameTail: "",
            owner: owner,
            createsDirectory: createsDirectory
        )
    }

    init(spec: ExportSpec, directory: URL, baseName: String, nameTail: String, owner: String, createsDirectory: Bool) {
        self.spec = spec
        self.directory = directory
        self.baseName = baseName
        self.nameTail = nameTail
        self.owner = owner
        self.createsDirectory = createsDirectory
    }

    /// The job of the hidden copy. The mark on the file it writes names the source, so it carries a digest of that name instead.
    func hiding(with mask: PersonalDataMask) -> ExportJob {
        var job = self
        job.baseName = SidecarSource(fileExtension: "", folder: directory, baseName: mask.hiding(name: baseName), owner: "").baseName
        job.spec.options.documentTitle = spec.options.documentTitle.map(mask.hiding(name:))
        job.spec.options.takeNotes = mask.hiding(spec.options.takeNotes)
        job.owner = SHA256.hash(data: Data("hidden:\(owner)".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return job
    }

    func target(number: Int) -> URL {
        let base = number == 1 ? baseName : "\(baseName) (\(number))"
        return directory.appendingPathComponent(base + nameTail).appendingPathExtension(spec.format.fileExtension)
    }

    /// The number a file name carries as one of this job's targets, or nil when it isn't one.
    func number(ofFileNamed name: String) -> Int? {
        let suffix = nameTail + "." + spec.format.fileExtension
        guard name.hasPrefix(baseName), name.hasSuffix(suffix), name.count >= baseName.count + suffix.count else {
            return nil
        }
        let middle = name.dropFirst(baseName.count).dropLast(suffix.count)
        if middle.isEmpty { return 1 }
        guard middle.hasPrefix(" ("), middle.hasSuffix(")"), let number = Int(middle.dropFirst(2).dropLast()),
              number >= 2 else { return nil }
        return number
    }
}

/// What came of one ``ExportJob``. `written` differs from the job's target when a file Parola did not
/// write for this owner was already there.
public struct ExportJobResult: Sendable {
    public let job: ExportJob
    public let written: URL?
    public let error: (any Error)?
}

/// Turns preset lists and auto-export rules into the files one source should get.
public enum SidecarExportPlanner {
    /// The presets named directly come first, then those the rules pick for the source; each preset once.
    /// The first preset of a format takes the plain name, and every later one adds its own name:
    /// `clip.srt`, then `clip.SRT-short-reels.srt`.
    public static func plan(
        presets: [ExportPreset],
        rules: [AutoExportRule] = [],
        library: [ExportPreset] = [],
        source: SidecarSource
    ) -> [ExportJob] {
        planned(presets: presets, rules: rules, library: library, source: source).map(\.job)
    }

    private static func planned(
        presets: [ExportPreset], rules: [AutoExportRule], library: [ExportPreset], source: SidecarSource
    ) -> [(preset: ExportPreset, job: ExportJob)] {
        let ruled = AutoExportEngine.plannedPresets(
            rules: rules, sourceExtension: source.fileExtension, presets: library
        )
        var seenPresets = Set<UUID>()
        var seenTargets = Set<URL>()
        var jobs: [(preset: ExportPreset, job: ExportJob)] = []
        for preset in presets + ruled where seenPresets.insert(preset.id).inserted {
            var spec = preset.spec
            if spec.options.documentTitle == nil, let title = source.documentTitle, !title.isEmpty {
                spec.options.documentTitle = title
            }
            let tails = ["", ".\(slug(preset))", ".\(slug(preset))-\(preset.id.uuidString.prefix(8))"]
            guard let job = tails
                .map({
                    ExportJob(
                        spec: spec, directory: source.directory, baseName: source.baseName, nameTail: $0,
                        owner: source.owner, createsDirectory: source.createsDirectory
                    )
                })
                .first(where: { !seenTargets.contains($0.target) })
            else { continue }
            seenTargets.insert(job.target)
            jobs.append((preset, job))
        }
        return jobs
    }

    public static func plan(
        presets: [ExportPreset],
        rules: [AutoExportRule] = [],
        library: [ExportPreset] = [],
        sourceURL: URL
    ) -> [ExportJob] {
        plan(presets: presets, rules: rules, library: library, source: SidecarSource(besideFile: sourceURL))
    }

    /// The translated copies the rules ask for: each subtitle file the rules' presets wrote, again in the translation,
    /// as `<written name>.<language>.<ext>` in the same folder, so a copy follows its original whatever number it got.
    public static func translationPlan(
        rules: [AutoExportRule], library: [ExportPreset], sourceExtension: String, language: String,
        originals: [ExportJobResult]
    ) -> [ExportJob] {
        let asking = Set(
            rules.filter { $0.addsTranslation && $0.matches(sourceExtension: sourceExtension) }.flatMap(\.presetIDs)
        )
        let specs = library
            .filter { asking.contains($0.id) && ExportStyle.style(for: $0.spec.format) == .subtitles }
            .map { untitled($0.spec) }
        var seen = Set<URL>()
        return originals.compactMap { original in
            guard let written = original.written, specs.contains(untitled(original.job.spec)),
                  seen.insert(written).inserted else { return nil }
            var spec = original.job.spec
            spec.options.content = .translation
            return ExportJob(
                spec: spec, directory: written.deletingLastPathComponent(),
                baseName: written.deletingPathExtension().lastPathComponent, nameTail: ".\(language)",
                owner: original.job.owner, createsDirectory: false
            )
        }
    }

    private static func untitled(_ spec: ExportSpec) -> ExportSpec {
        var spec = spec
        spec.options.documentTitle = nil
        return spec
    }

    /// A preset's name as part of a file name: letters and digits kept, every other run one dash.
    static func slug(_ preset: ExportPreset) -> String {
        var out = ""
        for character in preset.name {
            if character.isLetter || character.isNumber {
                out.append(character)
            } else if !out.isEmpty, out.last != "-" {
                out.append("-")
            }
        }
        while out.last == "-" { out.removeLast() }
        return out.isEmpty ? preset.spec.format.fileExtension : out
    }
}

/// Renders export jobs off the caller's actor and writes them on GCD, logging every failure.
public enum ExportRunner {
    /// With a finder, what is written is the hidden copy: the text, its heading and the files' names.
    @concurrent
    public static func run(
        _ jobs: [ExportJob], transcript: Transcript, hidingWith finder: PersonalDataFinder? = nil
    ) async -> [ExportJobResult] {
        guard let finder, !jobs.isEmpty else { return await writeAll(jobs, transcript: transcript) }
        let names = Set(jobs.flatMap { [$0.baseName, $0.spec.options.documentTitle].compactMap { $0 } }).sorted()
        let content = PersonalDataContent(transcript: transcript, labels: names, takeNotes: jobs.first?.spec.options.takeNotes ?? [])
        let mask = await finder.search(content).mask()
        return await writeAll(jobs.map { $0.hiding(with: mask) }, transcript: mask.hiding(transcript))
    }

    @concurrent
    private static func writeAll(_ jobs: [ExportJob], transcript: Transcript) async -> [ExportJobResult] {
        var groups: [SourceKey: [Int]] = [:]
        var order: [SourceKey] = []
        for (index, job) in jobs.enumerated() {
            let key = SourceKey(job)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(index)
        }
        var results = [ExportJobResult?](repeating: nil, count: jobs.count)
        for key in order {
            let indices = groups[key] ?? []
            let group = indices.map { jobs[$0] }
            let number = await offActorIO { claim(group) }
            if number > 1 {
                ParolaLog.notice(
                    .export, "sidecar target holds a file Parola didn't write; wrote a numbered copy as \(jobs[indices[0]].spec.format)"
                )
            }
            for index in indices {
                results[index] = await write(jobs[index], number: number, transcript: transcript)
            }
            let written = indices.filter { results[$0]?.error == nil }.map { jobs[$0] }
            for failure in await offActorIO({ sweepOlderCopies(of: written, keeping: number) }) {
                ParolaLog.error(.export, "an older sidecar could not be removed as \(failure.format)", [.error: .error(failure.error)])
            }
        }
        return results.compactMap { $0 }
    }

    private static func write(_ job: ExportJob, number: Int, transcript: Transcript) async -> ExportJobResult {
        do {
            var spec = job.spec
            if spec.options.documentTitle == nil { spec.options.documentTitle = job.baseName }
            let data = try Exporters.exporter(for: spec).render(transcript)
            let target = job.target(number: number)
            try await offActorIO { Result { try store(data, at: target, for: job) } }.get()
            return ExportJobResult(job: job, written: target, error: nil)
        } catch {
            ParolaLog.error(.export, "sidecar export failed as \(job.spec.format)", [.error: .error(error)])
            return ExportJobResult(job: job, written: nil, error: error)
        }
    }

    private static func store(_ data: Data, at target: URL, for job: ExportJob) throws {
        if job.createsDirectory {
            try FileManager.default.createDirectory(at: job.directory, withIntermediateDirectories: true)
        }
        try data.write(to: target, options: .atomic)
        OutputMarker.mark(target, owner: job.owner)
    }

    /// A source that moved to another number leaves its own files at the old one; only files carrying
    /// its owner's mark are removed, and only once the new copy is written. Hands back each removal that failed.
    private static func sweepOlderCopies(of written: [ExportJob], keeping number: Int) -> [(format: ExportFormat, error: any Error)] {
        guard let directory = written.first?.directory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        var failures: [(format: ExportFormat, error: any Error)] = []
        for job in written {
            for name in names {
                guard let other = job.number(ofFileNamed: name), other != number else { continue }
                let url = directory.appendingPathComponent(name)
                guard OutputMarker.owner(of: url) == job.owner else { continue }
                do {
                    try FileManager.default.removeItem(at: url)
                } catch {
                    failures.append((job.spec.format, error))
                }
            }
        }
        return failures
    }

    /// The jobs of one source share their base name, so all of them take the same number.
    struct SourceKey: Hashable {
        let directory: URL
        let baseName: String
        let owner: String

        init(_ job: ExportJob) {
            directory = job.directory
            baseName = job.baseName
            owner = job.owner
        }
    }

    /// The smallest number at which every one of the source's files is free or already this owner's.
    static func claim(_ group: [ExportJob]) -> Int {
        func usable(_ url: URL, owner: String) -> Bool {
            !FileManager.default.fileExists(atPath: url.path) || OutputMarker.owner(of: url) == owner
        }
        for number in 1...1000 where group.allSatisfy({ usable($0.target(number: number), owner: $0.owner) }) {
            return number
        }
        return 1001
    }
}
