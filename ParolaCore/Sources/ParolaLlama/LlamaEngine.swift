#if os(macOS)
import Foundation
import llama
import ParolaCore

/// llama.cpp on Metal, from the pinned release framework. Only the Mac app links it.
public struct LlamaEngine: LocalModelEngine {
    public init() {}

    public func load(_ model: LocalLanguageModel, from file: URL) throws -> any LocalModelSession {
        LlamaBackend.start()
        var modelParameters = llama_model_default_params()
        modelParameters.n_gpu_layers = -1
        guard let loaded = llama_model_load_from_file(file.path, modelParameters) else {
            throw LocalModelError.loadFailed(model: model.displayName)
        }
        var contextParameters = llama_context_default_params()
        contextParameters.n_ctx = UInt32(model.contextTokens)
        contextParameters.n_batch = UInt32(LlamaSession.batchSize)
        contextParameters.n_ubatch = UInt32(LlamaSession.batchSize)
        guard let context = llama_init_from_model(loaded, contextParameters), let vocab = llama_model_get_vocab(loaded) else {
            llama_model_free(loaded)
            throw LocalModelError.loadFailed(model: model.displayName)
        }
        return LlamaSession(model: loaded, context: context, vocab: vocab)
    }
}

private enum LlamaBackend {
    private static let started: Void = {
        llama_log_set({ _, _, _ in }, nil)
        llama_backend_init()
    }()

    static func start() {
        _ = started
    }
}

final class LlamaSession: LocalModelSession {
    static let batchSize = 512

    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer

    init(model: OpaquePointer, context: OpaquePointer, vocab: OpaquePointer) {
        self.model = model
        self.context = context
        self.vocab = vocab
    }

    deinit {
        llama_free(context)
        llama_model_free(model)
    }

    func generate(
        _ prompt: LocalPrompt,
        maxTokens: Int,
        sampling: LocalLanguageModel.Sampling,
        shouldStop: () -> Bool,
        emit: (String) -> Void
    ) throws {
        let tokens = prompt.parts.flatMap { part -> [llama_token] in
            switch part {
            case .control(let text): return tokenize(text, special: true)
            case .text(let text): return tokenize(text, special: false)
            }
        }
        let window = Int(llama_n_ctx(context))
        let room = window - tokens.count
        guard room > 16 else { throw LocalModelError.promptTooLong(tokens: tokens.count, limit: window - 16) }

        llama_memory_clear(llama_get_memory(context), true)
        let sampler = makeSampler(sampling)
        defer { llama_sampler_free(sampler) }
        guard let batch = llama_batch_ext_init(context) else { throw LocalModelError.generationFailed(code: -1) }
        defer { llama_batch_ext_free(batch) }

        var position: Int32 = 0
        var start = 0
        while start < tokens.count {
            if shouldStop() { return }
            let end = min(start + Self.batchSize, tokens.count)
            try decode(tokens[start..<end], at: position, in: batch)
            position += Int32(end - start)
            start = end
        }

        var pending: [UInt8] = []
        var ended = false
        for _ in 0..<min(maxTokens, room) {
            if shouldStop() { return }
            let token = llama_sampler_sample(sampler, context, -1)
            ended = llama_vocab_is_eog(vocab, token)
            if ended { break }
            pending += piece(token)
            let complete = Self.completeUTF8Length(pending)
            if complete > 0 {
                emit(String(decoding: pending[..<complete], as: UTF8.self))
                pending.removeFirst(complete)
            }
            try decode([token][...], at: position, in: batch)
            position += 1
        }
        if !pending.isEmpty { emit(String(decoding: pending, as: UTF8.self)) }
        guard ended else { throw ReplyCutOff() }
    }

    private func decode(_ tokens: ArraySlice<llama_token>, at position: Int32, in batch: OpaquePointer) throws {
        llama_batch_ext_clear(batch)
        for (offset, token) in tokens.enumerated() {
            let index = llama_batch_ext_add_token(batch, 0, token)
            guard index >= 0 else { throw LocalModelError.generationFailed(code: index) }
            var tokenPosition = position + Int32(offset)
            _ = llama_batch_ext_set_pos(batch, index, &tokenPosition)
        }
        _ = llama_batch_ext_set_output_logits(batch, Int32(tokens.count - 1), true)
        let code = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
        guard code == 0 else { throw LocalModelError.generationFailed(code: code) }
    }

    private func makeSampler(_ sampling: LocalLanguageModel.Sampling) -> UnsafeMutablePointer<llama_sampler> {
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
        llama_sampler_chain_add(chain, llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), 256, 1.0, 0.0, sampling.presencePenalty))
        llama_sampler_chain_add(chain, llama_sampler_init_top_k(sampling.topK))
        llama_sampler_chain_add(chain, llama_sampler_init_top_p(sampling.topP, 1))
        llama_sampler_chain_add(chain, llama_sampler_init_temp(sampling.temperature))
        llama_sampler_chain_add(chain, llama_sampler_init_dist(UInt32.random(in: 0..<UInt32.max)))
        return chain
    }

    private func tokenize(_ text: String, special: Bool) -> [llama_token] {
        let utf8 = Array(text.utf8CString.dropLast())
        guard !utf8.isEmpty else { return [] }
        var tokens = [llama_token](repeating: 0, count: utf8.count + 8)
        var count = llama_tokenize(vocab, utf8, Int32(utf8.count), &tokens, Int32(tokens.count), false, special)
        if count < 0 {
            tokens = [llama_token](repeating: 0, count: Int(-count))
            count = llama_tokenize(vocab, utf8, Int32(utf8.count), &tokens, Int32(tokens.count), false, special)
        }
        return Array(tokens.prefix(Int(max(0, count))))
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        var buffer = [CChar](repeating: 0, count: 64)
        var count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        if count < 0 {
            buffer = [CChar](repeating: 0, count: Int(-count))
            count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
        }
        return buffer.prefix(Int(max(0, count))).map { UInt8(bitPattern: $0) }
    }

    /// How many leading bytes form whole characters: a token can end partway through one.
    static func completeUTF8Length(_ bytes: [UInt8]) -> Int {
        var index = bytes.count - 1
        var trailing = 0
        while index >= 0, trailing < 4 {
            let byte = bytes[index]
            if byte & 0b1100_0000 == 0b1000_0000 {
                index -= 1
                trailing += 1
                continue
            }
            let length = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
            return bytes.count - index >= length ? bytes.count : index
        }
        return bytes.count
    }
}
#endif
