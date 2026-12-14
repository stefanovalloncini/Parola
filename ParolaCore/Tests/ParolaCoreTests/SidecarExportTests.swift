import Foundation
import Testing
@testable import ParolaCore

@Suite("Sidecar export planner and runner", .tags(.fileSystem))
struct SidecarExportTests {
    private let srt = ExportPreset.builtIn(for: .srt)!
    private let txt = ExportPreset.builtIn(for: .txt)!
    private let md = ExportPreset.builtIn(for: .md)!

    private func transcript() -> Transcript {
        Transcript(
            segments: [
                TranscriptSegment(id: 0, start: 0, end: 1.2, text: "Hello world."),
                TranscriptSegment(id: 1, start: 1.2, end: 2.4, text: "From Parola."),
            ],
            language: "en",
            modelName: "test",
            durationSeconds: 2.4
        )
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("parola-sidecar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("presets named directly come first, then the rules' presets, each preset once")
    func namedPresetsThenRules() {
        let rules = [AutoExportRule(sourceExtensions: ["wav"], presetIDs: [txt.id, md.id])]
        let jobs = SidecarExportPlanner.plan(
            presets: [srt, txt], rules: rules, library: ExportPreset.builtIns,
            sourceURL: URL(fileURLWithPath: "/Users/me/Talks/clip.wav")
        )
        #expect(jobs.map(\.target.path) == [
            "/Users/me/Talks/clip.srt", "/Users/me/Talks/clip.txt", "/Users/me/Talks/clip.md",
        ])
        #expect(jobs.allSatisfy { !$0.createsDirectory })
    }

    @Test("a translated copy takes its name from the file its original was written as, numbered or not")
    func translatedCopyFollowsItsOriginal() async throws {
        let folder = try scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("foreign".utf8).write(to: folder.appendingPathComponent("clip.srt"))
        let rules = [AutoExportRule(sourceExtensions: ["wav"], presetIDs: [srt.id], addsTranslation: true)]
        let source = SidecarSource(fileExtension: "wav", folder: folder, baseName: "clip", owner: "entry")
        let jobs = SidecarExportPlanner.plan(presets: [], rules: rules, library: [srt], source: source)
        let results = await ExportRunner.run(jobs, transcript: transcript())
        #expect(results.map { $0.written?.lastPathComponent } == ["clip (2).srt"])
        let copies = SidecarExportPlanner.translationPlan(
            rules: rules, library: [srt, txt], sourceExtension: "wav", language: "it", originals: results
        )
        #expect(copies.count == 1)
        #expect(copies[0].baseName == "clip (2)")
        #expect(copies[0].target.lastPathComponent == "clip (2).it.srt")
        #expect(copies[0].spec.options.content == .translation)
    }

    @Test("in a shared folder the owner tells same-named files apart, stays the same for one file, and names no folder")
    func sharedFolderOwner() {
        let monday = URL(fileURLWithPath: "/Users/someone/Recordings/mon/talk.m4a")
        let tuesday = URL(fileURLWithPath: "/Users/someone/Recordings/tue/talk.m4a")
        let owner = SidecarSource.sharedFolderOwner(of: monday)

        #expect(owner == SidecarSource.sharedFolderOwner(of: URL(fileURLWithPath: "/Users/someone/Recordings/mon/../mon/talk.m4a")))
        #expect(owner != SidecarSource.sharedFolderOwner(of: tuesday))
        #expect(owner.hasPrefix("talk.m4a#"))
        #expect(owner.count == "talk.m4a#".count + 16)
        for folder in ["Users", "someone", "Recordings", "mon"] { #expect(!owner.contains(folder)) }
        #expect(SidecarSource(besideFile: monday).owner == "talk.m4a")
    }

    @Test("one source reached through a symlinked folder keeps its owner, so a second export replaces the first")
    func sharedFolderOwnerFollowsSymlinks() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let real = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let source = real.appendingPathComponent("talk.m4a")
        try Data().write(to: source)
        let link = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let throughLink = link.appendingPathComponent("talk.m4a")
        #expect(SidecarSource.sharedFolderOwner(of: throughLink) == SidecarSource.sharedFolderOwner(of: source))

        let exports = root.appendingPathComponent("exports", isDirectory: true)
        for file in [source, throughLink] {
            let sidecar = SidecarSource(fileExtension: "m4a", folder: exports, baseName: "talk", owner: SidecarSource.sharedFolderOwner(of: file))
            let jobs = SidecarExportPlanner.plan(presets: [txt], library: [txt], source: sidecar)
            _ = await ExportRunner.run(jobs, transcript: transcript())
        }

        #expect(try FileManager.default.contentsOfDirectory(atPath: exports.path).sorted() == ["talk.txt"])
    }

    @Test("a second preset of one format adds its name; the first keeps the plain one")
    func secondPresetOfAFormatAddsItsName() {
        var short = ExportSpec.standard(for: .srt)
        short.options.captionLength = .short
        let reels = ExportPreset(name: "SRT short (reels)", spec: short)
        let rules = [AutoExportRule(sourceExtensions: [], presetIDs: [reels.id, srt.id])]
        let jobs = SidecarExportPlanner.plan(
            presets: [srt], rules: rules, library: [reels, srt],
            sourceURL: URL(fileURLWithPath: "/tmp/clip.mov")
        )
        #expect(jobs.map(\.target.lastPathComponent) == ["clip.srt", "clip.SRT-short-reels.srt"])
        #expect(jobs.map(\.spec) == [srt.spec, short])
        #expect(jobs.allSatisfy { $0.owner == "clip.mov" })
    }

    @Test("two presets with one name and format still get two files")
    func namesakePresets() {
        let first = ExportPreset(name: "Captions", spec: .standard(for: .vtt))
        var wrapped = ExportSpec.standard(for: .vtt)
        wrapped.options.captionLength = .medium
        let second = ExportPreset(name: "Captions", spec: wrapped)
        let third = ExportPreset(name: "Captions", spec: .standard(for: .vtt))
        let jobs = SidecarExportPlanner.plan(presets: [first, second, third], sourceURL: URL(fileURLWithPath: "/tmp/a.mp4"))
        let names = jobs.map(\.target.lastPathComponent)
        #expect(names.count == 3)
        #expect(Set(names).count == 3)
        #expect(names[0] == "a.vtt")
        #expect(names[1] == "a.Captions.vtt")
        #expect(names[2] == "a.Captions-\(third.id.uuidString.prefix(8)).vtt")
    }

    @Test("a preset name with nothing to keep falls back to its format")
    func emptySlug() {
        #expect(SidecarExportPlanner.slug(ExportPreset(name: "(✓)", spec: .standard(for: .txt))) == "txt")
        #expect(SidecarExportPlanner.slug(ExportPreset(name: "  Per speaker / ¶ ", spec: .standard(for: .md))) == "Per-speaker")
    }

    @Test("a rule that doesn't match the source's extension adds nothing")
    func unmatchedRule() {
        let rules = [AutoExportRule(sourceExtensions: ["mp4"], presetIDs: [txt.id])]
        let jobs = SidecarExportPlanner.plan(
            presets: [], rules: rules, library: ExportPreset.builtIns,
            sourceURL: URL(fileURLWithPath: "/tmp/clip.wav")
        )
        #expect(jobs.isEmpty)
    }

    @Test("a folder source writes under its own name, with slashes and colons made safe")
    func folderSource() {
        let folder = URL(fileURLWithPath: "/Users/me/Exports", isDirectory: true)
        let source = SidecarSource(fileExtension: "m4a", folder: folder, baseName: "Standup 10:30 / notes", owner: "entry-1")
        let jobs = SidecarExportPlanner.plan(presets: [txt], source: source)
        #expect(jobs.map(\.target.lastPathComponent) == ["Standup 10-30 - notes.txt"])
        #expect(jobs.allSatisfy { $0.createsDirectory })
    }

    @Test("a folder name never names a folder or a hidden file, and an empty one falls back to Transcript")
    func folderNameIsCleaned() {
        func name(_ raw: String) -> String {
            SidecarSource(fileExtension: "m4a", folder: URL(fileURLWithPath: "/tmp"), baseName: raw, owner: "e").baseName
        }
        #expect(name("  ") == "Transcript")
        #expect(name("a/b/c") == "a-b-c")
        #expect(name("..hidden") == "hidden")
        #expect(name("...") == "Transcript")
        #expect(name("Call 10.30") == "Call 10.30")
    }

    @Test("the runner writes every job and reports where each landed")
    func runnerWritesEveryJob() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let jobs = SidecarExportPlanner.plan(presets: [srt, txt], sourceURL: dir.appendingPathComponent("clip.wav"))

        let results = await ExportRunner.run(jobs, transcript: transcript())

        #expect(results.map(\.written?.lastPathComponent) == ["clip.srt", "clip.txt"])
        #expect(results.allSatisfy { $0.error == nil })
        let text = try String(contentsOf: dir.appendingPathComponent("clip.txt"), encoding: .utf8)
        #expect(text.contains("Hello world."))
    }

    @Test("a failed job is logged and the rest still land")
    func failureIsLoggedAndTheRestLand() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let unwritable = ExportJob(
            spec: srt.spec, target: dir.appendingPathComponent("missing/clip.srt"), owner: "clip.wav"
        )
        let fine = ExportJob(spec: txt.spec, target: dir.appendingPathComponent("clip.txt"), owner: "clip.wav")
        let sink = CapturingDiagnosticsSink()

        let results = await ParolaLog.withSink(sink) {
            await ExportRunner.run([unwritable, fine], transcript: transcript())
        }

        #expect(results[0].written == nil)
        #expect(results[0].error != nil)
        #expect(results[1].written == fine.target)
        let failures = sink.records.filter { $0.message.rendered == "sidecar export failed as srt" }
        #expect(failures.count == 1)
        #expect(failures.first?.level == .error)
        #expect(failures.first?.formattedLine.contains("missing") == false)
    }

    @Test("a folder job creates its folder; a source's vanished folder is not recreated")
    func folderCreation() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let exports = dir.appendingPathComponent("Parola Exports", isDirectory: true)
        let folderJobs = SidecarExportPlanner.plan(
            presets: [txt], source: SidecarSource(fileExtension: "wav", folder: exports, baseName: "Take", owner: "entry-1")
        )
        let besideJobs = SidecarExportPlanner.plan(
            presets: [txt], sourceURL: dir.appendingPathComponent("ejected/clip.wav")
        )

        let results = await ExportRunner.run(folderJobs + besideJobs, transcript: transcript())

        #expect(results[0].written?.lastPathComponent == "Take.txt")
        #expect(results[1].written == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("ejected").path))
    }

    // MARK: - Files already there

    @Test("a file Parola didn't write is kept, and the sidecar lands beside it as a numbered copy")
    func foreignFileIsKept() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let downloaded = dir.appendingPathComponent("talk.srt")
        try Data("1\n00:00:00,000 --> 00:00:01,000\nOfficial\n".utf8).write(to: downloaded)
        let jobs = SidecarExportPlanner.plan(presets: [srt], sourceURL: dir.appendingPathComponent("talk.mp4"))
        let sink = CapturingDiagnosticsSink()

        let results = await ParolaLog.withSink(sink) { await ExportRunner.run(jobs, transcript: transcript()) }

        #expect(results.first?.written?.lastPathComponent == "talk (2).srt")
        #expect(try String(contentsOf: downloaded, encoding: .utf8).contains("Official"))
        #expect(!OutputMarker.isMarked(downloaded))
        #expect(OutputMarker.owner(of: dir.appendingPathComponent("talk (2).srt")) == "talk.mp4")
        #expect(sink.records.contains {
            $0.level == .notice && $0.message.rendered.hasPrefix("sidecar target holds a file Parola didn't write")
        })
    }

    @Test("a re-run replaces the files it wrote before, numbered copy included")
    func rerunReplacesItsOwnFiles() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("mine".utf8).write(to: dir.appendingPathComponent("talk.txt"))
        let source = dir.appendingPathComponent("talk.mp4")
        let jobs = SidecarExportPlanner.plan(presets: [srt, txt], sourceURL: source)

        let first = await ExportRunner.run(jobs, transcript: transcript())
        let second = await ExportRunner.run(jobs, transcript: transcript())

        #expect(first.map(\.written?.lastPathComponent) == ["talk (2).srt", "talk (2).txt"])
        #expect(second.map(\.written) == first.map(\.written))
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(files == ["talk (2).srt", "talk (2).txt", "talk.txt"])
    }

    @Test("a Markdown sidecar is headed with the entry title, while only the file name is cleaned")
    func markdownSidecarHeading() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let md = ExportPreset(name: "Notes", spec: .standard(for: .md))
        let source = SidecarSource(fileExtension: "m4a", folder: dir, baseName: "Standup 10:30 / notes", owner: "entry-1")

        _ = await ExportRunner.run(SidecarExportPlanner.plan(presets: [md], source: source), transcript: transcript())

        let written = try String(contentsOf: dir.appendingPathComponent("Standup 10-30 - notes.md"), encoding: .utf8)
        #expect(written.hasPrefix("# Standup 10:30 / notes\n"))
    }

    @Test("a name is taken when any of the source's formats already uses it, so its files share one number")
    func oneNumberPerSource() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("theirs".utf8).write(to: dir.appendingPathComponent("Talk.txt"))
        try Data("theirs".utf8).write(to: dir.appendingPathComponent("Talk (2).srt"))
        var short = ExportSpec.standard(for: .srt)
        short.options.captionLength = .short
        let reels = ExportPreset(name: "Reels", spec: short)
        let source = SidecarSource(fileExtension: "m4a", folder: dir, baseName: "Talk", owner: "entry-1")

        let results = await ExportRunner.run(
            SidecarExportPlanner.plan(presets: [srt, txt, reels], source: source), transcript: transcript()
        )

        #expect(results.map(\.written?.lastPathComponent) == ["Talk (3).srt", "Talk (3).txt", "Talk (3).Reels.srt"])
    }

    @Test("when a new format's name is taken, the source's own plain files move with it instead of staying behind")
    func movingNumberSweepsOwnPlainFiles() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = SidecarSource(fileExtension: "m4a", folder: dir, baseName: "Talk", owner: "entry-1")
        _ = await ExportRunner.run(SidecarExportPlanner.plan(presets: [txt], source: source), transcript: transcript())
        #expect(OutputMarker.owner(of: dir.appendingPathComponent("Talk.txt")) == "entry-1")
        try Data("theirs".utf8).write(to: dir.appendingPathComponent("Talk.srt"))

        let results = await ExportRunner.run(
            SidecarExportPlanner.plan(presets: [srt, txt], source: source), transcript: transcript()
        )

        #expect(results.map(\.written?.lastPathComponent) == ["Talk (2).srt", "Talk (2).txt"])
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(files == ["Talk (2).srt", "Talk (2).txt", "Talk.srt"])
        #expect(try String(contentsOf: dir.appendingPathComponent("Talk.srt"), encoding: .utf8) == "theirs")
    }

    @Test("once the other file is gone, a re-run settles on the plain name and leaves one copy of each")
    func settlingBackSweepsNumberedCopies() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let foreign = dir.appendingPathComponent("Talk.srt")
        try Data("theirs".utf8).write(to: foreign)
        let neighbour = dir.appendingPathComponent("Talk (3).txt")
        try Data("another entry's".utf8).write(to: neighbour)
        OutputMarker.mark(neighbour, owner: "entry-2")
        let unmarked = dir.appendingPathComponent("Talk (4).srt")
        try Data("someone's".utf8).write(to: unmarked)
        let source = SidecarSource(fileExtension: "m4a", folder: dir, baseName: "Talk", owner: "entry-1")
        let jobs = SidecarExportPlanner.plan(presets: [srt, txt], source: source)

        let first = await ExportRunner.run(jobs, transcript: transcript())
        #expect(first.map(\.written?.lastPathComponent) == ["Talk (2).srt", "Talk (2).txt"])
        try FileManager.default.removeItem(at: foreign)
        let second = await ExportRunner.run(jobs, transcript: transcript())

        #expect(second.map(\.written?.lastPathComponent) == ["Talk.srt", "Talk.txt"])
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        #expect(files == ["Talk (3).txt", "Talk (4).srt", "Talk.srt", "Talk.txt"])
    }

    @Test("a job reads its own numbered names and nothing else")
    func jobNumberParsing() {
        let plain = ExportJob(
            spec: srt.spec, directory: URL(fileURLWithPath: "/tmp"), baseName: "Talk", nameTail: "",
            owner: "o", createsDirectory: false
        )
        let slugged = ExportJob(
            spec: srt.spec, directory: URL(fileURLWithPath: "/tmp"), baseName: "Talk", nameTail: ".Reels",
            owner: "o", createsDirectory: false
        )
        #expect(plain.number(ofFileNamed: "Talk.srt") == 1)
        #expect(plain.number(ofFileNamed: "Talk (12).srt") == 12)
        #expect(plain.number(ofFileNamed: "Talk.Reels.srt") == nil)
        #expect(plain.number(ofFileNamed: "Talk (2).Reels.srt") == nil)
        #expect(plain.number(ofFileNamed: "Talk 2.srt") == nil)
        #expect(plain.number(ofFileNamed: "Talk (1).srt") == nil)
        #expect(plain.number(ofFileNamed: "Talk.txt") == nil)
        #expect(slugged.number(ofFileNamed: "Talk (2).Reels.srt") == 2)
        #expect(slugged.number(ofFileNamed: "Talk.srt") == nil)
    }

    @Test("two sources with one stem in one folder keep their own sidecars")
    func sameStemDifferentSources() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fromMov = SidecarExportPlanner.plan(presets: [srt], sourceURL: dir.appendingPathComponent("clip.mov"))
        let fromWav = SidecarExportPlanner.plan(presets: [srt], sourceURL: dir.appendingPathComponent("clip.wav"))

        let mov = await ExportRunner.run(fromMov, transcript: transcript())
        let wav = await ExportRunner.run(fromWav, transcript: transcript())

        #expect(mov.first?.written?.lastPathComponent == "clip.srt")
        #expect(wav.first?.written?.lastPathComponent == "clip (2).srt")
        #expect(OutputMarker.owner(of: dir.appendingPathComponent("clip.srt")) == "clip.mov")
    }

    @Test("two entries with one title write two files in a shared folder")
    func sameTitleDifferentEntries() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let one = SidecarSource(fileExtension: "m4a", folder: dir, baseName: "Standup", owner: "entry-1")
        let two = SidecarSource(fileExtension: "m4a", folder: dir, baseName: "Standup", owner: "entry-2")

        _ = await ExportRunner.run(SidecarExportPlanner.plan(presets: [txt], source: one), transcript: transcript())
        let second = await ExportRunner.run(SidecarExportPlanner.plan(presets: [txt], source: two), transcript: transcript())

        #expect(second.first?.written?.lastPathComponent == "Standup (2).txt")
    }

    @Test("the marker is written under its syncable name, the one it is read back by")
    func markerIsSyncable() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("synced.srt")
        try Data("x".utf8).write(to: file)

        OutputMarker.mark(file, owner: "clip.mov")

        #expect(OutputMarker.attributeName == "app.parola.output#S")
        #expect(xattr_preserve_for_intent(OutputMarker.attributeName, xattr_operation_intent_t(XATTR_OPERATION_INTENT_SYNC)) == 1)
        let size = getxattr(file.path, "app.parola.output#S", nil, 0, 0, 0)
        #expect(size == "clip.mov".utf8.count)
        #expect(getxattr(file.path, "app.parola.output", nil, 0, 0, 0) == -1)
        #expect(OutputMarker.owner(of: file) == "clip.mov")
    }

    @Test("the marker round-trips its owner and is absent on a plain file")
    func markerRoundTrip() throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("plain.txt")
        try Data("x".utf8).write(to: file)
        #expect(OutputMarker.owner(of: file) == nil)
        OutputMarker.mark(file, owner: "clip.mov")
        #expect(OutputMarker.owner(of: file) == "clip.mov")
        #expect(OutputMarker.isMarked(file))
        #expect(OutputMarker.owner(of: dir.appendingPathComponent("absent.txt")) == nil)
    }
}
