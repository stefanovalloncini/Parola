import AppIntents
import Foundation
import UniformTypeIdentifiers

@available(macOS 26.0, iOS 26.0, *)
public enum TranscriptExportFormat: String, AppEnum {
    case txt, md, srt, vtt, html, docx, pdf, json

    public static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Format")
    public static let caseDisplayRepresentations: [TranscriptExportFormat: DisplayRepresentation] = [
        .txt: "Plain Text",
        .md: "Markdown",
        .srt: "SubRip Subtitles",
        .vtt: "WebVTT Subtitles",
        .html: "HTML",
        .docx: "Word Document",
        .pdf: "PDF",
        .json: "JSON"
    ]

    var exportFormat: ExportFormat {
        ExportFormat(rawValue: rawValue) ?? .txt
    }
}

@available(macOS 26.0, iOS 26.0, *)
public struct SearchTranscriptsIntent: AppIntent {
    public static let title: LocalizedStringResource = "Search Transcripts"
    public static let description = IntentDescription("Finds transcripts by title, spoken words or summary.")
    #if os(iOS)
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    #endif

    @Parameter(title: "Search For", requestValueDialog: "What do you want to search for?")
    public var text: String

    public static var parameterSummary: some ParameterSummary {
        Summary("Search transcripts for \(\.$text)")
    }

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<[TranscriptEntity]> & ProvidesDialog {
        let found = await TranscriptEntityLookup.search(text, in: .current)
        let dialog: IntentDialog = switch found.count {
        case 0: "I found no transcripts for that."
        case 1: "I found 1 transcript: \(found[0].title)."
        default: "I found \(found.count) transcripts."
        }
        return .result(value: found, dialog: dialog)
    }
}

@available(macOS 26.0, iOS 26.0, *)
public struct OpenTranscriptIntent: OpenIntent {
    public static let title: LocalizedStringResource = "Open Transcript"
    public static let description = IntentDescription("Opens a transcript in Parola.")
    public static let openAppWhenRun: Bool = true

    @Parameter(title: "Transcript")
    public var target: TranscriptEntity

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        guard await !TranscriptEntityLookup.entities(for: [target.id], in: .current).isEmpty else {
            throw ParolaIntentError.transcriptNotFound
        }
        if let openEntry = IntentPerformers.openEntry {
            try await openEntry(target.id)
        } else {
            NotificationCenter.default.post(name: .parolaOpenEntry, object: nil, userInfo: ["id": target.id])
        }
        return .result()
    }
}

@available(macOS 26.0, iOS 26.0, *)
public struct GetTranscriptTextIntent: AppIntent {
    public static let title: LocalizedStringResource = "Get Transcript Text"
    public static let description = IntentDescription("Returns the full text of a transcript.")
    #if os(iOS)
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    #endif

    @Parameter(title: "Transcript")
    public var transcript: TranscriptEntity

    public static var parameterSummary: some ParameterSummary {
        Summary("Get the text of \(\.$transcript)")
    }

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await TranscriptEntityLookup.text(of: transcript.id, in: .current))
    }
}

@available(macOS 26.0, iOS 26.0, *)
public struct GetTranscriptSummaryIntent: AppIntent {
    public static let title: LocalizedStringResource = "Get Summary"
    public static let description = IntentDescription("Returns the summary Parola saved for a transcript.")
    #if os(iOS)
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    #endif

    @Parameter(title: "Transcript")
    public var transcript: TranscriptEntity

    public static var parameterSummary: some ParameterSummary {
        Summary("Get the summary of \(\.$transcript)")
    }

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = try await TranscriptEntityLookup.summary(of: transcript.id, in: .current)
        return .result(value: text, dialog: "\(text)")
    }
}

@available(macOS 26.0, iOS 26.0, *)
public struct AddToNoteIntent: AppIntent {
    public static let title: LocalizedStringResource = "Add to Note"
    public static let description = IntentDescription(
        "Adds text to the note on a transcript line: the line spoken at the time you give, or the last line."
    )
    #if os(iOS)
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    #endif

    @Parameter(title: "Text", requestValueDialog: "What do you want to add?")
    public var text: String

    @Parameter(title: "Transcript")
    public var transcript: TranscriptEntity

    @Parameter(title: "At Second", description: "Seconds from the start of the recording. Leave it empty for the last line.")
    public var seconds: Double?

    public static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$text) to the note in \(\.$transcript)") {
            \.$seconds
        }
    }

    public init() {}

    public func perform() async throws -> some IntentResult & ProvidesDialog {
        try await TranscriptEntityLookup.addToNote(text, at: seconds, of: transcript.id, in: .current)
        return .result(dialog: "Added to the note in \(transcript.title).")
    }
}

@available(macOS 26.0, iOS 26.0, *)
public struct ExportTranscriptIntent: AppIntent {
    public static let title: LocalizedStringResource = "Export Transcript"
    public static let description = IntentDescription("Exports a transcript as a file you can pass to another action.")
    #if os(iOS)
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    #endif

    @Parameter(title: "Transcript")
    public var transcript: TranscriptEntity

    @Parameter(title: "Format", default: .txt)
    public var format: TranscriptExportFormat

    public static var parameterSummary: some ParameterSummary {
        Summary("Export \(\.$transcript) as \(\.$format)")
    }

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        let (title, content, takeNotes) = try await TranscriptEntityLookup.exportable(transcript.id, in: .current)
        let exportFormat = format.exportFormat
        var spec = await MainActor.run { IntentPerformers.exportSpec?(exportFormat) } ?? ExportSpec.standard(for: exportFormat)
        spec.options.documentTitle = title
        spec.options.takeNotes = takeNotes
        let data = try Exporters.exporter(for: spec).render(content)
        let unsafe = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let cleaned = title.components(separatedBy: unsafe).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        let name = cleaned.isEmpty ? "Transcript" : cleaned
        let type = UTType(filenameExtension: exportFormat.fileExtension) ?? .data
        return .result(value: IntentFile(data: data, filename: "\(name).\(exportFormat.fileExtension)", type: type))
    }
}
