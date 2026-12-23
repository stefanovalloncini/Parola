import ArgumentParser
import Foundation
import os
import ParolaCore

struct Transcribe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe an audio or video file."
    )

    @Argument(help: "Path to one or more audio/video files or folders, or a single link to a page or to an audio or video file. A folder takes the audio and video files directly in it and writes each transcript beside its file, or under --output-dir. Several files need --output-dir, unless --tracks makes them one conversation.")
    var inputs: [String]

    @Option(name: .shortAndLong, help: "Model variant (e.g. openai_whisper-large-v3_turbo). Defaults to the recommended model — Apple Speech on macOS 26, no download.")
    var model: String?

    @Option(name: .shortAndLong, help: "Language code (e.g. en, it, fr). Omit to auto-detect.")
    var language: String?

    @Flag(help: "Have Whisper write English instead of the spoken language. To keep both texts, use --translate-to.")
    var translate: Bool = false

    @Option(name: .long, help: "Also translate the transcript into this language (en, it, fr, ...) and keep both texts. Uses Apple Translation on this Mac, over a language pair that is already downloaded; a pair that isn't is reported, and the transcript is written without it.")
    var translateTo: String?

    @Option(name: [.customShort("f"), .customLong("format")], help: "Output format: txt | md | html | docx | pdf | csv | tsv | srt | vtt | json | jsonl | fcpxml | lrc | dote | avid. Defaults to txt, or to the first format of --style.")
    var formatChoice: ExportFormat?

    @OptionGroup(title: "Export options")
    var export: ExportFlags

    var format: ExportFormat { export.format(given: formatChoice) }

    @Option(name: .shortAndLong, help: "Write output to this path. Defaults to stdout. Ignored when multiple inputs are given.")
    var output: String?

    @Option(name: .long, help: "Directory to write transcripts to when transcribing several files. Required for several files; a folder's files keep their place under it.")
    var outputDir: String?

    @Flag(name: .shortAndLong, help: "With a folder, also transcribe the files in its subfolders. Hidden files, packages and linked folders are skipped.")
    var recursive: Bool = false

    @Flag(name: .shortAndLong, help: "Verbose logging.")
    var verbose: Bool = false

    @Flag(name: .long, help: "Emit word-level timestamps in addition to segments. Slower; only visible in --format json.")
    var wordTimestamps: Bool = false

    @Option(name: .long, help: "Initial prompt: short text that biases the decoder toward specific words (proper nouns, jargon).")
    var prompt: String?

    @Flag(name: .long, help: "Identify speakers and tag each segment (slower; loads a second model).")
    var diarize: Bool = false

    @Option(name: .long, help: "Hint for the diarizer: number of speakers in the audio. Omit to auto-detect.")
    var speakers: Int?

    @Flag(name: .long, help: "Treat the files as one conversation with one file per speaker, 2 to 8 files that start at the same moment. Each file is transcribed on its own and every line is labeled with its file's speaker; a voice that leaks into another microphone is written once. --save keeps a mix of all the files as the bundle's audio.")
    var tracks: Bool = false

    @Option(name: .long, help: "With --tracks, a file's speaker, once per file in the order the files are given. Defaults to each file's name without the extension.")
    var trackName: [String] = []

    @Option(name: .long, help: "Also save a .parola bundle to this path (audio + transcript + manifest).")
    var save: String?

    @Flag(name: .long, help: "For video links: prefer downloading existing captions over running Whisper.")
    var preferExistingSubs: Bool = false

    @Flag(name: .long, help: "Generate a summary and chapter markers via the on-device LLM (macOS 26+ / iOS 26+).")
    var summarise: Bool = false

    @Flag(name: .long, help: "Emit NDJSON progress on stderr and one MCP-shaped JSON content block on stdout.")
    var mcp: Bool = false

    @Flag(name: .long, help: "Show the text on stderr as the file is decoded. The finished transcript still goes to stdout or -o.")
    var stream: Bool = false

    @Flag(name: .long, help: "Skip a file the library already holds instead of transcribing it again.")
    var skipDuplicates: Bool = false

    @Option(name: .long, help: "Library folder to check for duplicates and, with --save-to-library, to save into. Defaults to the app's library.")
    var library: String?

    @Flag(name: .long, inversion: .prefixedNo, help: "Also add the transcript and its audio to the library as an entry, as the app does with a file it transcribes, and print the entry's id on stderr. A file the library already holds gets a new entry unless --skip-duplicates skips it. Without either flag, the switch in the app's Settings, MCP & Automation, decides; it is off until you turn it on, and saves no file twice.")
    var saveToLibrary: Bool?

    /// The setting is about the app's own library, so it says nothing about another one.
    private var savesToLibrary: Bool {
        saveToLibrary ?? (library == nil && ToolTranscripts.keptInLibrary(from: TranscriptRules.appDomain()))
    }

    @Option(name: .long, help: "With --save-to-library, the library folder to file the entry in, as a path such as Clients/Acme. The folder has to exist; folders are made in the app.")
    var folder: String?

    func validate() throws {
        try validateStream()
        try validateTracks()
        try export.validate(format: formatChoice)
        if folder != nil, !savesToLibrary {
            throw ValidationError("--folder files the transcript in the library, so it needs --save-to-library.")
        }
        guard let translateTo else { return }
        guard let target = InstalledPairTranslator.target(translateTo), InstalledPairTranslator.isKnownLanguage(target) else {
            throw ValidationError("--translate-to needs a language code, such as en or it.")
        }
        if translate {
            throw ValidationError("--translate and --translate-to can't be combined: --translate replaces what was said with English.")
        }
    }

    func run() async throws {
        CLIDiagnostics.installIfWanted(alwaysOn: false)
        if tracks { try requireOutputFolder(for: output) }
        guard !inputs.isEmpty else {
            throw usageError("At least one input file is required.")
        }
        if inputs.count == 1 { try requireOutputFolder(for: output) }
        try requireKnownModel(model)
        let store = libraryStore(at: library)
        var destination = savesToLibrary ? try await LibraryDestination.resolve(in: store, folder: folder) : nil
        destination?.savesOnlyNew = saveToLibrary == nil
        ParolaLog.info(.cli, "transcribe started", [.count: .int(inputs.count)])
        if tracks { return try await transcribeConversation(saving: destination) }

        let resolved = try inputs.map(Self.resolveInput)
        if resolved.count > 1, resolved.contains(where: { $0.isURL }) {
            throw usageError("Batch mode doesn't support URLs. Pass URLs one at a time.")
        }

        var opts = TranscriptionOptions(
            model: model,
            language: language,
            task: translate ? .translate : .transcribe,
            wordTimestamps: wordTimestamps,
            verbose: verbose,
            initialPrompt: prompt,
            diarize: diarize,
            expectedSpeakers: speakers
        )
        opts.model = model ?? ModelCatalog.defaultModelID(for: opts)
        if let resolvedModel = opts.model, opts.language == nil {
            printEnglishOnlyAutoNotice(model: resolvedModel)
        }

        if resolved.count == 1, !resolved[0].isFolder {
            try await transcribeSingle(input: resolved[0], options: opts, store: store, saving: destination)
        } else {
            if stream { throw usageError("--stream shows one file as it is decoded, and a folder holds several.") }
            try ParolaCLI.features.require(.batch)
            let files = try batchFiles(resolved)
            let kept = await keepingNewFiles(files.map(\.source), in: store)
            let fresh = files.filter { kept[$0.source] != nil }
            guard !fresh.isEmpty else { return }
            try await transcribeBatch(
                fresh, options: opts, queue: BatchQueue(features: ParolaCLI.features),
                digests: kept.compactMapValues(\.digest), held: Set(kept.filter(\.value.isHeld).keys), saving: destination
            )
        }
    }

    /// Prints the notice for every file the library already holds, and drops them when
    /// `--skip-duplicates` says to. Each file kept comes with its digest, when it could be read, for a save to reuse.
    private func keepingNewFiles(_ urls: [URL], in store: LibraryStore) async -> [URL: KnownFile] {
        let lookups = await DuplicateNotice.lookups(for: urls, in: store)
        var kept: [URL: KnownFile] = [:]
        for (url, lookup) in zip(urls, lookups) {
            if let existing = lookup.entry {
                stderr(DuplicateNotice.text(for: existing, skipping: skipDuplicates))
                if skipDuplicates { continue }
            }
            kept[url] = KnownFile(digest: lookup.digest, isHeld: lookup.entry != nil)
        }
        return kept
    }

    /// What the library knows of a file before it is transcribed.
    private struct KnownFile {
        let digest: String?
        let isHeld: Bool
    }

    enum ResolvedInput {
        case file(URL)
        case folder(URL)
        case youtube(URL)
        var url: URL { switch self { case .file(let u), .folder(let u), .youtube(let u): return u } }
        var isURL: Bool { if case .youtube = self { return true } else { return false } }
        var isFolder: Bool { if case .folder = self { return true } else { return false } }
        var entrySource: EntrySource { isURL ? .web : .file }
    }

    static func resolveInput(_ raw: String) throws -> ResolvedInput {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            guard let url = URL(string: raw), url.isWebLink else {
                throw usageError("That isn't a web address. Got: \(raw)")
            }
            return .youtube(url)
        }
        let url = URL(fileURLWithPath: raw).resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw usageError("File not found: \(url.path)")
        }
        return isDirectory.boolValue && !Self.isPackage(url) ? .folder(url) : .file(url)
    }

    func transcribeSingle(
        input: ResolvedInput, options: TranscriptionOptions, session: TranscriptionSession = TranscriptionSession(),
        store: LibraryStore, saving asked: LibraryDestination?
    ) async throws {
        let emitter = MCPProgressEmitter(enabled: mcp)
        var destination = asked

        var digest: String?
        if case .file(let url) = input {
            guard let kept = await keepingNewFiles([url], in: store)[url] else { return }
            digest = kept.digest
            if kept.isHeld, destination?.savesOnlyNew == true { destination = nil }
        }

        if case .youtube(let url) = input, preferExistingSubs {
            stderr("Fetching captions from \(url.absoluteString)…")
            emitter.progress(.downloading, detail: url.absoluteString)
            let captions: FetchedCaptions
            do {
                captions = try await WebLinkFetcher(features: ParolaCLI.features).fetchCaptions(url: url, language: language)
            } catch {
                throw addingYtDlpUpdateHint(to: error)
            }
            let (transcript, translationNote) = await translatingIfAsked(TranscriptPostProcessor.orthographyOnly.apply(captions.transcript))
            try await emitTranscript(
                transcript, sourceURL: url, entrySource: input.entrySource, notes: [translationNote], saving: destination,
                emitter: emitter
            )
            return
        }

        let modelName = options.model ?? "model"
        if verbose { stderr("Loading model \(modelName)…") }
        emitter.progress(.loading, detail: modelName)

        let source: any AudioSource
        let sourceURL: URL
        var link: LinkMetadata?
        var fetched: FetchedMedia?
        var interruptCleanup: InterruptCleanup?
        defer {
            interruptCleanup?.stop()
            fetched?.discard()
        }
        switch input {
        case .file(let url), .folder(let url):
            source = FileAudioSource(url: url)
            sourceURL = url
        case .youtube(let url):
            try ParolaCLI.features.require(.youtube)
            stderr("Downloading audio from \(url.absoluteString)…")
            emitter.progress(.downloading, detail: url.absoluteString)
            let fetcher = WebLinkFetcher(features: ParolaCLI.features)
            let bar = mcp ? nil : ProgressReporter(label: "downloading audio")
            let media: FetchedMedia
            do {
                media = try await untilInterrupted(abandoning: { $0.discard() }) {
                    try await fetcher.fetchAudio(url: url) { event in
                        guard case .downloading(let fraction?) = event else { return }
                        bar?.update(fraction)
                        emitter.progress(.downloading, fraction: fraction, detail: url.absoluteString)
                    }
                }
            } catch is Interrupted {
                bar?.finish()
                throw ExitCode(130)
            } catch {
                throw addingYtDlpUpdateHint(to: error)
            }
            bar?.finish()
            fetched = media
            interruptCleanup = InterruptCleanup { media.discard() }
            source = FileAudioSource(url: media.fileURL)
            sourceURL = media.fileURL
            link = media.metadata
        }

        emitter.progress(.transcribing, detail: sourceURL.lastPathComponent)
        var transcript = try await decode(
            source, options: options, session: session, emitter: emitter, live: stream ? LiveText() : nil
        )
        transcript = TranscriptPostProcessor.orthographyOnly.apply(transcript)
        if case .youtube(let url) = input { transcript.sourceURL = link?.webpageURL ?? url }

        if summarise {
            do {
                transcript.summary = try await SummaryService(features: ParolaCLI.features).summarise(transcript)
            } catch {
                stderr("warning: summary skipped — \(error.localizedDescription)")
            }
        }
        let translationNote: TranslationNote?
        (transcript, translationNote) = await translatingIfAsked(transcript)
        warnIfLanguageAssumed(transcript)
        warnIfSpeakersSkipped(transcript)
        warnIfAudioSkipped(transcript)
        reportTiming(transcript)
        try await emitTranscript(
            transcript, sourceURL: sourceURL, entrySource: input.entrySource, title: link?.title,
            notes: [translationNote], digest: digest, saving: destination, emitter: emitter
        )
    }

    /// One file through the engine, with the model download's bar, the decode's and the checks' bars and, given `live`, the
    /// text as it comes in place of the decode's bar. Under --mcp the bars are NDJSON events instead.
    func decode(
        _ source: any AudioSource,
        options: TranscriptionOptions,
        session: TranscriptionSession,
        emitter: MCPProgressEmitter,
        live: LiveText?,
        bars: ProgressOutput = .standardError
    ) async throws -> Transcript {
        let modelName = options.model ?? "model"
        let output = mcp ? nil : bars
        let download = output.map { ProgressReporter(label: "downloading \(modelName)", output: $0) }
        let duration = await AsyncTimeout.run(FileReadDeadline.header) { await source.estimatedDuration() } ?? nil
        let stages = StageProgress(duration: duration, bars: output, barsTheDecode: live == nil, emitter: emitter)
        defer { live?.finish() }
        let partialHandler = live?.handler
        let speakerModels = output.map { ProgressReporter(label: "downloading the models for speaker detection", output: $0) }
        await session.reportSpeakerModelDownload { fraction in
            speakerModels?.update(fraction)
            if fraction >= 1 { speakerModels?.finish() }
            emitter.progress(.downloading, fraction: fraction, detail: "speaker detection")
        }
        defer { speakerModels?.finish() }
        let transcript = try await withStdoutRedirectedToStderr {
            try await session.transcribe(
                source: source,
                options: options,
                downloadProgress: { p in
                    download?.update(p)
                    emitter.progress(.downloading, fraction: p, detail: modelName)
                },
                partialHandler: partialHandler,
                progressHandler: { stages.reached($0) },
                stageHandler: { stage in
                    download?.finish()
                    if stage != .preparingAudio, stage != .transcribing { live?.finish() }
                    stages.entered(stage)
                }
            )
        }
        live?.finish()
        stages.entered(nil)
        download?.finish()
        return transcript
    }

    /// Stderr, and never under --mcp: that mode's stderr carries NDJSON a sentence would break.
    private func reportTiming(_ transcript: Transcript) {
        guard !mcp, let seconds = transcript.transcriptionSeconds else { return }
        stderr(TranscriptionSpeed.runSummary(
            seconds: seconds,
            audioSeconds: transcript.durationSeconds,
            showsRealTimeFactor: verbose
        ))
    }

    private func warnIfLanguageAssumed(_ transcript: Transcript) {
        guard !mcp, let detection = transcript.languageDetection, detection.isAssumed else { return }
        stderr("note: couldn't detect the language — assumed \(detection.code). Re-run with --language to set it.")
    }

    private func warnIfSpeakersSkipped(_ transcript: Transcript) {
        guard !mcp, let skipped = transcript.speakersSkipped else { return }
        switch skipped {
        case .tookTooLong: stderr("note: speaker detection took too long, so the transcript has no speakers.")
        case .failed: stderr("note: speaker detection failed, so the transcript has no speakers.")
        }
    }

    private func warnIfAudioSkipped(_ transcript: Transcript) {
        guard !mcp, let skipped = transcript.skippedAudio else { return }
        let seconds = skipped.seconds < 1 ? "under a second" : "\(Int(skipped.seconds.rounded())) s"
        let places = skipped.places == 1 ? "" : " in \(skipped.places) places"
        stderr("note: \(seconds) of the audio couldn't be decoded\(places) and was read as silence; words spoken there are missing.")
    }

    private func emitTranscript(
        _ transcript: Transcript,
        sourceURL: URL,
        entrySource: EntrySource,
        title: String? = nil,
        conversationSpeakers: [String]? = nil,
        notes: [TranslationNote?] = [],
        digest: String? = nil,
        consumesAudio: Bool = false,
        saving destination: LibraryDestination? = nil,
        emitter: MCPProgressEmitter
    ) async throws {
        let notes = notes.compactMap { $0 }
        if !mcp { notes.forEach(report) }
        let exporter = Exporters.exporter(for: exportSpec(translated: transcript.translation != nil))
        emitter.progress(.exporting, detail: format.rawValue)
        let audio = FileManager.default.fileExists(atPath: sourceURL.path) ? sourceURL : nil
        let addToLibrary = destination.map { destination in
            { @Sendable () async throws -> LibraryEntry in
                try await destination.save(
                    transcript, audio: audio, digest: digest, title: title, source: entrySource,
                    consumesAudio: consumesAudio, conversationSpeakers: conversationSpeakers
                )
            }
        }

        if mcp {
            let rendered = try exporter.renderText(transcript)
            var resultNotes = notes.map(\.message)
            if let addToLibrary { resultNotes.append(await LibraryDestination.note(for: addToLibrary)) }
            emitter.result(text: rendered, notes: resultNotes)
        } else if let output {
            let outURL = URL(fileURLWithPath: output)
            let data = try exporter.render(transcript)
            try data.write(to: outURL, options: .atomic)
            if verbose {
                stderr("Wrote \(transcript.segments.count) segments to \(outURL.path)")
            }
        } else {
            print(try exporter.renderText(transcript))
        }
        if let savePath = save,
           FileManager.default.fileExists(atPath: sourceURL.path) {
            let bundle = try ParolaDocument.write(
                transcript: transcript,
                audioURL: sourceURL,
                to: URL(fileURLWithPath: savePath),
                titleOverride: title,
                entrySource: entrySource,
                conversationSpeakers: conversationSpeakers
            )
            stderr("Saved bundle to \(bundle.path)")
        }
        if !mcp, let addToLibrary {
            do {
                stderr("Saved to the library as \(try await addToLibrary().id)")
            } catch {
                stderr("Error: saving to the library failed: \(error.localizedDescription)")
                throw ExitCode.failure
            }
        }
        emitter.progress(.finished, fraction: 1.0)
    }

    struct TranslationNote {
        let message: String
        let isWarning: Bool
    }

    /// A translation that can't run is a note, not an error: the transcript itself is done.
    private func translatingIfAsked(_ transcript: Transcript) async -> (Transcript, TranslationNote?) {
        guard let target = InstalledPairTranslator.target(translateTo) else { return (transcript, nil) }
        guard #available(macOS 26.0, *) else {
            return (transcript, TranslationNote(message: InstalledPairTranslator.Failure.needsNewerSystem.localizedDescription, isWarning: true))
        }
        var translated = transcript
        do {
            guard let translation = try await InstalledPairTranslator.translate(transcript, to: target) else {
                return (transcript, TranslationNote(message: "the transcript is already in that language, so it has no translation.", isWarning: false))
            }
            translated.translation = translation
        } catch {
            return (transcript, TranslationNote(message: error.localizedDescription, isWarning: true))
        }
        return (translated, nil)
    }

    private func report(_ note: TranslationNote) {
        stderr(note.isWarning ? "warning: translation skipped — \(note.message)" : "note: \(note.message)")
    }

    /// What the export flags ask of the format; a translated transcript writes both texts wherever the format can hold two.
    func exportSpec(translated: Bool) -> ExportSpec {
        export.spec(for: format, translated: translated)
    }

    func transcribeBatch(
        _ files: [BatchFile], options: TranscriptionOptions, queue: BatchQueue, bars: ProgressOutput = .standardError,
        digests: [URL: String] = [:], held: Set<URL> = [], saving destination: LibraryDestination? = nil
    ) async throws {
        let outDirURL = outputDir.map { URL(fileURLWithPath: $0) }
        if let outDirURL {
            try FileManager.default.createDirectory(at: outDirURL, withIntermediateDirectories: true)
        }

        let jobs = files.map { BatchJob(url: $0.source) }
        let targets = Dictionary(uniqueKeysWithValues: zip(jobs.map(\.id), files.map { Self.target(for: $0, outputDir: outDirURL, format: format) }))
        let events = await queue.process(jobs: jobs, options: options)

        let jobByID = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0) })
        let stages = StageProgress(duration: nil, bars: mcp ? nil : bars, emitter: MCPProgressEmitter(enabled: false))
        var unsaved = 0
        for await event in events {
            switch event {
            case .started, .completed, .failed, .cancelled, .finished: stages.entered(nil)
            case .stage(_, let stage): stages.entered(stage)
            case .progress(_, let fraction): stages.advanced(to: fraction)
            }
            switch event {
            case .started(let id):
                if let job = jobByID[id] { stderr("▶ \(job.url.lastPathComponent)") }
            case .completed(let id, let transcript):
                guard let job = jobByID[id], let target = targets[id] else { continue }
                let (finished, translationNote) = await translatingIfAsked(TranscriptPostProcessor.orthographyOnly.apply(transcript))
                if !mcp, let translationNote { report(translationNote) }
                let rendered = try Exporters.exporter(for: exportSpec(translated: finished.translation != nil))
                    .render(finished)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try rendered.write(to: target, options: .atomic)
                stderr("✓ \(job.url.lastPathComponent) → \(target.path)")
                if let destination, !destination.savesOnlyNew || !held.contains(job.url) {
                    do {
                        let entry = try await destination.save(finished, audio: job.url, digest: digests[job.url], title: nil, source: .file)
                        stderr("Saved to the library as \(entry.id)")
                    } catch {
                        unsaved += 1
                        stderr("✘ \(job.url.lastPathComponent): saving to the library failed: \(error.localizedDescription)")
                    }
                }
                warnIfLanguageAssumed(transcript)
                warnIfSpeakersSkipped(transcript)
                warnIfAudioSkipped(transcript)
                reportTiming(transcript)
            case .failed(let id, let reason, _):
                if let job = jobByID[id] { stderr("✘ \(job.url.lastPathComponent): \(reason)") }
            case .cancelled(let id):
                if let job = jobByID[id] { stderr("⨯ \(job.url.lastPathComponent): canceled") }
            case .progress, .stage:
                break
            case .finished:
                if verbose { stderr("Batch done (\(jobs.count) files).") }
            }
        }
        if unsaved > 0 { throw ExitCode.failure }
    }
}

/// The bars for the stages that say how far they have got on the file's own seconds: the decode, then the endings' and
/// the languages' checks, each from zero. A file of unknown length gets none, and each whole percent goes out once.
struct StageProgress: Sendable {
    private struct State {
        var stage: TranscribeStage?
        var percent = -1
        var bar: ProgressReporter?
    }

    let duration: Double?
    let bars: ProgressOutput?
    let barsTheDecode: Bool
    let emitter: MCPProgressEmitter
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(duration: Double?, bars: ProgressOutput?, barsTheDecode: Bool = true, emitter: MCPProgressEmitter) {
        self.duration = duration
        self.bars = bars
        self.barsTheDecode = barsTheDecode
        self.emitter = emitter
    }

    private static func label(of stage: TranscribeStage) -> String? {
        switch stage {
        case .transcribing: "transcribing"
        case .checkingSignOffs: "checking the endings"
        case .checkingLanguages: "checking for other languages"
        case .preparingAudio, .detectingSpeakers, .mixingTracks: nil
        }
    }

    private static func event(for stage: TranscribeStage) -> MCPProgressEmitter.Stage {
        switch stage {
        case .checkingSignOffs: .checkingSignOffs
        case .checkingLanguages: .checkingLanguages
        default: .transcribing
        }
    }

    func entered(_ stage: TranscribeStage?) {
        let tracked = stage.flatMap { Self.label(of: $0) == nil ? nil : $0 }
        let finished = state.withLock { state -> ProgressReporter? in
            guard state.stage != tracked else { return nil }
            let previous = state.bar
            state.stage = tracked
            state.percent = -1
            state.bar = bar(for: tracked)
            return previous
        }
        finished?.finish()
    }

    private func bar(for stage: TranscribeStage?) -> ProgressReporter? {
        guard let stage, let bars, let label = Self.label(of: stage), stage != .transcribing || barsTheDecode else { return nil }
        return ProgressReporter(label: label, output: bars)
    }

    func reached(_ seconds: Double) {
        guard let duration, duration > 0 else { return }
        advanced(to: seconds / duration)
    }

    func advanced(to fraction: Double, note: String? = nil) {
        guard fraction.isFinite else { return }
        let fraction = min(1, max(0, fraction))
        let update = state.withLock { state -> (stage: TranscribeStage, bar: ProgressReporter?)? in
            guard let stage = state.stage, Int(fraction * 100) != state.percent else { return nil }
            state.percent = Int(fraction * 100)
            return (stage, state.bar)
        }
        guard let update else { return }
        update.bar?.update(fraction, note: note)
        emitter.progress(Self.event(for: update.stage), fraction: fraction)
    }
}

extension ExportFormat: ExpressibleByArgument {}

extension Transcribe {
    /// --stream draws one file's text on stderr, so it needs one file and a stderr nothing else writes to.
    func validateStream() throws {
        guard stream else { return }
        if mcp { throw ValidationError("--stream writes the text on stderr, where --mcp writes its progress.") }
        if tracks { throw ValidationError("--stream shows one file as it is decoded, and --tracks decodes several.") }
        if inputs.count > 1 { throw ValidationError("--stream shows one file as it is decoded: give one file.") }
    }

    /// --tracks makes one transcript of several files, so the options for one transcript per file don't apply.
    func validateTracks() throws {
        guard tracks else {
            if !trackName.isEmpty { throw ValidationError("--track-name names the files of --tracks.") }
            return
        }
        if diarize || speakers != nil {
            throw ValidationError("--tracks labels each file with its own speaker, so it can't be combined with --diarize or --speakers.")
        }
        if outputDir != nil {
            throw ValidationError("--tracks writes one transcript for all its files: use -o, or leave it out for stdout.")
        }
        if recursive {
            throw ValidationError("--tracks takes files, not folders, so it can't be combined with --recursive.")
        }
        if skipDuplicates {
            throw ValidationError("--skip-duplicates checks single files; --tracks makes a new transcript from several.")
        }
        if !trackName.isEmpty, trackName.count != inputs.count {
            throw ValidationError("--tracks got \(inputs.count) files and \(trackName.count) --track-name values: give one name per file, or none.")
        }
        if let problem = ConversationTracks.problem(in: named(inputs.map { URL(fileURLWithPath: $0) })) {
            throw ValidationError(problem.description)
        }
    }

    /// The files as a conversation's tracks, each under its --track-name or its own name.
    func conversationTracks(_ urls: [URL]) throws -> [ConversationTrack] {
        let tracks = named(urls)
        if let problem = ConversationTracks.problem(in: tracks) { throw usageError(problem.description) }
        return tracks
    }

    private func named(_ urls: [URL]) -> [ConversationTrack] {
        guard !trackName.isEmpty else { return urls.map { ConversationTrack(url: $0) } }
        return zip(urls, trackName).map { ConversationTrack(url: $0, speaker: $1.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// The --tracks run, its mixdown written to `mixdown` when given.
    func conversation(session: TranscriptionSession, mixdown: URL?) async throws -> Transcript {
        let urls = try inputs.map { raw -> URL in
            guard case .file(let url) = try Self.resolveInput(raw) else { throw usageError("--tracks takes files, not links.") }
            return url
        }
        let tracks = try conversationTracks(urls)
        var options = TranscriptionOptions(
            model: model, language: language, task: translate ? .translate : .transcribe, wordTimestamps: wordTimestamps,
            verbose: verbose, initialPrompt: prompt
        )
        options.model = model ?? ModelCatalog.defaultModelID(for: options)
        let modelName = options.model
        let emitter = MCPProgressEmitter(enabled: mcp)
        let bar = mcp ? nil : ProgressReporter(label: "transcribing \(tracks.count) tracks")
        defer { bar?.finish() }
        emitter.progress(.transcribing, detail: tracks.map(\.url.lastPathComponent).joined(separator: ", "))
        return try await withStdoutRedirectedToStderr {
            try await ConversationTranscription.run(
                tracks: tracks, options: options, session: session, mixdown: mixdown,
                downloadProgress: { emitter.progress(.downloading, fraction: $0, detail: modelName) },
                progress: { fraction in
                    bar?.update(fraction)
                    emitter.progress(.transcribing, fraction: fraction)
                }
            )
        }
    }

    /// Ctrl-C ends the process without running a `defer`, so the scratch folder has a cleanup of its own.
    private func transcribeConversation(saving destination: LibraryDestination?) async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(ConversationScratch.commandLinePrefix + UUID().uuidString)
        let cleanup = InterruptCleanup { try? FileManager.default.removeItem(at: scratch) }
        defer { cleanup.stop() }
        try await transcribeConversation(session: TranscriptionSession(), scratch: scratch, saving: destination)
    }

    /// One transcript from one file per speaker, written as a single file's is; --save and --save-to-library keep the
    /// tracks' mix as its audio. A killed run's folder goes first.
    func transcribeConversation(session: TranscriptionSession, scratch: URL, saving destination: LibraryDestination? = nil) async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        await ConversationScratch.sweep(in: scratch.deletingLastPathComponent(), prefix: ConversationScratch.commandLinePrefix)
        let mixdown = save == nil && destination == nil ? nil : scratch.appendingPathComponent("conversation.m4a")
        var transcript = TranscriptPostProcessor.orthographyOnly.apply(try await conversation(session: session, mixdown: mixdown))
        if summarise {
            do {
                transcript.summary = try await SummaryService(features: ParolaCLI.features).summarise(transcript)
            } catch {
                stderr("warning: summary skipped — \(error.localizedDescription)")
            }
        }
        let translationNote: TranslationNote?
        (transcript, translationNote) = await translatingIfAsked(transcript)
        warnIfLanguageAssumed(transcript)
        reportTiming(transcript)
        let urls = inputs.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath() }
        try await emitTranscript(
            transcript, sourceURL: mixdown ?? scratch, entrySource: .file, title: ConversationTracks.title(for: urls),
            conversationSpeakers: try conversationTracks(urls).map(\.speaker),
            notes: [translationNote], consumesAudio: save == nil, saving: destination, emitter: MCPProgressEmitter(enabled: mcp)
        )
    }
}

extension Transcribe {
    struct BatchFile: Equatable {
        let source: URL
        /// The folders between the folder named on the command line and the file; empty for a file named itself.
        let subfolders: [String]
    }

    func batchFiles() throws -> [BatchFile] {
        try batchFiles(inputs.map(Self.resolveInput))
    }

    /// The files a batch runs, a folder's in its own order; refused before anything runs when the outputs have nowhere to go.
    func batchFiles(_ resolved: [ResolvedInput]) throws -> [BatchFile] {
        let hasFolder = resolved.contains(where: \.isFolder)
        if hasFolder, output != nil {
            throw usageError("A folder gives one transcript per file: use --output-dir, or leave -o out to write each transcript beside its file.")
        }
        if !hasFolder, outputDir == nil {
            throw usageError("Multiple inputs require --output-dir.")
        }
        let files = resolved.flatMap { input -> [BatchFile] in
            input.isFolder ? Self.mediaFiles(in: input.url, recursive: recursive) : [BatchFile(source: input.url, subfolders: [])]
        }
        guard files.isEmpty else { return files }
        let folders = resolved.map(\.url.path).joined(separator: ", ")
        throw usageError(recursive
            ? "No audio or video files in \(folders)."
            : "No audio or video files directly in \(folders). Add --recursive to look in its subfolders.")
    }

    /// The audio and video files in `folder`, or below it with `recursive`, sorted by their path in the folder.
    /// A linked file counts; a linked folder, a package and anything hidden do not.
    static func mediaFiles(in folder: URL, recursive: Bool) -> [BatchFile] {
        var found: [BatchFile] = []
        collectMediaFiles(in: folder, subfolders: [], recursive: recursive, into: &found)
        return found.sorted {
            ($0.subfolders + [$0.source.lastPathComponent]).joined(separator: "/")
                .localizedStandardCompare(($1.subfolders + [$1.source.lastPathComponent]).joined(separator: "/")) == .orderedAscending
        }
    }

    private static func collectMediaFiles(in folder: URL, subfolders: [String], recursive: Bool, into found: inout [BatchFile]) {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        guard let children = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return }
        for child in children {
            let values = try? child.resourceValues(forKeys: keys)
            if values?.isSymbolicLink == true {
                var isDirectory: ObjCBool = false
                let target = child.resolvingSymlinksInPath()
                guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            } else if values?.isDirectory == true {
                if recursive, values?.isPackage != true, !isPackage(child) {
                    collectMediaFiles(in: child, subfolders: subfolders + [child.lastPathComponent], recursive: true, into: &found)
                }
                continue
            }
            if FolderWatcher.isMediaFile(child) { found.append(BatchFile(source: child, subfolders: subfolders)) }
        }
    }

    /// A `.parola` bundle is a package even on a Mac where the app never registered the type.
    static func isPackage(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "parola" || (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }

    /// Under --output-dir at the file's path in its folder, or beside the file when there is none.
    static func target(for file: BatchFile, outputDir: URL?, format: ExportFormat) -> URL {
        let name = "\(file.source.deletingPathExtension().lastPathComponent).\(format.fileExtension)"
        guard let outputDir else { return file.source.deletingLastPathComponent().appendingPathComponent(name) }
        return file.subfolders.reduce(outputDir) { $0.appendingPathComponent($1, isDirectory: true) }.appendingPathComponent(name)
    }
}
