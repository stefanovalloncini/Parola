#if os(macOS)
import Foundation

/// Why setting up, updating or removing Parola's yt-dlp and Deno failed.
public enum LinkToolsFailure: Error, Sendable, Equatable {
    case unreachable
    case refused(httpStatus: Int?)
    /// The file doesn't match the checksum its release publishes, or the release publishes none. Parola deleted it.
    case checksumMismatch(LinkTool)
    /// The tool downloaded and passed its checksum, but doesn't start on this Mac.
    case doesNotRun(LinkTool)
    /// The folder can't be written or cleared. The detail is the system's own wording, for the person reading it and never for the log.
    case cannotSave(detail: String)
}

extension LinkToolsFailure: LogSafe {
    public var logToken: String {
        switch self {
        case .unreachable: "unreachable"
        case .refused(let status): status.map { "refused.\($0)" } ?? "refused"
        case .checksumMismatch(let tool): "checksumMismatch.\(tool.logToken)"
        case .doesNotRun(let tool): "doesNotRun.\(tool.logToken)"
        case .cannotSave: "cannotSave"
        }
    }
}

extension LinkToolsFailure: LocalizedError, CustomStringConvertible {
    public var description: String {
        switch self {
        case .unreachable:
            "Parola couldn't reach GitHub. Check your internet connection and try again."
        case .refused(let status):
            (status.map { "GitHub refused the download (HTTP \($0))." } ?? "GitHub refused the download.") + " Try again later."
        case .checksumMismatch(let tool):
            "The \(tool.displayName) download didn't match its published checksum, so Parola deleted it. Try again later."
        case .doesNotRun(let tool):
            "\(tool.displayName) downloaded, but it doesn't run on this Mac."
        case .cannotSave(let detail):
            "Parola couldn't change its tools folder. \(detail)"
        }
    }

    public var errorDescription: String? { description }
}
#endif
