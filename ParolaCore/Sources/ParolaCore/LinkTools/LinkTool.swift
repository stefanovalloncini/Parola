#if os(macOS)
import Foundation

/// The two programs Parola downloads for links from YouTube and other sites.
public enum LinkTool: String, CaseIterable, Sendable, Codable {
    case ytDlp = "yt-dlp"
    case deno

    public var displayName: String {
        switch self {
        case .ytDlp: "yt-dlp"
        case .deno: "Deno"
        }
    }

    /// What sits in the Tools folder under this name: Deno's file, or yt-dlp's folder.
    var unitName: String { rawValue }

    /// yt-dlp ships as a folder: its program and an `_internal` folder beside it. Deno ships as one file.
    var isFolder: Bool { self == .ytDlp }

    /// The program that starts the tool.
    var executableName: String {
        switch self {
        case .ytDlp: "yt-dlp_macos"
        case .deno: "deno"
        }
    }

    var release: LinkToolRelease {
        switch self {
        case .ytDlp:
            LinkToolRelease(
                repository: "yt-dlp/yt-dlp",
                asset: "yt-dlp_macos.zip",
                checksumAsset: "SHA2-256SUMS"
            )
        case .deno:
            LinkToolRelease(
                repository: "denoland/deno",
                asset: "deno-aarch64-apple-darwin.zip",
                checksumAsset: "deno-aarch64-apple-darwin.zip.sha256sum"
            )
        }
    }
}

extension LinkTool: LogSafe {
    public var logToken: String { rawValue }
}

/// Where a tool's build and its checksum are published. Both are zip archives.
struct LinkToolRelease: Sendable, Equatable {
    let repository: String
    let asset: String
    let checksumAsset: String

    func assetURL(tag: String) -> URL { downloadURL(tag: tag, name: asset) }

    func checksumURL(tag: String) -> URL { downloadURL(tag: tag, name: checksumAsset) }

    private func downloadURL(tag: String, name: String) -> URL {
        URL(string: "https://github.com/\(repository)/releases/download/\(tag)/\(name)")!
    }

    /// A tag becomes part of a URL path, so only the characters release names use are accepted.
    static func isPlausible(tag: String) -> Bool {
        !tag.isEmpty && tag.count <= 40 && tag.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
    }

    /// The SHA-256 on the line that names this release's asset exactly, in `sha256sum`'s `<hash>  <name>` format.
    func expectedChecksum(in sums: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard parts.count == 2 else { continue }
            let name = parts[1].drop { $0 == " " || $0 == "*" }
            guard name == asset else { continue }
            let hash = parts[0].lowercased()
            if hash.count == 64, hash.allSatisfy(\.isHexDigit) { return hash }
        }
        return nil
    }
}
#endif
