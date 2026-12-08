import Foundation

/// Emits MCP-shaped NDJSON progress on stderr and a single result block on stdout when `--mcp` is set.
public struct MCPProgressEmitter: Sendable {
    public enum Stage: String, Sendable {
        case downloading
        case loading
        case transcribing
        case checkingSignOffs
        case checkingLanguages
        case exporting
        case finished
    }

    public let enabled: Bool
    private let progressOutput: @Sendable (Data) -> Void

    public init(enabled: Bool) {
        self.init(enabled: enabled) { FileHandle.standardError.write($0) }
    }

    init(enabled: Bool, progressOutput: @escaping @Sendable (Data) -> Void) {
        self.enabled = enabled
        self.progressOutput = progressOutput
    }

    public func progress(_ stage: Stage, fraction: Double? = nil, detail: String? = nil) {
        guard enabled else { return }
        var payload: [String: Any] = [
            "type": "progress",
            "stage": stage.rawValue,
        ]
        if let fraction { payload["fraction"] = fraction }
        if let detail { payload["detail"] = detail }
        guard let line = Self.line(payload) else { return }
        progressOutput(line)
    }

    public func result(text: String, notes: [String] = [], isError: Bool = false) {
        guard enabled else { return }
        let payload: [String: Any] = [
            "content": ([text] + notes).map { ["type": "text", "text": $0] },
            "isError": isError,
        ]
        guard let line = Self.line(payload) else { return }
        FileHandle.standardOutput.write(line)
    }

    public func error(_ message: String) {
        result(text: message, isError: true)
    }

    private static func line(_ payload: [String: Any]) -> Data? {
        guard var data = try? JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes]) else { return nil }
        data.append(0x0A)
        return data
    }
}
