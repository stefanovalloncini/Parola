import Foundation

/// Transcripts made outside the app: by the command line tool, or by a program connected through MCP.
public enum ToolTranscripts {
    /// The app's setting that keeps them in the library when a call doesn't say either way.
    public static let keptInLibraryKey = "keepsToolTranscripts"

    public static func keptInLibrary(from defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: keptInLibraryKey)
    }
}
