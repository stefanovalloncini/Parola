import Foundation

/// A language model Parola downloads and runs on this Mac, pinned to one file at one revision of its repository.
public struct LocalLanguageModel: Sendable, Hashable, Identifiable {
    public struct Sampling: Sendable, Hashable, Codable {
        public let temperature: Float
        public let topP: Float
        public let topK: Int32
        public let presencePenalty: Float
    }

    public let id: String
    public let displayName: String
    public let repo: String
    public let revision: String
    public let file: String
    public let sizeBytes: Int64
    /// A Mac with less memory is not offered the model.
    public let minimumMemoryBytes: Int64
    public let contextTokens: Int
    public let sampling: Sampling

    public static let qwen3_5_4B = LocalLanguageModel(
        id: "qwen3.5-4b",
        displayName: "Qwen3.5 4B",
        repo: "unsloth/Qwen3.5-4B-GGUF",
        revision: "e87f176479d0855a907a41277aca2f8ee7a09523",
        file: "Qwen3.5-4B-Q4_K_M.gguf",
        sizeBytes: 2_740_937_888,
        minimumMemoryBytes: 8 << 30,
        contextTokens: 8192,
        sampling: Sampling(temperature: 0.6, topP: 0.8, topK: 20, presencePenalty: 0.5)
    )

    public static let all: [LocalLanguageModel] = [qwen3_5_4B]

    public static func model(id: String) -> LocalLanguageModel? {
        all.first { $0.id == id }
    }

    public func runs(withMemory memory: UInt64) -> Bool {
        memory >= UInt64(minimumMemoryBytes)
    }

    /// The longest answer one call returns; the window may leave less.
    public var maxAnswerTokens: Int { contextTokens / 2 }

    /// The model's chat format with thinking off: Qwen3.5 answers straight after an empty think block.
    func prompt(instructions: String, history: [ChatTurn]) -> LocalPrompt {
        var parts: [LocalPrompt.Part] = [.control("<|im_start|>system\n"), .text(instructions), .control("<|im_end|>\n")]
        for turn in history {
            parts.append(.control("<|im_start|>\(turn.role == .user ? "user" : "assistant")\n"))
            parts.append(.text(turn.text))
            parts.append(.control("<|im_end|>\n"))
        }
        parts.append(.control("<|im_start|>assistant\n<think>\n\n</think>\n\n"))
        return LocalPrompt(parts: parts)
    }
}

/// A prompt as the model reads it. Its own markers stay apart from the text, so a transcript that quotes one is read as text.
public struct LocalPrompt: Sendable, Equatable, Codable {
    public enum Part: Sendable, Equatable, Codable {
        case control(String)
        case text(String)
    }

    public var parts: [Part]

    public init(parts: [Part]) {
        self.parts = parts
    }
}
