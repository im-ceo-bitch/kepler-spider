import Foundation
import llama

/// Optional CPU-only runtime for the pinned b5046 ABI. Fresh context per request,
/// no transcript logging, no network, no model-generated tool calls.
public actor PassLocalModel {
    public static let shared = PassLocalModel()
    public enum Failure: Error { case model, context, tokens, decode, output }
    public func generate(prompt: String, modelURL: URL) throws -> String {
        try Task.checkCancellation()
        llama_backend_init()
        llama_log_set({ _, _, _ in }, nil)
        defer { llama_backend_free() }
        var parameters = llama_model_default_params()
        parameters.n_gpu_layers = 0
        guard let model = modelURL.path.withCString({ llama_model_load_from_file($0, parameters) }) else { throw Failure.model }
        defer { llama_model_free(model) }
        guard let vocab = llama_model_get_vocab(model), llama_model_n_params(model) <= 700_000_000 else { throw Failure.model }
        var contextParams = llama_context_default_params()
        contextParams.n_ctx = 1024; contextParams.n_batch = 512; contextParams.n_threads = 2; contextParams.n_threads_batch = 2
        guard let context = llama_init_from_model(model, contextParams) else { throw Failure.context }
        defer { llama_free(context) }
        guard let sampler = llama_sampler_init_greedy() else { throw Failure.context }
        defer { llama_sampler_free(sampler) }
        let promptBytes = prompt.utf8.count
        guard promptBytes > 0, promptBytes <= 12000 else { throw Failure.tokens }
        var tokens = [llama_token](repeating: 0, count: promptBytes + 16)
        let count = prompt.withCString { ptr in tokens.withUnsafeMutableBufferPointer { buffer in
            llama_tokenize(vocab, ptr, Int32(promptBytes), buffer.baseAddress, Int32(buffer.count), true, true)
        } }
        guard count > 0, count <= 768 else { throw Failure.tokens }
        var offset = 0
        while offset < Int(count) {
            try Task.checkCancellation()
            let end = min(offset + 512, Int(count))
            var chunk = Array(tokens[offset..<end])
            let status = chunk.withUnsafeMutableBufferPointer { buffer in llama_decode(context, llama_batch_get_one(buffer.baseAddress, Int32(buffer.count))) }
            guard status == 0 else { throw Failure.decode }; offset = end
        }
        var bytes: [UInt8] = []
        for _ in 0..<160 {
            try Task.checkCancellation()
            var token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }
            var piece = [CChar](repeating: 0, count: 4096)
            let size = piece.withUnsafeMutableBufferPointer { llama_token_to_piece(vocab, token, $0.baseAddress, Int32($0.count), 0, false) }
            guard size >= 0, Int(size) <= piece.count else { throw Failure.output }
            bytes.append(contentsOf: piece.prefix(Int(size)).map { UInt8(bitPattern: $0) })
            guard bytes.count <= 4096 else { throw Failure.output }
            if bytes.last == 125, let text = String(bytes: bytes, encoding: .utf8), text.contains("{") { return text }
            guard withUnsafeMutablePointer(to: &token, { llama_decode(context, llama_batch_get_one($0, 1)) }) == 0 else { throw Failure.decode }
        }
        guard let text = String(bytes: bytes, encoding: .utf8), !text.isEmpty else { throw Failure.output }
        return text
    }
}
