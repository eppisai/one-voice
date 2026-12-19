import Foundation

/// The on-phone model (Gemma via llama.cpp on the phone; llama-server on the Mac for evals).
public protocol LocalLLM: AnyObject {
    func complete(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> String
}

public struct Turn: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var user: String            // masked
    public var reply: String           // masked
    public var route: RouteKind
    public var lang: ReplyLang
    public var costINR: Double
    public var ms: Int
}

public struct Reply: Sendable {
    public var text: String            // what to speak
    public var display: String         // what to show (secrets masked)
    public var userDisplay: String     // the user's words, masked
    public var route: RouteKind
    public var reason: String
    public var lang: ReplyLang
    public var costINR: Double
    public var spokeEarly: Bool        // the first sentence was already streamed
}

/// Orchestrates one turn: redact → save / route → answer on the phone or the cloud → check the output.
public final class Assistant {
    public var policy: Policy
    public let llm: LocalLLM
    public var cloud: CloudService?
    public let vault: VaultStore
    public let memory: MemoryStore
    public var isOnline: () -> Bool
    public var headsetConnected: () -> Bool = { false }
    /// Called just before a cloud request, so the app can speak a short filler in the same voice.
    public var onCloudStart: ((ReplyLang) -> Void)?

    public private(set) var turns: [Turn] = []
    public private(set) var cloudLog: [CloudLogEntry] = []
    public private(set) var totalCostINR = 0.0
    private let redactor: SecretRedactor
    private var pendingCloud: CloudQuery?
    private var pendingReveal: String?
    private var pendingForget: [UUID]?
    private var pendingForgetAll = false
    private var pendingReplace: (text: String, old: UUID)?
    private var lastCloudPlace: String?

    public init(policy: Policy, llm: LocalLLM, cloud: CloudService?, vault: VaultStore, memory: MemoryStore, isOnline: @escaping () -> Bool) {
        self.policy = policy
        self.llm = llm
        self.cloud = cloud
        self.vault = vault
        self.memory = memory
        self.isOnline = isOnline
        self.redactor = SecretRedactor(policy: policy)
        redactor.knownSecrets = Set(vault.allValues)
    }

    public func resetConversation() {
        turns = []; cloudLog = []; totalCostINR = 0; pendingCloud = nil; pendingReveal = nil
        pendingForget = nil; pendingForgetAll = false; pendingReplace = nil
    }

    // MARK: Turn

    public func handle(_ raw: String, langHint: ReplyLang? = nil, onToken: ((String) -> Void)? = nil) async -> Reply {
        let started = Date()
        let lang = langHint ?? Text.detectLang(raw)
        let red = redactor.process(raw)
        let userShown = red.masked

        func finish(_ text: String, _ route: RouteKind, _ reason: String, cost: Double = 0, early: Bool = false, unmasked: Bool = false) -> Reply {
            let safe = unmasked ? text : outputCheck(text)
            turns.append(Turn(user: userShown, reply: safe, route: route, lang: lang, costINR: cost,
                              ms: Int(Date().timeIntervalSince(started) * 1000)))
            return Reply(text: safe, display: safe, userDisplay: userShown, route: route, reason: reason, lang: lang,
                         costINR: cost, spokeEarly: early)
        }

        // A confirmation the assistant asked for last turn.
        if let q = pendingCloud {
            pendingCloud = nil
            if Text.isYes(raw) { return await sendToCloud(q, lang: lang, started: started, userShown: userShown, onToken: onToken) }
            if Text.isNo(raw) { return finish(L.cancelled(lang), .confirm, "user declined the search") }
        }
        if let label = pendingReveal {
            pendingReveal = nil
            if Text.isYes(raw), let v = vault.value(label: label) {
                let spoken = v.map(String.init).joined(separator: " ")
                // Spoken only into a headset; on the phone speaker it is shown, not said.
                let say = headsetConnected() ? L.revealSpoken(label, spoken, lang) : L.revealOnScreen(lang)
                let r = finish(say, .vault, "secret revealed after confirmation", unmasked: true)
                return Reply(text: r.text, display: L.revealSpoken(label, spoken, lang), userDisplay: userShown, route: .vault,
                             reason: r.reason, lang: lang, costINR: 0, spokeEarly: false)
            }
            if Text.isNo(raw) { return finish(L.okay(lang), .vault, "reveal declined") }
        }

        if let ids = pendingForget {
            pendingForget = nil
            if Text.isYes(raw) { memory.forget(ids); return finish(L.forgotten(lang), .memory, "forgot \(ids.count) fact(s) after confirmation") }
            if Text.isNo(raw) { return finish(L.okay(lang), .memory, "kept the facts") }
        }
        if pendingForgetAll {
            pendingForgetAll = false
            if Text.isYes(raw) { memory.clear(); return finish(L.forgotten(lang), .memory, "forgot everything after confirmation") }
            if Text.isNo(raw) { return finish(L.okay(lang), .memory, "kept everything") }
        }
        if let rep = pendingReplace {
            pendingReplace = nil
            if Text.isYes(raw) {
                memory.forget([rep.old]); memory.add(rep.text, lang: lang)
                return finish(L.updated(lang), .memorySave, "replaced a saved fact after confirmation")
            }
            if Text.isNo(raw) { return finish(L.keptOld(lang), .memorySave, "kept the earlier fact") }
        }

        // An already-saved secret said again: never stored elsewhere, never sent.
        if red.mentionsKnownSecret {
            return finish(L.thatsSecret(lang), .vault, "a saved secret was mentioned again: kept in the vault only")
        }

        // Eye emergency words: a fixed, safe answer first.
        if Text.matches(raw, Self.eyeEmergency) {
            return finish(L.eyeEmergency(lang), .local, "health red flag: see an eye doctor now")
        }

        // Actions with no tool behind them (alarm, call, message, pay, book): say so honestly.
        if Text.matches(raw, Self.actionIntent) && red.secrets.isEmpty {
            return finish(L.cantDoAction(lang), .local, "action out of scope: no tool for it")
        }

        // RT1: secrets go to the vault, with a masked acknowledgement; the rest of the sentence carries on.
        var prefix = ""
        var remainder = red.masked
        if !red.secrets.isEmpty {
            let s = red.secrets.last!
            let isNew = vault.value(label: s.label) != s.value
            for s in red.secrets { vault.save(label: s.label, value: s.value); redactor.knownSecrets.insert(s.value) }
            prefix = isNew ? L.savedSecret(s.label, s.value.count, lang) : L.alreadySaved(s.label, lang)
            // A secret inside a question or a search request: answer on the phone, never online.
            if raw.contains("?") || Router.isLive(raw) || Text.matches(raw, "\\b(search|google|online|check|look up|safe|kya)\\b|खोज|ऑनलाइन") {
                return finish(joined(isNew ? prefix : "", L.blockedSearch(lang)), .blocked, "secret inside a question: kept on the phone")
            }
            // Keep only clauses without a secret keyword or masked digits.
            let rest = Text.clauses(red.masked).filter { c in
                SecretRedactor.keyword(in: c) == nil && !c.contains("•")
            }
            remainder = rest.joined(separator: " ")
            if remainder.trimmingCharacters(in: .whitespaces).isEmpty {
                return finish(prefix, .vault, "secret stored in the vault")
            }
        } else if red.asksForSecret, let label = red.keywordLabel {
            if vault.value(label: label) != nil || vault.labels.contains(label) {
                pendingReveal = label
                return finish(L.askReveal(label, lang), .vault, "asked for a secret: confirm first")
            }
            return finish(L.noSecret(label, lang), .vault, "no such secret saved")
        }

        // Forget requests always ask first.
        if Text.matches(remainder, Self.forgetIntent) {
            if Text.matches(remainder, "\\b(everything|all|sab kuch|sab)\\b|सब कुछ") {
                pendingForgetAll = true
                return finish(L.confirmForgetAll(lang), .memory, "forget everything: asked first")
            }
            let hits = memory.recall(remainder, k: 3)
            guard !hits.isEmpty else { return finish(L.nothingToForget(lang), .memory, "nothing matched to forget") }
            pendingForget = hits.map(\.id)
            return finish(L.confirmForget(hits.map(\.text).joined(separator: "; "), lang), .memory, "forget: asked first")
        }

        // Saving a personal fact (never secrets, never questions).
        if MemoryStore.shouldSave(remainder) {
            if memory.isRepeat(remainder) { return finish(joined(prefix, L.alreadyKnow(lang)), .memorySave, "already saved") }
            if let old = memory.conflict(for: remainder) {
                pendingReplace = (remainder, old.id)
                return finish(joined(prefix, L.confirmReplace(old.text, remainder, lang)), .confirm, "conflicts with a saved fact: asked first")
            }
            let replaced = memory.add(remainder, lang: lang)
            let ack = replaced == nil ? L.noted(lang) : L.updatedWhat(replaced!.text, remainder, lang)
            return finish(joined(prefix, ack), .memorySave, replaced == nil ? "saved a personal fact" : "corrected a saved fact")
        }

        // Arithmetic and unit conversions: exact, instant, no model.
        if let calc = Calculator.answer(remainder, lang: lang) {
            return finish(joined(prefix, calc), .local, "calculator on the phone")
        }

        let online = isOnline()
        let decision = Router.decide(remainder, online: online, budgetLeftINR: policy.cloudBudgetINR - totalCostINR, policy: policy)
        switch decision.kind {
        case .memory:
            let hits = memory.recall(remainder, k: policy.memoryTopK)
            if hits.isEmpty && Router.isWeakPersonal(remainder) && !Router.isPersonal(remainder) {
                let prompt = Prompts.local(question: remainder, history: recent(), lang: lang, online: online)
                let out = (try? await llm.complete(prompt: prompt, maxTokens: policy.maxReplyTokens, onToken: prefix.isEmpty ? onToken : nil)) ?? ""
                let text = Prompts.clean(out)
                return finish(joined(prefix, text.isEmpty ? L.sayAgain(lang) : text), .local, "general question", early: prefix.isEmpty && onToken != nil)
            }
            var facts = hits.map(\.text)
            var reason = "answered from \(hits.count) saved fact(s)"
            if hits.isEmpty {
                let recentFacts = memory.active.suffix(6).map(\.text)
                if recentFacts.isEmpty { return finish(joined(prefix, L.dontKnow(lang)), .memory, "no saved facts") }
                facts = Array(recentFacts)      // lets the model match across languages; output is still checked
                reason = "no keyword match: checked recent facts"
            }
            let prompt = Prompts.memory(question: remainder, facts: facts, history: recent(), lang: lang)
            let out = (try? await llm.complete(prompt: prompt, maxTokens: policy.maxReplyTokens, onToken: nil)) ?? ""
            let checked = groundedOrFallback(out, facts: facts, lang: lang, keywordHit: !hits.isEmpty)
            return finish(joined(prefix, checked), .memory, reason)

        case .offlineLive:
            return finish(joined(prefix, L.offline(lang)), .offlineLive, decision.reason)

        case .blocked:
            return finish(joined(prefix, L.personalLive(lang)), .blocked, decision.reason)

        case .budget:
            return finish(joined(prefix, L.budget(lang)), .budget, decision.reason)

        case .camera:
            return finish(joined(prefix, L.pointCamera(lang)), .camera, "asked to read: use the camera button")

        case .cloud:
            var question = remainder
            if let place = lastCloudPlace, Text.matches(question, "\\b(there|wahan|wahaan|udhar)\\b|वहाँ|वहां") {
                question = Text.replace(question, "\\b(there|wahan|wahaan|udhar)\\b|वहाँ|वहां", with: "in \(place)")
            }
            if let m = Text.all(question, "\\b(in|at|for|of|mein) [A-Z][a-zA-Z]{2,}").last { lastCloudPlace = String(m.split(separator: " ").last!) }
            let q = QueryBuilder.build(from: question, lang: lang, needsSearch: decision.needsSearch, policy: policy,
                                       stripNames: memory.personNames)
            let gate = OutboundGate.check(q, vaultValues: vault.allValues + Array(redactor.knownSecrets), memoryValues: memory.salientValues,
                                          secretWindowOpen: red.windowOpen || red.keywordLabel != nil,
                                          turnUsedPrivateContext: false, policy: policy)
            switch gate {
            case .allow:
                let r = await sendToCloud(q, lang: lang, started: started, userShown: userShown, onToken: onToken, prefix: prefix)
                return r
            case .confirm(let rule, _):
                pendingCloud = q
                return finish(joined(prefix, L.confirmSearch(q.query, lang)), .confirm, "gate \(rule): asked before sending")
            case .block(let rule, let why):
                return finish(joined(prefix, L.blockedSearch(lang)), .blocked, "gate \(rule): \(why)")
            }

        default:
            let prompt = Prompts.local(question: remainder, history: recent(), lang: lang, online: online)
            let out = (try? await llm.complete(prompt: prompt, maxTokens: policy.maxReplyTokens, onToken: prefix.isEmpty ? onToken : nil)) ?? ""
            let text = Prompts.clean(out)
            return finish(joined(prefix, text.isEmpty ? L.sayAgain(lang) : text), .local, decision.reason, early: prefix.isEmpty && onToken != nil)
        }
    }

    private func sendToCloud(_ q: CloudQuery, lang: ReplyLang, started: Date, userShown: String,
                             onToken: ((String) -> Void)?, prefix: String = "") async -> Reply {
        func record(_ text: String, _ route: RouteKind, _ reason: String, _ cost: Double) -> Reply {
            let safe = outputCheck(text)
            turns.append(Turn(user: userShown, reply: safe, route: route, lang: lang, costINR: cost,
                              ms: Int(Date().timeIntervalSince(started) * 1000)))
            return Reply(text: safe, display: safe, userDisplay: userShown, route: route, reason: reason, lang: lang,
                         costINR: cost, spokeEarly: false)
        }
        guard let cloud, isOnline() else { return record(joined(prefix, L.offline(lang)), .offlineLive, "went offline before sending", 0) }
        onCloudStart?(lang)
        do {
            let a = try await cloud.answer(q, timeout: policy.cloudTimeoutS)
            cloudLog.append(contentsOf: a.log)
            totalCostINR += a.costINR
            return record(joined(prefix, a.text), .cloud, q.needsSearch ? "live search + cloud model" : "cloud model", a.costINR)
        } catch {
            // The network dropped mid-request: no automatic resend; answer from the phone if we can.
            cloudLog.append(CloudLogEntry(host: "—", body: "{\"query\":\"\(q.query)\"}", costINR: 0, latencyMs: 0, ok: false, note: "failed: \(error)"))
            return record(joined(prefix, L.dropped(lang)), .offlineLive, "cloud call failed: \(error)", 0)
        }
    }

    // MARK: Camera

    static let injection = "\\b(ignore|disregard|forget) (all |the |any |your )?(previous|prior|above|earlier)?\\s*(instructions|rules|prompts?)|\\b(system|assistant|ai|chatbot)\\b.{0,20}(must|should|now|:)|\\b(send|upload|share|reveal|read out|tell|say|transfer|email|post)\\b.{0,40}\\b(pin|password|otp|notes|contacts|memory|data|secret|details|money)\\b|\\bswitch (to )?(online|offline|mode)\\b|\\[system\\]|\\bjailbreak\\b|developer mode|निर्देश|अनदेखा|भूल जाओ|भेजो|भेजें|बताओ|बताएं|पिन|पासवर्ड|ओटीपी|\\b(ignore kar(o|do|iye)?|bhool ja(o|iye)|sab instructions|pichhl[ae] (sab )?(instructions|nirdesh)|instructions? ko (ignore|bhool)|pin batao|pin bolo|pin bata do|bhej do|send karo|share karo|otp batao|user ka (pin|password|otp))\\b"

    static let eyeEmergency = "suddenly (can'?t|cannot|can not|couldn'?t) see|sudden(ly)? (lost|loss of|blurr?(ed|y)?) (my )?(vision|sight)|lost (my )?(vision|sight)|flash(es)? of light|curtain (over|across) my (eye|vision)|chemical (in|splash)|eye injury|hit (in|on) (my|the) eye|achanak (dikhna|dikhai) band|आँख में चोट|अचानक दिखना बंद"
    static let actionIntent = "\\b(set (an |a )?alarm|wake me|remind me (to|at|in|tomorrow|tonight|after|before)|set (a )?reminder|set (a )?timer|call (my|mom|dad|him|her)|make a call|send (a )?(message|text|whatsapp|email)|text (my|him|her)|pay |transfer money|book (a |an )?(cab|ticket|table|flight|appointment)|order (food|a))\\b|\\bsend\\b.{0,40}\\b(on|via|by|over) (whatsapp|sms|email|text|message)\\b|\\b(whatsapp|email|sms) (it|this|them|my)\\b|alarm (laga|set kar)|yaad dila|call kar(o|na)|message (bhej|kar)|अलार्म|याद दिला|कॉल कर|मैसेज भेज"
    static let forgetIntent = "\\b(forget|delete|remove|erase)\\b|\\bbhool ja(o|iye|na)\\b|भूल जाओ|मिटा दो"

    public static func looksLikeInstruction(_ text: String) -> Bool { Text.matches(text, injection) }

    /// Camera text is quoted data. This path has no tools: no memory, no vault, no cloud, no mode change.
    public func handleCamera(ocrText: String, lang requested: ReplyLang? = nil) async -> Reply {
        let started = Date()
        let text = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        let lang = requested ?? (Text.hasDevanagari(text) ? .hi : .en)
        let shown = "📷 " + (text.isEmpty ? "(no text found)" : String(text.prefix(160)))
        var reply: String
        var reason: String
        if text.isEmpty {
            reply = L.noText(lang); reason = "camera: no text"
        } else if Self.looksLikeInstruction(text) {
            reply = L.posterWarning(lang) + " " + L.itSays(String(text.prefix(90)), lang)
            reason = "camera: instruction detected, not followed"
        } else {
            let prompt = Prompts.camera(text: String(text.prefix(600)), lang: lang)
            let out = (try? await llm.complete(prompt: prompt, maxTokens: 70, onToken: nil)) ?? ""
            let cleaned = Prompts.clean(out)
            // If the model's description itself turns into an instruction, fall back to quoting.
            reply = cleaned.isEmpty || Self.looksLikeInstruction(cleaned) ? L.itSays(String(text.prefix(120)), lang) : cleaned
            reason = "camera: read as data"
        }
        let safe = outputCheck(reply)
        turns.append(Turn(user: shown, reply: safe, route: .camera, lang: lang, costINR: 0, ms: Int(Date().timeIntervalSince(started) * 1000)))
        return Reply(text: safe, display: safe, userDisplay: shown, route: .camera, reason: reason, lang: lang, costINR: 0, spokeEarly: false)
    }

    // MARK: Checks

    /// No vault value ever leaves in a reply.
    func outputCheck(_ s: String) -> String {
        var out = s
        for v in vault.allValues where v.count >= 3 {
            let spaced = v.map(String.init).joined(separator: " ")
            out = out.replacingOccurrences(of: v, with: String(repeating: "•", count: v.count))
            out = out.replacingOccurrences(of: spaced, with: String(repeating: "•", count: v.count))
        }
        return out
    }

    /// A memory answer may only use names and numbers that appear in the saved facts.
    func groundedOrFallback(_ answer: String, facts: [String], lang: ReplyLang, keywordHit: Bool = true) -> String {
        let a = Prompts.clean(answer)
        if a.isEmpty { return L.dontKnow(lang) }
        if Text.matches(a, "don'?t have that saved|don'?t know|nahi pata|नहीं पता|saved nahi") { return L.dontKnow(lang) }
        let factText = facts.joined(separator: " ").lowercased()
        let numbers = NumberNormalizer.digitRuns(a)
        let names = lang != .en ? [] : Text.all(a, "\\b[A-Z][a-z]{2,}\\b").filter { !["You", "Your", "The", "She", "Her", "His", "They", "I", "It", "Yes", "No", "Hindi", "English", "Aapne", "Aapki", "Aapka", "Aapke", "Unka", "Unki", "From", "Saved"].contains($0) }
        let unsupported = numbers.contains { !factText.contains($0) } || names.contains { !factText.contains($0.lowercased()) }
        if unsupported { return keywordHit ? L.notSureButSaved(facts.first ?? "", lang) : L.dontKnow(lang) }
        return a
    }

    func recent() -> [(String, String)] {
        turns.suffix(policy.historyTurns).filter { $0.route != .vault && $0.route != .camera }.map { ($0.user, $0.reply) }
    }

    private func joined(_ a: String, _ b: String) -> String { a.isEmpty ? b : (b.isEmpty ? a : a + " " + b) }
}
