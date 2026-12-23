import Foundation
import ParolaCore

/// What became of a finished take's text.
public enum DictationOutcome: Sendable, Equatable, Codable {
    case inserted
    case onClipboard(reason: String)
    case notInserted(reason: String)
    case empty

    public var reason: String? {
        switch self {
        case .onClipboard(let reason), .notInserted(let reason): reason
        case .inserted, .empty: nil
        }
    }
}

/// What a take hands over after it finalizes: the audio it kept, the model it ran on and the language.
public struct DictationTakeDetails: Sendable, Equatable {
    public var audioURL: URL?
    public var model: String?
    public var language: String?
    /// The capture stopped saving before the key was let go, as on a full disk: the text covers only the start.
    public var endedEarly: Bool

    public init(audioURL: URL? = nil, model: String? = nil, language: String? = nil, endedEarly: Bool = false) {
        self.audioURL = audioURL
        self.model = model
        self.language = language
        self.endedEarly = endedEarly
    }
}

/// One finished take, built by the coordinator after its text has been inserted or has failed to be.
public struct DictationTakeReport: Sendable, Equatable {
    public var endedAt: Date
    public var duration: TimeInterval
    public var target: DictationTarget?
    public var rawText: String
    public var finalText: String
    public var outcome: DictationOutcome
    public var details: DictationTakeDetails
    public var cleanupFailure: DictationCleanupFailure?
    public var edit: DictationEdit?
    public var translatesInto: String?
    public var styleID: String?

    public init(
        endedAt: Date, duration: TimeInterval, target: DictationTarget?, rawText: String, finalText: String,
        outcome: DictationOutcome, details: DictationTakeDetails, cleanupFailure: DictationCleanupFailure? = nil,
        edit: DictationEdit? = nil, translatesInto: String? = nil, styleID: String? = nil
    ) {
        self.endedAt = endedAt
        self.duration = duration
        self.target = target
        self.rawText = rawText
        self.finalText = finalText
        self.outcome = outcome
        self.details = details
        self.cleanupFailure = cleanupFailure
        self.edit = edit
        self.translatesInto = translatesInto
        self.styleID = styleID
    }
}

public enum DictationHistoryRetention: String, CaseIterable, Sendable {
    case oneDay, sevenDays, thirtyDays, forever

    public static let audioLimit: TimeInterval = 7 * 86_400

    public var interval: TimeInterval? {
        switch self {
        case .oneDay: 86_400
        case .sevenDays: 7 * 86_400
        case .thirtyDays: 30 * 86_400
        case .forever: nil
        }
    }

    /// Audio never outlives seven days, or the limit when that is shorter.
    public var audioInterval: TimeInterval { min(interval ?? Self.audioLimit, Self.audioLimit) }

    public func keepsText(of date: Date, now: Date) -> Bool {
        interval.map { now.timeIntervalSince(date) < $0 } ?? true
    }

    public func keepsAudio(of date: Date, now: Date) -> Bool {
        now.timeIntervalSince(date) < audioInterval
    }
}

/// One kept dictation, stored as `records/<id>.json`.
public struct DictationRecord: Codable, Sendable, Equatable, Identifiable {
    public static let currentVersion = 1

    public var version: Int
    public var id: UUID
    public var date: Date
    public var duration: TimeInterval
    public var bundleID: String?
    public var appName: String?
    /// The URL's host only, when the take had read a URL.
    public var host: String?
    public var rawText: String
    public var finalText: String
    public var outcome: DictationOutcome
    public var model: String?
    public var language: String?
    public var audioFileName: String?
    public var libraryEntryID: String?
    /// Set when the take's clean-up failed and its text went in as spoken; absent from records older builds wrote.
    public var cleanupFailure: DictationCleanupFailure?
    /// A take cut off by a quit or a crash, brought back from its audio and not transcribed yet.
    public var interrupted: Bool?
    /// Set on an edit by voice: `rawText` is the instruction as heard and `finalText` the edited text.
    public var edit: DictationEdit?
    /// The language a translated take was meant for; `finalText` is in it unless `cleanupFailure` says it went in as spoken.
    public var translatesInto: String?
    /// The id of the prompt the take's style ran; nil on Voice and in records older builds wrote.
    public var styleID: String?

    public init(
        id: UUID = UUID(), date: Date, duration: TimeInterval, bundleID: String? = nil, appName: String? = nil,
        host: String? = nil, rawText: String, finalText: String, outcome: DictationOutcome, model: String? = nil,
        language: String? = nil, audioFileName: String? = nil, libraryEntryID: String? = nil,
        cleanupFailure: DictationCleanupFailure? = nil, interrupted: Bool? = nil, edit: DictationEdit? = nil,
        translatesInto: String? = nil, styleID: String? = nil
    ) {
        self.version = Self.currentVersion
        self.id = id
        self.date = date
        self.duration = duration
        self.bundleID = bundleID
        self.appName = appName
        self.host = host
        self.rawText = rawText
        self.finalText = finalText
        self.outcome = outcome
        self.model = model
        self.language = language
        self.audioFileName = audioFileName
        self.libraryEntryID = libraryEntryID
        self.cleanupFailure = cleanupFailure
        self.interrupted = interrupted
        self.edit = edit
        self.translatesInto = translatesInto
        self.styleID = styleID
    }

    public var isInterrupted: Bool { interrupted == true }

    /// The language the text was put into; nil for a take that wasn't meant for another one or that went in as spoken.
    public var translatedInto: String? {
        if case .notTranslated? = cleanupFailure { return nil }
        return hasText ? translatesInto : nil
    }

    /// The first line of the text, cut near 48 characters on a word boundary.
    public var headline: String { Self.headline(of: finalText.isEmpty ? rawText : finalText) }

    public static func headline(of text: String, limit: Int = 48) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        guard line.count > limit else { return line }
        let head = line.prefix(limit)
        if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) > limit / 2 {
            return String(head[..<space]) + "…"
        }
        return String(head) + "…"
    }

    public var textDiffers: Bool { rawText != finalText && !rawText.isEmpty && !finalText.isEmpty }

    /// What Copy Original copies: the text an edit replaced, or what was said before clean-up changed it.
    public var originalText: String? {
        if let edit { return edit.original.isEmpty ? nil : edit.original }
        return textDiffers ? rawText : nil
    }
    public var hasText: Bool { !finalText.isEmpty }
}

/// Which finished takes become records.
public enum DictationHistoryPolicy {
    public static let minimumEmptyDuration: TimeInterval = 1

    /// Nothing for a password field or an edit that changed nothing. An empty take counts only when it kept audio and lasted a second, so Transcribe Again can try it.
    public static func record(for report: DictationTakeReport, id: UUID = UUID()) -> DictationRecord? {
        if report.target?.isSecure == true { return nil }
        if report.edit != nil, report.outcome == .empty { return nil }
        if report.outcome == .empty {
            guard report.details.audioURL != nil, report.duration >= minimumEmptyDuration else { return nil }
        }
        return DictationRecord(
            id: id, date: report.endedAt, duration: report.duration,
            bundleID: report.target?.bundleID, appName: report.target?.appName, host: report.target?.url?.host,
            rawText: report.rawText, finalText: report.finalText, outcome: report.outcome,
            model: report.details.model, language: report.details.language, cleanupFailure: report.cleanupFailure,
            edit: report.edit, translatesInto: report.translatesInto, styleID: report.styleID
        )
    }
}
