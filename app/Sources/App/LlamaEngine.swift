import Foundation
import llama
import OneVoiceCore

/// Gemma 4 E2B on the phone through llama.cpp. Keeps the KV cache between turns and only
/// decodes the part of the prompt that changed, so the first word comes quickly.
final class LlamaEngine: LocalLLM {
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var vocab: OpaquePointer?
    private var sampler: UnsafeMutablePointer<llama_sampler>?
    private var cached: [llama_token] = []
    private let queue = DispatchQueue(label: "llm", qos: .userInitiated)
    private let nBatch: Int32 = 256
    private(set) var useGPU = true

    var isLoaded: Bool { ctx != nil }

    func load(path: String, gpu: Bool) throws {
        llama_backend_init()
        var mp = llama_model_default_params()
        mp.n_gpu_layers = gpu ? 99 : 0
        guard let m = llama_model_load_from_file(path, mp) else { throw NSError(domain: "llm", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not load the model at \(path)"]) }
        var cp = llama_context_default_params()
        cp.n_ctx = 4096
        cp.n_batch = UInt32(nBatch)
        cp.n_ubatch = UInt32(nBatch)
        cp.n_seq_max = 1
        cp.swa_full = true          // lets us reuse the cached prompt prefix on Gemma's sliding-window layers
        let threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        cp.n_threads = threads
        cp.n_threads_batch = threads
        guard let c = llama_init_from_model(m, cp) else { throw NSError(domain: "llm", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not create the model context"]) }
        model = m
        ctx = c
        vocab = llama_model_get_vocab(m)
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        sampler = chain
        useGPU = gpu
    }

    func complete(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do { cont.resume(returning: try self.run(prompt, maxTokens: maxTokens, onToken: onToken)) }
                catch { cont.resume(throwing: error) }
            }
        }
    }

    private func run(_ prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) throws -> String {
        guard let ctx, let vocab, let sampler else { throw NSError(domain: "llm", code: 3, userInfo: [NSLocalizedDescriptionKey: "Model not loaded"]) }
        let toks = tokenize(prompt)
        // Reuse the common prefix with what is already in the KV cache.
        var keep = 0
        while keep < min(cached.count, toks.count) - 1, cached[keep] == toks[keep] { keep += 1 }
        let mem = llama_get_memory(ctx)
        if keep == 0 || !llama_memory_seq_rm(mem, 0, Int32(keep), -1) {
            llama_memory_clear(mem, true)
            keep = 0
        }
        llama_sampler_reset(sampler)
        try decode(Array(toks[keep...]))
        cached = toks

        var out = [UInt8]()
        var pending = [UInt8]()
        var produced = 0
        while produced < maxTokens {
            var tok = llama_sampler_sample(sampler, ctx, -1)
            if llama_vocab_is_eog(vocab, tok) { break }
            let p = piece(tok)
            out += p
            pending += p
            produced += 1
            cached.append(tok)
            let text = String(decoding: out, as: UTF8.self)
            if text.contains("<turn|>") || text.contains("<|turn>") { break }
            if let s = String(bytes: pending, encoding: .utf8) { onToken?(s); pending.removeAll() }
            if llama_decode(ctx, llama_batch_get_one(&tok, 1)) != 0 { break }
        }
        var text = String(decoding: out, as: UTF8.self)
        if let r = text.range(of: "<turn|>") { text = String(text[..<r.lowerBound]) }
        return text
    }

    /// Output locked to a GBNF grammar, on a fresh context state (the secret check never shares the chat's cache).
    func complete(prompt: String, maxTokens: Int, grammar: String) async throws -> String {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                guard let ctx = self.ctx, let vocab = self.vocab else {
                    cont.resume(throwing: NSError(domain: "llm", code: 3)); return
                }
                let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
                if let g = llama_sampler_init_grammar(vocab, grammar, "root") { llama_sampler_chain_add(chain, g) }
                llama_sampler_chain_add(chain, llama_sampler_init_greedy())
                defer { llama_sampler_free(chain) }
                llama_memory_clear(llama_get_memory(ctx), true)
                self.cached = []                       // the chat prompt will be decoded again next turn
                do {
                    let toks = self.tokenize(prompt)
                    try self.decode(toks)
                    var out = [UInt8]()
                    for _ in 0..<maxTokens {
                        var tok = llama_sampler_sample(chain, ctx, -1)
                        if llama_vocab_is_eog(vocab, tok) { break }
                        out += self.piece(tok)
                        if String(decoding: out, as: UTF8.self).hasSuffix("\"}") { break }
                        if llama_decode(ctx, llama_batch_get_one(&tok, 1)) != 0 { break }
                    }
                    llama_memory_clear(llama_get_memory(ctx), true)
                    cont.resume(returning: String(decoding: out, as: UTF8.self))
                } catch { cont.resume(throwing: error) }
            }
        }
    }

    private func tokenize(_ text: String) -> [llama_token] {
        let utf8 = Array(text.utf8CString)
        let len = Int32(utf8.count - 1)
        var cap = Int(len) + 16
        var toks = [llama_token](repeating: 0, count: cap)
        var n = utf8.withUnsafeBufferPointer { llama_tokenize(vocab, $0.baseAddress, len, &toks, Int32(cap), true, true) }
        if n < 0 {
            cap = Int(-n)
            toks = [llama_token](repeating: 0, count: cap)
            n = utf8.withUnsafeBufferPointer { llama_tokenize(vocab, $0.baseAddress, len, &toks, Int32(cap), true, true) }
        }
        return Array(toks.prefix(Int(max(n, 0))))
    }

    private func decode(_ tokens: [llama_token]) throws {
        var toks = tokens
        var i = 0
        while i < toks.count {
            let n = min(Int(nBatch), toks.count - i)
            let rc = toks.withUnsafeMutableBufferPointer { llama_decode(ctx, llama_batch_get_one($0.baseAddress! + i, Int32(n))) }
            if rc != 0 { cached = []; throw NSError(domain: "llm", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: "decode failed \(rc)"]) }
            i += n
        }
    }

    private func piece(_ t: llama_token) -> [UInt8] {
        var buf = [CChar](repeating: 0, count: 64)
        var n = llama_token_to_piece(vocab, t, &buf, 64, 0, false)
        if n < 0 {
            buf = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, t, &buf, -n, 0, false)
        }
        return buf.prefix(Int(max(n, 0))).map { UInt8(bitPattern: $0) }
    }

    deinit {
        if let sampler { llama_sampler_free(sampler) }
        if let ctx { llama_free(ctx) }
        if let model { llama_model_free(model) }
    }
}
