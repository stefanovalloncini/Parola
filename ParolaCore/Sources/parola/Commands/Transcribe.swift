import ArgumentParser
import Foundation
import os
import ParolaCore

struct Transcribe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "transcribe",
        abstract: "Transcribe an audio or video file."
    )

    @Argument(help: "Path to one or more audio/video files, or a single link to a page or to an audio or video file. Multiple paths require --output-dir, unless --tracks makes them one conversation.")
    var inputs: [String]

    @Option(name: .shortAndLong, help: "Model variant (e.g. openai_whisper-large-v3_turbo). Defaults to the recommended model — Apple Speech on macOS 26, no download.")
    var model: String?

    @Option(name: .shortAndLong, help: "Language code (e.g. en, it, fr). Omit to auto-detect.")
    var language: String?

    @Flag(help: "Have Whisper write English instead of the spoken language. To keep both texts, use --translate-to.")
    var translate: Bool = false

    @Option(name: .long, help: "Also translate the transcript into this language (en, it, fr, ...) and keep both texts. Uses Apple Translation on this Mac, over a language pair that is already downloaded; a pair that isn't is reported, and the transcript is written without it.")
    var translateTo: String?

    @Option(name: .shortAndLong, help: "Output format: txt | md | html | docx | pdf | csv | tsv | srt | vtt | json | jsonl | fcpxml | lrc.")
    var format: ExportFormat = .txt

    @Option(name: .shortAndLong, help: "Write output to this path. Defaults to stdout. Ignored when multiple inputs are given.")
    var output: String?

    @Option(name: .long, help: "Directory to write transcripts to when transcribing multiple files. Required for batch.")
    var outputDir: String?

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

    @Flag(name: .long, help: "Treat the files as one conversation with one file per speaker, 2 to 8 files that start at the same moment. Each file is transcribed on its own and every line is labelled with its file's speaker; a voice that leaks into another microphone is written once. --save keeps a mix of all the files as the bundle's audio.")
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

    @Flag(name: .long, help: "Skip a file the library already holds instead of transcribing it again.")
    var skipDuplicates: Bool = false

    @Option(name: .long, help: "Library folder to check for duplicates. Defaults to the app's library.")
    var library: String?

    func validate() throws {
        try validateTracks()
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
        ParolaLog.info(.cli, "transcribe started", [.count: .int(inputs.count)])
        if tracks { return try await transcribeConversation() }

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

        if resolved.count == 1 {
            try await transcribeSingle(input: resolved[0], options: opts)
        } else {
            try ParolaCLI.features.require(.batch)
            let kept = await keepingNewFiles(resolved.map(\.url))
            guard !kept.isEmpty else { return }
            try await transcribeBatch(urls: kept, options: opts)
        }
    }

    /// Prints the notice for every file the library already holds, and drops them when
    /// `--skip-duplicates` says to.
    private func keepingNewFiles(_ urls: [URL]) async -> [URL] {
        let lookups = await DuplicateNotice.lookups(for: urls, in: libraryStore(at: library))
        var kept: [URL] = []
        for (url, lookup) in zip(urls, lookups) {
            guard let existing = lookup.entry else {
                kept.append(url)
                continue
            }
            stderr(DuplicateNotice.text(for: existing, skipping: skipDuplicates))
            if !skipDuplicates { kept.append(url) }
        }
        return kept
    }

    enum ResolvedInput {
        case file(URL)
        case youtube(URL)
        var url: URL { switch self { case .file(let u), .youtube(let u): return u } }
        var isURL: Bool { if case .youtube = self { return true } else { return false } }
        var entrySource: EntrySource { isURL ? .web : .file }
    }

    private static func resolveInput(_ raw: String) throws -> ResolvedInput {
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            guard let url = URL(string: raw), url.isWebLink else {
                throw usageError("That isn't a web address. Got: \(raw)")
            }
            return .youtube(url)
        }
        let url = URL(fileURLWithPath: raw).resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw usageError("File not found: \(url.path)")
        }
        return .file(url)
    }

    private func transcribeSingle(input: ResolvedInput, options: TranscriptionOptions) async throws {
        let emitter = MCPProgressEmitter(enabled: mcp)

        if case .file(let url) = input, await keepingNewFiles([url]).isEmpty { return }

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
            try emitTranscript(
                transcript, sourceURL: url, entrySource: input.entrySource, notes: [translationNote], emitter: emitter
            )
            return
        }

        let session = TranscriptionSession()
        let modelName = options.model ?? "model"
        let progress = ProgressReporter(label: "downloading \(modelName)")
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
        case .file(let url):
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
        let check = CheckProgress(source: source, showsBars: !mcp, emitter: emitter)
        var transcript = try await withStdoutRedirectedToStderr {
            try await session.transcribe(
                source: source,
                options: options,
                downloadProgress: { p in
                    progress.update(p)
                    emitter.progress(.downloading, fraction: p, detail: modelName)
                },
                progressHandler: { check.reached($0) },
                stageHandler: { stage in
                    progress.finish()
                    check.entered(stage)
                }
            )
        }
        check.entered(nil)
        progress.finish()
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
        reportTiming(transcript)
        try emitTranscript(
            transcript, sourceURL: sourceURL, entrySource: input.entrySource, title: link?.title,
            notes: [translationNote], emitter: emitter
        )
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

    private func emitTranscript(
        _ transcript: Transcript,
        sourceURL: URL,
        entrySource: EntrySource,
        title: String? = nil,
        conversationSpeakers: [String]? = nil,
        notes: [TranslationNote?] = [],
        emitter: MCPProgressEmitter
    ) throws {
        let notes = notes.compactMap { $0 }
        if !mcp { notes.forEach(report) }
        let exporter = Exporters.exporter(for: Self.spec(for: format, translated: transcript.translation != nil))
        emitter.progress(.exporting, detail: format.rawValue)

        if mcp {
            let rendered = try exporter.renderText(transcript)
            emitter.result(text: rendered, notes: notes.map(\.message))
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

    /// A translated transcript writes both texts wherever the format can hold two.
    static func spec(for format: ExportFormat, translated: Bool) -> ExportSpec {
        var spec = ExportSpec.standard(for: format)
        if translated, format.contentChoices.contains(.both) { spec.options.content = .both }
        return spec
    }

    private func transcribeBatch(urls: [URL], options: TranscriptionOptions) async throws {
        guard let outputDir else {
            throw usageError("Multiple inputs require --output-dir.")
        }
        let outDirURL = URL(fileURLWithPath: outputDir)
        try FileManager.default.createDirectory(at: outDirURL, withIntermediateDirectories: true)

        let jobs = urls.map { BatchJob(url: $0) }
        let queue = BatchQueue(features: ParolaCLI.features)
        let events = await queue.process(jobs: jobs, options: options)

        let jobByID = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0) })
        for await event in events {
            switch event {
            case .started(let id):
                if let job = jobByID[id] { stderr("▶ \(job.url.lastPathComponent)") }
            case .completed(let id, let transcript):
                guard let job = jobByID[id] else { continue }
                let target = outDirURL.appendingPathComponent("\(job.displayName).\(format.fileExtension)")
                let (finished, translationNote) = await translatingIfAsked(TranscriptPostProcessor.orthographyOnly.apply(transcript))
                if !mcp, let translationNote { report(translationNote) }
                let rendered = try Exporters.exporter(for: Self.spec(for: format, translated: finished.translation != nil))
                    .render(finished)
                try rendered.write(to: target, options: .atomic)
                stderr("✓ \(job.url.lastPathComponent) → \(target.path)")
                warnIfLanguageAssumed(transcript)
                warnIfSpeakersSkipped(transcript)
                reportTiming(transcript)
            case .failed(let id, let reason, _):
                if let job = jobByID[id] { stderr("✘ \(job.url.lastPathComponent): \(reason)") }
            case .cancelled(let id):
                if let job = jobByID[id] { stderr("⨯ \(job.url.lastPathComponent): cancelled") }
            case .progress, .stage:
                break
            case .finished:
                if verbose { stderr("Batch done (\(urls.count) files).") }
            }
        }
    }
}

/// A check after the decode (the endings, the languages) reports how far it has got on the file's own seconds; only
/// they get a bar, since a decode streams no progress the CLI shows. The file's length is read when a check starts,
/// and each whole percent goes out once.
private struct CheckProgress: Sendable {
    private struct State {
        var checking: TranscribeStage?
        var duration: Double?
        var reached: Double?
        var percent = -1
        var bar: ProgressReporter?
    }

    let source: any AudioSource
    let showsBars: Bool
    let emitter: MCPProgressEmitter
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(source: any AudioSource, showsBars: Bool, emitter: MCPProgressEmitter) {
        self.source = source
        self.showsBars = showsBars
        self.emitter = emitter
    }

    private static func label(of stage: TranscribeStage) -> String {
        stage == .checkingSignOffs ? "checking the endings" : "checking for other languages"
    }

    func entered(_ stage: TranscribeStage?) {
        let checking = stage.flatMap { $0 == .checkingSignOffs || $0 == .checkingLanguages ? $0 : nil }
        let (changed, finished) = state.withLock { state -> (Bool, ProgressReporter?) in
            guard state.checking != checking else { return (false, nil) }
            defer {
                state.checking = checking
                state.percent = -1
                state.reached = nil
                state.duration = nil
                state.bar = checking.flatMap { showsBars ? ProgressReporter(label: Self.label(of: $0)) : nil }
            }
            return (true, state.bar)
        }
        finished?.finish()
        guard changed, checking != nil else { return }
        Task { [source] in
            let duration = await AsyncTimeout.run(FileReadDeadline.header) { await source.estimatedDuration() } ?? nil
            let latest = state.withLock { state in
                state.duration = duration
                return state.reached ?? 0
            }
            reached(latest)
        }
    }

    func reached(_ seconds: Double) {
        let update: (stage: TranscribeStage, fraction: Double, bar: ProgressReporter?)? = state.withLock { state in
            guard let stage = state.checking else { return nil }
            state.reached = seconds
            guard let duration = state.duration, duration > 0 else { return nil }
            let fraction = min(1, max(0, seconds / duration))
            guard Int(fraction * 100) != state.percent else { return nil }
            state.percent = Int(fraction * 100)
            return (stage, fraction, state.bar)
        }
        guard let update else { return }
        update.bar?.update(update.fraction)
        emitter.progress(update.stage == .checkingSignOffs ? .checkingSignOffs : .checkingLanguages, fraction: update.fraction)
    }
}

extension ExportFormat: ExpressibleByArgument {}

extension Transcribe {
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
    private func transcribeConversation() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(ConversationScratch.commandLinePrefix + UUID().uuidString)
        let cleanup = InterruptCleanup { try? FileManager.default.removeItem(at: scratch) }
        defer { cleanup.stop() }
        try await transcribeConversation(session: TranscriptionSession(), scratch: scratch)
    }

    /// One transcript from one file per speaker, written as a single file's is; --save keeps the tracks' mix as its audio. A killed run's folder goes first.
    func transcribeConversation(session: TranscriptionSession, scratch: URL) async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        await ConversationScratch.sweep(in: scratch.deletingLastPathComponent(), prefix: ConversationScratch.commandLinePrefix)
        let mixdown = save == nil ? nil : scratch.appendingPathComponent("conversation.m4a")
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
        try emitTranscript(
            transcript, sourceURL: mixdown ?? scratch, entrySource: .file, title: ConversationTracks.title(for: urls),
            conversationSpeakers: try conversationTracks(urls).map(\.speaker),
            notes: [translationNote], emitter: MCPProgressEmitter(enabled: mcp)
        )
    }
}
