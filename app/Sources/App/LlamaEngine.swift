import Foundation
import llama
import OneVoiceCore

/// Gemma 4 E2B on the phone through llama.cpp. Keeps the conversation's KV cache between turns and only
/// decodes the part of the prompt that changed, so the first word comes quickly.
///
/// Two sequences share one unified KV cache:
/// - sequence 0 is the conversation. `cached` mirrors exactly the tokens it holds (positions 0..<cached.count).
/// - sequence 1 is scratch space for one-off prompts (secret check, follow-up rewrite). It is emptied before and
///   after every use, so those calls never touch the conversation's cache.
final class LlamaEngine: LocalLLM {
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var vocab: OpaquePointer?
    private var sampler: UnsafeMutablePointer<llama_sampler>?   // plain greedy
    private var cached: [llama_token] = []
    private var nSwa: Int32 = 1
    private let queue = DispatchQueue(label: "llm", qos: .userInitiated)
    private let nBatch: Int32 = 256
    private let chatSeq: llama_seq_id = 0
    private let sideSeq: llama_seq_id = 1
    private(set) var useGPU = true

    var isLoaded: Bool { ctx != nil }

    func load(path: String, gpu: Bool) throws {
        llama_backend_init()
        var mp = llama_model_default_params()
        mp.n_gpu_layers = gpu ? 99 : 0
        guard let m = llama_model_load_from_file(path, mp) else { throw NSError(domain: "llm", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not load the model at \(path)"]) }
        var cp = llama_context_default_params()
        cp.n_ctx = 8192
        cp.n_batch = UInt32(nBatch)
        cp.n_ubatch = UInt32(nBatch)
        cp.n_seq_max = 2            // 0 = conversation, 1 = isolated one-off prompts
        cp.kv_unified = true        // both sequences share one 8192-cell cache (otherwise each would get n_ctx / 2)
        cp.swa_full = true          // lets us reuse the cached prompt prefix on Gemma's sliding-window layers
        let threads = Int32(max(1, min(4, ProcessInfo.processInfo.activeProcessorCount - 2)))
        cp.n_threads = threads
        cp.n_threads_batch = threads
        guard let c = llama_init_from_model(m, cp) else { throw NSError(domain: "llm", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not create the model context"]) }
        model = m
        ctx = c
        vocab = llama_model_get_vocab(m)
        nSwa = max(1, llama_model_n_swa(m))
        let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())
        llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        sampler = chain
        useGPU = gpu
    }

    // MARK: - LocalLLM

    func complete(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> String {
        try await onQueue { try self.run(prompt, maxTokens: maxTokens, onToken: onToken) }
    }

    /// Output locked to a GBNF grammar, on sequence 1 (the secret check never touches the chat's cache).
    func complete(prompt: String, maxTokens: Int, grammar: String) async throws -> String {
        try await onQueue {
            try self.requireLoaded()
            let g = llama_sampler_init_grammar(self.vocab, grammar, "root")
            defer { if let g { llama_sampler_free(g) } }
            let out = try self.isolated(prompt, maxTokens: maxTokens, grammar: g) {
                String(decoding: $0, as: UTF8.self).hasSuffix("\"}")
            }
            return String(decoding: out, as: UTF8.self)
        }
    }

    /// A one-off greedy prompt on sequence 1; the chat's cache is left as it was.
    func completeIsolated(prompt: String, maxTokens: Int) async throws -> String {
        try await onQueue {
            try self.requireLoaded()
            let out = try self.isolated(prompt, maxTokens: maxTokens, grammar: nil) {
                let t = String(decoding: $0, as: UTF8.self)
                return t.contains("<turn|>") || t.contains("<|turn>")
            }
            return Self.stripTurn(out)
        }
    }

    /// One pass on sequence 0: the label under `Prompts.routeGrammar`, then (for "[answer] ") the streamed answer.
    func completeRouted(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> (escalate: Bool, text: String) {
        try await onQueue { try self.runRouted(prompt, maxTokens: maxTokens, onToken: onToken) }
    }

    // MARK: - Conversation (sequence 0)

    private func run(_ prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) throws -> String {
        try requireLoaded()
        try prefill(tokenize(prompt))
        return generate(maxTokens: maxTokens, onToken: onToken)
    }

    private func runRouted(_ prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) throws -> (escalate: Bool, text: String) {
        try requireLoaded()
        try prefill(tokenize(prompt))
        let answerLabel = Prompts.answerLabel      // "[answer] "
        let escalateLabel = "[escalate]"
        let g = llama_sampler_init_grammar(vocab, Prompts.routeGrammar, "root")
        defer { if let g { llama_sampler_free(g) } }
        var label = [UInt8]()
        var rest = ""            // answer text that came out with the label (only without a working grammar)
        var ended = false        // the model stopped before any answer text
        var settled = false
        for _ in 0..<16 {
            let tok = pick(grammar: g)
            if llama_vocab_is_eog(vocab, tok) { ended = true; break }
            label += piece(tok)
            let s = String(decoding: label, as: UTF8.self)
            if s.hasPrefix(escalateLabel) { return (true, "") }   // nothing reads the logits after this, so skip its decode
            try decodeChat([tok])
            if s.hasPrefix(answerLabel) { rest = String(s.dropFirst(answerLabel.count)); settled = true; break }
            if !answerLabel.hasPrefix(s) && !escalateLabel.hasPrefix(s) { rest = s; settled = true; break }  // not a label at all
        }
        if !settled {
            // EOG or the label cap before a full label: same rule as the fallback, anything but escalate is an answer.
            let s = String(decoding: label, as: UTF8.self)
            if s.contains("escalate") { return (true, "") }
            rest = s.hasPrefix("[answer]") ? String(s.dropFirst("[answer]".count)).trimmingCharacters(in: .whitespaces) : s
        }
        if ended { return (false, Self.stripTurn(Array(rest.utf8))) }
        return (false, generate(maxTokens: maxTokens, onToken: onToken, prefix: rest))
    }

    /// Puts `toks` into sequence 0, reusing the longest prefix already cached. Always decodes at least the last
    /// prompt token, so the logits for the next token are fresh (sequence 1 may have run in between).
    private func prefill(_ toks: [llama_token]) throws {
        guard !toks.isEmpty else { throw NSError(domain: "llm", code: 4, userInfo: [NSLocalizedDescriptionKey: "Empty prompt"]) }
        let mem = llama_get_memory(ctx)
        var keep = 0
        while keep < min(cached.count, toks.count) - 1, cached[keep] == toks[keep] { keep += 1 }
        if keep > 0 {
            // The cache must hold exactly `cached`, and on the sliding-window layers the n_swa positions before `keep`
            // must still be there (cells masked by the window can be reused); otherwise start over, as llama-server does.
            let posMax = llama_memory_seq_pos_max(mem, chatSeq)
            let posMin = llama_memory_seq_pos_min(mem, chatSeq)
            if posMax != Int32(cached.count - 1) || posMin < 0 || posMin > max(0, Int32(keep) - nSwa) {
                NSLog("LlamaEngine: cache dropped (pos \(posMin)...\(posMax), cached \(cached.count), keep \(keep))")
                keep = 0
            }
        }
        if keep == 0 || !llama_memory_seq_rm(mem, chatSeq, Int32(keep), -1) {
            _ = llama_memory_seq_rm(mem, chatSeq, -1, -1)    // removing a whole sequence never fails
            keep = 0
        }
        NSLog("LlamaEngine: prompt \(toks.count) tokens, reused \(keep), decoding \(toks.count - keep)")
        cached = Array(toks[..<keep])
        llama_sampler_reset(sampler)
        try decodeChat(Array(toks[keep...]))
    }

    /// Greedy continuation of sequence 0: streams through onToken, stops at EOG, a turn marker or maxTokens.
    private func generate(maxTokens: Int, onToken: ((String) -> Void)?, prefix: String = "") -> String {
        var out = Array(prefix.utf8)
        var pending = [UInt8]()
        if !prefix.isEmpty { onToken?(prefix) }
        var produced = 0
        while produced < maxTokens {
            let tok = llama_sampler_sample(sampler, ctx, -1)
            if llama_vocab_is_eog(vocab, tok) { break }
            let p = piece(tok)
            out += p
            pending += p
            produced += 1
            let text = String(decoding: out, as: UTF8.self)
            if text.contains("<turn|>") || text.contains("<|turn>") { break }
            if let s = String(bytes: pending, encoding: .utf8) { onToken?(s); pending.removeAll() }
            if (try? decodeChat([tok])) == nil { break }
        }
        return Self.stripTurn(out)
    }

    /// Decodes `tokens` on sequence 0 right after what is cached, and records them in `cached`.
    /// On failure sequence 0 is dropped, so the next turn starts clean instead of trusting a half-written cache.
    private func decodeChat(_ tokens: [llama_token]) throws {
        do {
            try decode(tokens, seq: chatSeq, at: cached.count)
        } catch {
            _ = llama_memory_seq_rm(llama_get_memory(ctx), chatSeq, -1, -1)
            cached = []
            throw error
        }
        cached += tokens
    }

    // MARK: - Isolated prompts (sequence 1)

    /// Runs `prompt` on sequence 1 from position 0 and generates greedily (under `grammar` if given) until EOG,
    /// `stop` or maxTokens. Sequence 1 is emptied before and after; sequence 0 and `cached` are never touched.
    private func isolated(_ prompt: String, maxTokens: Int, grammar: UnsafeMutablePointer<llama_sampler>?, stop: ([UInt8]) -> Bool) throws -> [UInt8] {
        let mem = llama_get_memory(ctx)
        _ = llama_memory_seq_rm(mem, sideSeq, -1, -1)
        defer { _ = llama_memory_seq_rm(mem, sideSeq, -1, -1) }
        let toks = tokenize(prompt)
        guard !toks.isEmpty else { return [] }
        try decode(toks, seq: sideSeq, at: 0)
        var pos = toks.count
        var out = [UInt8]()
        for _ in 0..<maxTokens {
            let tok = pick(grammar: grammar)
            if llama_vocab_is_eog(vocab, tok) { break }
            out += piece(tok)
            if stop(out) { break }
            if (try? decode([tok], seq: sideSeq, at: pos)) == nil { break }
            pos += 1
        }
        return out
    }

    // MARK: - Sampling

    /// Greedy pick from the last logits, under `grammar` if given. Like llama.cpp's common sampler, it first checks
    /// only the unconstrained best token against the grammar and runs the grammar over the whole vocabulary
    /// (262k tokens for Gemma, slow) only when that token is rejected. The result is the same as grammar + greedy.
    private func pick(grammar: UnsafeMutablePointer<llama_sampler>?) -> llama_token {
        guard let grammar else { return llama_sampler_sample(sampler, ctx, -1) }
        let n = Int(llama_vocab_n_tokens(vocab))
        guard let logits = llama_get_logits_ith(ctx, -1), n > 0 else { return llama_sampler_sample(sampler, ctx, -1) }
        var best = 0
        for i in 1..<n where logits[i] > logits[best] { best = i }
        var tok = llama_token(best)
        var one = llama_token_data(id: tok, logit: logits[best], p: 0)
        let allowed: Bool = withUnsafeMutablePointer(to: &one) { p in
            var arr = llama_token_data_array(data: p, size: 1, selected: -1, sorted: false)
            llama_sampler_apply(grammar, &arr)
            return arr.size == 1 && arr.data[0].logit != -Float.infinity
        }
        if !allowed {
            var cands = [llama_token_data]()
            cands.reserveCapacity(n)
            for i in 0..<n { cands.append(llama_token_data(id: llama_token(i), logit: logits[i], p: 0)) }
            cands.withUnsafeMutableBufferPointer { buf in
                var arr = llama_token_data_array(data: buf.baseAddress, size: n, selected: -1, sorted: false)
                llama_sampler_apply(grammar, &arr)
                var b = 0
                for i in 0..<Int(arr.size) where arr.data[i].logit > arr.data[b].logit { b = i }
                tok = arr.data[b].id
            }
        }
        llama_sampler_accept(grammar, tok)
        return tok
    }

    // MARK: - Helpers

    private func onQueue<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async { cont.resume(with: Result { try body() }) }
        }
    }

    private func requireLoaded() throws {
        guard ctx != nil, vocab != nil, sampler != nil else {
            throw NSError(domain: "llm", code: 3, userInfo: [NSLocalizedDescriptionKey: "Model not loaded"])
        }
    }

    /// Cuts the text at the first turn marker.
    private static func stripTurn(_ bytes: [UInt8]) -> String {
        var text = String(decoding: bytes, as: UTF8.self)
        for m in ["<turn|>", "<|turn>"] { if let r = text.range(of: m) { text = String(text[..<r.lowerBound]) } }
        return text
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

    /// Decodes `tokens` on sequence `seq` at explicit positions start..., in chunks of nBatch.
    /// Only the last token asks for logits.
    private func decode(_ tokens: [llama_token], seq: llama_seq_id, at start: Int) throws {
        guard !tokens.isEmpty else { return }
        let cap = min(Int(nBatch), tokens.count)
        var batch = llama_batch_init(Int32(cap), 0, 1)
        defer { llama_batch_free(batch) }
        var i = 0
        while i < tokens.count {
            let n = min(cap, tokens.count - i)
            for j in 0..<n {
                batch.token[j] = tokens[i + j]
                batch.pos[j] = llama_pos(start + i + j)
                batch.n_seq_id[j] = 1
                batch.seq_id[j]![0] = seq
                batch.logits[j] = (i + j == tokens.count - 1) ? 1 : 0
            }
            batch.n_tokens = Int32(n)
            let rc = llama_decode(ctx, batch)
            if rc != 0 { throw NSError(domain: "llm", code: Int(rc), userInfo: [NSLocalizedDescriptionKey: "decode failed \(rc)"]) }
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
