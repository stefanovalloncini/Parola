import Foundation
import ParolaCore

enum TranscribeFormat: String, CaseIterable, Sendable {
    case txt
    case md
    case srt
    case vtt
    case json

    func render(_ transcript: Transcript) throws -> String {
        if transcript.translation != nil {
            var spec = ExportSpec.standard(for: exportFormat)
            spec.options.content = .both
            return try Exporters.exporter(for: spec).renderText(transcript)
        }
        // txt is the one shape that is not an export: the tool contract promises the joined plain text.
        guard self != .txt else { return transcript.text }
        return try Exporters.exporter(for: exportFormat).renderText(transcript)
    }

    var exportFormat: ExportFormat {
        switch self {
        case .txt:  return .txt
        case .md:   return .md
        case .srt:  return .srt
        case .vtt:  return .vtt
        case .json: return .json
        }
    }
}

/// The arguments of one `parola_transcribe` call, parsed and validated before any audio is touched.
struct TranscribeRequest: Sendable {
    /// The file, or a conversation's first track.
    let sourceURL: URL
    /// A conversation recorded one file per speaker, transcribed as one transcript; nil for a single file.
    let tracks: [ConversationTrack]?
    let options: TranscriptionOptions
    let format: TranscribeFormat
    let outputURL: URL?
    let save: Bool
    let skipDuplicates: Bool
    /// The language to translate the finished transcript into, keeping the original beside it.
    let translateTo: String?
    /// A library folder path the saved entry is filed in; only read when `save` is set.
    let folder: String?

    init(args: [String: Any]) throws {
        tracks = try Self.tracks(args["tracks"])
        if tracks != nil, Self.text(args["path"]) != nil {
            throw MCPToolError("Pass either path or tracks, not both.")
        }
        guard let path = Self.text(args["path"]) ?? tracks?.first?.url.path else {
            throw MCPToolError("Missing required argument: path")
        }
        let name = (Self.text(args["format"]) ?? TranscribeFormat.txt.rawValue).lowercased()
        guard let format = TranscribeFormat(rawValue: name) else {
            let known = TranscribeFormat.allCases.map(\.rawValue).joined(separator: ", ")
            throw MCPToolError("Unknown format \"\(name)\". Use one of: \(known).")
        }
        sourceURL = URL(fileURLWithPath: path)
        self.format = format
        options = TranscriptionOptions(
            model: Self.text(args["model"]),
            language: Self.text(args["language"]),
            task: args["translate"] as? Bool == true ? .translate : .transcribe,
            initialPrompt: Self.text(args["initial_prompt"])
        )
        outputURL = try Self.outputURL(args["output_path"])
        save = args["save"] as? Bool ?? false
        skipDuplicates = args["skip_duplicates"] as? Bool ?? false
        translateTo = InstalledPairTranslator.target(Self.text(args["translate_to"]))
        if translateTo != nil, options.task == .translate {
            throw MCPToolError("translate and translate_to can't be combined: translate replaces what was said with English.")
        }
        folder = Self.text(args["folder"])
        if folder != nil, !save {
            throw MCPToolError("folder files the transcript in the library, so it needs save: true.")
        }
    }

    /// Each `{path, speaker}` object of the `tracks` argument; a missing speaker is the file's name without its extension.
    private static func tracks(_ value: Any?) throws -> [ConversationTrack]? {
        guard let value else { return nil }
        guard let items = value as? [[String: Any]] else {
            throw MCPToolError("tracks must be a list of objects, each with a path and an optional speaker.")
        }
        let tracks = try items.map { item in
            guard let path = text(item["path"]) else { throw MCPToolError("Every track needs a path.") }
            let url = URL(fileURLWithPath: path)
            guard let speaker = item["speaker"], !(speaker is NSNull) else { return ConversationTrack(url: url) }
            guard let name = text(speaker) else {
                throw MCPToolError("A track's speaker can't be empty: leave it out to use the file's name.")
            }
            return ConversationTrack(url: url, speaker: name)
        }
        if let problem = ConversationTracks.problem(in: tracks) { throw MCPToolError(problem.description) }
        return tracks
    }

    /// Writes the rendered transcript where the call asked for it, creating missing parents, and
    /// returns that file. Nil when the call carried no `output_path`.
    func writeOutput(_ rendered: String) throws -> URL? {
        guard let outputURL else { return nil }
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(rendered.utf8).write(to: outputURL, options: .atomic)
        return outputURL
    }

    private static func outputURL(_ value: Any?) throws -> URL? {
        guard let path = text(value) else { return nil }
        // Resolving a relative path against the server's working directory would drop the file
        // somewhere neither the client nor the user can predict.
        guard path.hasPrefix("/") else {
            throw MCPToolError("output_path must be an absolute path, got \"\(path)\".")
        }
        let url = URL(fileURLWithPath: path)
        try requireWritable(url)
        return url
    }

    /// Probed before the run starts: an hour of transcription must not end on an unwritable path.
    private static func requireWritable(_ url: URL) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        if fm.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard !isDirectory.boolValue else {
                throw MCPToolError("output_path \"\(url.path)\" is a directory, not a file.")
            }
            guard fm.isWritableFile(atPath: url.path) else {
                throw MCPToolError("output_path \"\(url.path)\" is not writable.")
            }
            return
        }
        var ancestor = url.deletingLastPathComponent()
        while !fm.fileExists(atPath: ancestor.path, isDirectory: &isDirectory) {
            let parent = ancestor.deletingLastPathComponent()
            guard parent != ancestor else { break }
            ancestor = parent
        }
        guard isDirectory.boolValue, fm.isWritableFile(atPath: ancestor.path) else {
            throw MCPToolError("output_path \"\(url.path)\" is not writable: \(ancestor.path) is not a folder this can write into.")
        }
    }

    /// An argument's text, trimmed; blank or missing reads as not given, so both engine tools read their options alike.
    static func text(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Stands in for a transcript that went to a file: what landed where, plus enough of the head to
/// see it worked. Keeps a long recording out of the client's context.
enum TranscribeReport {
    static let previewCharacters = 500
    static let noSpeechNote = "No speech detected: the transcript is empty."

    static func text(
        for transcript: Transcript,
        rendered: String,
        format: TranscribeFormat,
        outputURL: URL
    ) -> String {
        let count = transcript.segments.count
        let duration = transcript.durationSeconds ?? transcript.segments.last?.end ?? 0
        let body = rendered.isEmpty ? noSpeechNote : "Preview:\n\(preview(of: rendered))"
        return """
        Wrote \(format.rawValue) to \(outputURL.path)
        \(count) segment\(count == 1 ? "" : "s"), \(Format.timestampHHMMSS(duration))

        \(body)
        """
    }

    /// What the run cost, as a sentence and as the two keys a caller parses. Nil for a transcript
    /// that never ran through a file transcription.
    static func timingNote(for transcript: Transcript) -> String? {
        guard let seconds = transcript.transcriptionSeconds else { return nil }
        var lines = [
            TranscriptionSpeed.runSummary(seconds: seconds, audioSeconds: transcript.durationSeconds),
            "transcription_seconds: \(String(format: "%.2f", seconds))",
        ]
        if let factor = TranscriptionSpeed.factor(
            audioSeconds: transcript.durationSeconds, transcriptionSeconds: seconds
        ) {
            lines.append("speed_factor: \(String(format: "%.2f", factor))")
        }
        return lines.joined(separator: "\n")
    }

    static func preview(of rendered: String) -> String {
        let head = rendered.prefix(previewCharacters)
        return head.count < rendered.count ? head + "…" : String(head)
    }
}
