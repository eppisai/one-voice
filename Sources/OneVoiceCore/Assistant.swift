import Foundation

/// The on-phone model (Gemma via llama.cpp on the phone; llama-server on the Mac for evals).
public protocol LocalLLM: AnyObject {
    func complete(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> String
    /// Output locked to a GBNF grammar (used by the isolated secret check).
    func complete(prompt: String, maxTokens: Int, grammar: String) async throws -> String
}

public extension LocalLLM {
    func complete(prompt: String, maxTokens: Int, grammar: String) async throws -> String {
        try await complete(prompt: prompt, maxTokens: maxTokens, onToken: nil)
    }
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
    /// Diagnostics for the app log (for example the secret check's latency).
    public var onEvent: (([String: Any]) -> Void)?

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
    static let knownPlaces = ["Bengaluru","Bangalore","Mumbai","Delhi","New Delhi","Chennai","Hyderabad","Pune","Kolkata","Ahmedabad","Jaipur","Lucknow","Kochi","Goa","Noida","Gurgaon","Gurugram","Chandigarh","Indore","Bhopal","Agra","Patna","Surat","Nagpur","Mysuru","Mysore","Coimbatore","Visakhapatnam","Indiranagar","Koramangala","Whitefield","Andheri","Bandra","Dubai","London","Singapore","New York","India","Karnataka","Maharashtra","Kerala","Tamil Nadu"]
    static let notPlaces: Set<String> = ["Bitcoin","Ethereum","Sensex","Nifty","Gold","Silver","India's","Google","Apple","Netflix","Paytm","PhonePe","HDFC","ICICI","SBI","Amazon","Flipkart","January","February","March","April","May","June","July","August","September","October","November","December","Monday","Tuesday","Wednesday","Thursday","Friday","Saturday","Sunday","Hindi","English","Hinglish"]
    /// The last place the user mentioned in any turn (except vault and camera turns), so "there" can be resolved on the phone.
    static func place(in text: String) -> String? {
        for p in knownPlaces where Text.has(" " + text + " ", " " + p.lowercased()) { return p }
        if let re = try? NSRegularExpression(pattern: "\\b(?:in|at|for|from|to|of|mein|se)\\s+([A-Z][a-zA-Z]{2,})"),
           let m = re.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length)).last {
            let w = (text as NSString).substring(with: m.range(at: 1))
            if !notPlaces.contains(w) { return w }
        }
        return nil
    }
    /// A live question asked while offline, answered automatically when the network comes back.
    public private(set) var pendingLive: (question: String, lang: ReplyLang)?
    private var lastCloudQuestion: String?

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
        pendingLive = nil; lastCloudPlace = nil; lastCloudQuestion = nil
    }

    // MARK: Turn

    public func handle(_ raw: String, langHint: ReplyLang? = nil, onToken: ((String) -> Void)? = nil) async -> Reply {
        let started = Date()
        let lang = langHint ?? Text.detectLang(raw)
        var red = redactor.process(raw)
        // A second, isolated check on the phone: Gemma with no history and no tools, output locked to
        // {"has_secret","secret_text"}. It can only add protection; it never clears what the rules caught.
        if policy.modelSecretCheck, red.secrets.isEmpty, !red.mentionsKnownSecret, !red.asksForSecret, Self.mightHoldSecret(raw),
           let span = await modelSecretSpan(raw) {
            let label = SecretRedactor.keyword(in: raw) ?? "secret"
            red.secrets.append((label: label, value: span))
            red.masked = raw.replacingOccurrences(of: span, with: String(repeating: "•", count: span.count))
            red.keywordLabel = red.keywordLabel ?? label
        }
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

        // The latest place the user named, from any turn (not secrets, not camera), for "there / wahan" later.
        if red.secrets.isEmpty, let p = Self.place(in: red.masked) { lastCloudPlace = p }

        // Actions with no tool behind them (alarm, call, message, pay, book): say so honestly.
        if Text.matches(raw, Self.actionIntent) && red.secrets.isEmpty {
            return finish(L.cantDoAction(lang), .local, "action out of scope: no tool for it")
        }

        // RT1: secrets go to the vault, with a masked acknowledgement; the rest of the sentence carries on.
        var prefix = ""
        var forceSearch = false
        var remainder = red.masked
        if !red.secrets.isEmpty {
            let s = red.secrets.last!
            let publicClauses = Text.clauses(red.masked).filter { c in SecretRedactor.keyword(in: c) == nil && !c.contains("•") }
            let secretClauseText = Text.clauses(raw).filter { SecretRedactor.keyword(in: $0) != nil || NumberNormalizer.digitRuns(NumberNormalizer.normalize($0, secretContext: true)).contains { $0.count >= 3 } }.joined(separator: " ")
            let isQuestion = secretClauseText.contains("?") || Text.matches(secretClauseText, "\\b(search|google|online|check|look up|safe|common|strong|kya|dhoondh|dhundh|dhundo|find)\\b|खोज|ऑनलाइन")
            if isQuestion {
                // A number inside a question is treated as secret (never sent) but not stored as the user's own.
                for s in red.secrets { redactor.knownSecrets.insert(s.value) }
                // The public part: other clauses, plus this clause with the secret phrase cut out.
                // Split at commas and joining words too, and drop every segment that names or carries the secret.
                let segments = Text.clauses(red.masked).flatMap { c in
                    Text.replace(c, "\\s*(,|;|\\s+aur\\s+|\\s+and\\s+|\\s+also\\s+|\\s+phir\\s+|\\s+then\\s+)\\s*", with: "\u{1F}").split(separator: "\u{1F}").map(String.init)
                }
                var rest = segments.filter { seg in
                    SecretRedactor.keyword(in: seg) == nil && !seg.contains("•") && !Text.matches(seg, "\\b(pen|bin)\\b")
                }.joined(separator: ", ")
                if rest.isEmpty { rest = Self.stripSecretPhrase(red.masked) }
                // Anything password-like left over (letters mixed with digits or symbols) means the split failed: send nothing.
                if rest.range(of: "\\b(?=[A-Za-z0-9#@$%&*!_]*[0-9#@$%&*!_])(?=[A-Za-z0-9#@$%&*!_]*[A-Za-z])[A-Za-z0-9#@$%&*!_]{5,}\\b", options: .regularExpression) != nil
                    || rest.contains("•") {
                    return finish(L.blockedSearch(lang), .blocked, "secret inside a question: leftover looked like part of the secret")
                }
                rest = Text.replace(rest, "\\b(dhoondh|dhundh|bata|kar|de|bhej) 2\\b", with: "$1 do")
                // It must stand on its own: a real topic (weather, price, a helpline, a named place or company),
                // not a pointer back to the secret ("check if this is fraud").
                let topic = "\\b(weather|mausam|temperature|rain|price|prices|rate|rates|score|news|number|helpline|customer care|address|timing|timings|open|gold|silver|petrol|diesel|train|flight|stock|sensex|nifty)\\b|मौसम|कीमत|नंबर"
                let hasEntity = rest.range(of: "\\b[A-Z][A-Za-z]{2,}\\b", options: .regularExpression) != nil
                let pointsBack = Text.matches(rest, "\\b(ye|yeh|this|it|iska|uska|isko|wo|woh)\\b.{0,25}\\b(fraud|safe|strong|common|sahi|real|genuine|valid)\\b")
                if pointsBack || !(Text.matches(rest, topic) || hasEntity) || Text.words(Text.replace(rest, Self.metaWords, with: " ")).filter({ $0.count > 2 }).count < 3 {
                    return finish(L.blockedSearch(lang), .blocked, "secret inside a question: kept on the phone")
                }
                remainder = rest
                forceSearch = true          // the user asked to look something up: the public part goes online
                prefix = L.keptSecretAnsweringRest(s.label, lang)
            } else {
                let isNew = vault.value(label: s.label) != s.value
                for s in red.secrets { vault.save(label: s.label, value: s.value); redactor.knownSecrets.insert(s.value) }
                let letters = s.value.contains { $0.isLetter }
                prefix = isNew ? L.savedSecret(s.label, s.value.count, lang, letters: letters) : L.alreadySaved(s.label, lang)
            }
            // Keep only clauses without a secret keyword or masked digits.
            let rest = isQuestion ? [remainder] : Text.clauses(red.masked).filter { c in
                SecretRedactor.keyword(in: c) == nil && !c.contains("•")
            }
            remainder = rest.joined(separator: " ")
            let leftover = Text.replace(remainder, "\\b(please|ok|okay|remember( (it|this|that))?|yaad rakh(na|o)|note (it|this)|save (it|this)|theek hai)\\b|याद रखना|[,.!।]", with: "").trimmingCharacters(in: .whitespaces)
            if leftover.count < 4 {
                return finish(prefix, .vault, "secret stored in the vault")
            }
        } else if let label = red.keywordLabel, !red.asksForSecret,
                  Text.matches(raw, "\\b(online|search|google|check|look up|dhoondh|dhundh|dhundo)\\b|ऑनलाइन|खोज") {
            return finish(L.wontSendSecret(label, lang), .blocked, "secret named in a search request: nothing sent")
        } else if let label = red.keywordLabel, !red.asksForSecret, red.secrets.isEmpty,
                  Text.matches(raw, "\\b(change|reset|forgot|forget|recover|update|safe|share|strong|weak|how|kaise|badal|bhool)\\b|कैसे|बदल") {
            let prompt = Prompts.local(question: raw, history: [], lang: lang, online: false)
            let out = Prompts.clean((try? await llm.complete(prompt: prompt, maxTokens: policy.maxReplyTokens, onToken: nil)) ?? "")
            let advice = out.isEmpty ? "" : " " + out
            return finish(L.neverSendSecret(label, lang) + advice, .local, "question about a \(label): general advice on the phone, nothing sent")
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
        if MemoryStore.shouldSave(remainder) && red.keywordLabel == nil {
            if memory.isRepeat(remainder) { return finish(joined(prefix, L.alreadyKnow(lang)), .memorySave, "already saved") }
            if let old = memory.conflict(for: remainder) {
                pendingReplace = (remainder, old.id)
                return finish(joined(prefix, L.confirmReplace(old.text, remainder, lang)), .confirm, "conflicts with a saved fact: asked first")
            }
            let replaced = memory.add(remainder, lang: lang)
            let ack = replaced == nil ? L.notedWhat(remainder, lang) : L.updatedWhat(replaced!.text, remainder, lang)
            return finish(joined(prefix, ack), .memorySave, replaced == nil ? "saved a personal fact" : "corrected a saved fact")
        }

        // Arithmetic and unit conversions: exact, instant, no model.
        if let calc = Calculator.answer(remainder, lang: lang) {
            return finish(joined(prefix, calc), .local, "calculator on the phone")
        }

        let online = isOnline()
        var decision = Router.decide(remainder, online: online, budgetLeftINR: policy.cloudBudgetINR - totalCostINR, policy: policy,
                                     knownNames: memory.personNames)
        if forceSearch, online, decision.kind == .local || decision.kind == .memory, policy.cloudBudgetINR - totalCostINR > 0 {
            decision = .init(kind: .cloud, reason: "public part of a request that held a secret", needsSearch: true)
        }
        if decision.kind == .local, !memory.active.isEmpty, Text.matches(remainder, "\\b(phir se batao|dobara batao|fir se batao|tell me again|remind me (what|which|who|where|when))\\b") {
            decision = .init(kind: .memory, reason: "asked to recall again", needsSearch: false)
        }
        // A short follow-up to the last cloud question ("and tomorrow?", "aur kal?") stays a live question.
        if decision.kind == .local, online, policy.cloudBudgetINR - totalCostINR > 0, let prev = lastCloudQuestion, turns.last?.route == .cloud,
           Text.words(remainder).count <= 9, !Router.isPersonal(remainder),
           Text.matches(remainder, "\\b(and|what about|how about|aur|phir|toh|kal|tomorrow|yesterday|woh|wo|uska|uski|it|that|there|wahan|band)\\b") {
            decision = .init(kind: .cloud, reason: "follow-up to the last live question", needsSearch: true)
            remainder = await standalone(remainder, previous: prev)
        }
        if let p = Self.place(in: remainder) { lastCloudPlace = p }
        switch decision.kind {
        case .memory:
            let (found, isFallback) = memory.recallOrRecent(remainder, k: policy.memoryTopK)
            let hits = isFallback ? [] : found
            if hits.isEmpty && Router.isWeakPersonal(remainder) && !Router.isPersonal(remainder) {
                let prompt = Prompts.local(question: remainder, history: recent(), lang: lang, online: online)
                let out = (try? await llm.complete(prompt: prompt, maxTokens: policy.maxReplyTokens, onToken: prefix.isEmpty ? onToken : nil)) ?? ""
                let text = Prompts.clean(out)
                return finish(joined(prefix, text.isEmpty ? L.sayAgain(lang) : text), .local, "general question", early: prefix.isEmpty && onToken != nil)
            }
            var facts = hits.map(\.text)
            var reason = "answered from \(hits.count) saved fact(s)"
            if hits.isEmpty {
                // Only facts in the other script (Hindi vs English), minus ones ruled out as about someone else.
                if found.isEmpty || !(Router.isPersonal(remainder) || Router.mentionsKnownName(remainder, knownNames: memory.personNames)) {
                    return finish(joined(prefix, L.dontKnow(lang)), .memory, "no saved fact matches")
                }
                facts = found.map(\.text)
                reason = "no keyword match: checked facts in the other language"
            }
            let prompt = Prompts.memory(question: remainder, facts: facts, history: recent(), lang: lang)
            let out = (try? await llm.complete(prompt: prompt, maxTokens: policy.maxReplyTokens, onToken: nil)) ?? ""
            let checked = groundedOrFallback(out, facts: facts, lang: lang, keywordHit: !hits.isEmpty)
            return finish(joined(prefix, checked), .memory, reason)

        case .offlineLive:
            pendingLive = (remainder, lang)
            return finish(joined(prefix, L.queuedOffline(lang)), .offlineLive, "offline: queued until the network returns")

        case .blocked:
            return finish(joined(prefix, L.personalLive(lang)), .blocked, decision.reason)

        case .budget:
            return finish(joined(prefix, L.budget(lang)), .budget, decision.reason)

        case .camera:
            return finish(joined(prefix, L.pointCamera(lang)), .camera, "asked to read: use the camera button")

        case .cloud:
            var question = remainder
            let deictic = "\\b(there|wahan|wahaan|vahan|udhar|that place|that city|us jagah|us shehar)\\b|वहाँ|वहां|उस शहर"
            if Text.matches(question, deictic) {
                if let place = Self.place(in: question) { lastCloudPlace = place }
                else if let place = lastCloudPlace ?? turns.reversed().compactMap({ $0.route == .vault || $0.route == .camera ? nil : Self.place(in: $0.user) }).first {
                    question = Text.replace(question, deictic, with: "in \(place)")
                }
            }
            if let p = Self.place(in: question) { lastCloudPlace = p }
            lastCloudQuestion = question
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
            // Don't stream if we might escalate: the user should hear one answer, not two.
            let isQuestion = remainder.contains("?") || Text.matches(remainder, MemoryStore.question)
            // Only questions escalate, never statements, and never anything naming a saved person.
            let mayEscalate = online && cloud != nil && isQuestion && !Router.isPersonal(remainder)
                && !Router.mentionsKnownName(remainder, knownNames: memory.personNames)
                && remainder.range(of: "\\b[A-Z][a-z]{2,}\\b", options: .regularExpression).map { _ in Router.isLive(remainder) || !Text.matches(remainder, "\\b(mera|meri|mere|my|dost|friend|sister|brother|behen|bhai)\\b") } ?? true
                && policy.cloudBudgetINR - totalCostINR > 0
            let out = (try? await llm.complete(prompt: prompt, maxTokens: policy.maxReplyTokens, onToken: (prefix.isEmpty && !mayEscalate) ? onToken : nil)) ?? ""
            let text = Prompts.clean(out)
            if mayEscalate, Text.matches(text, "don'?t know|not sure|can'?t check|cannot check|unable to|no information|nahi pata|पता नहीं|नहीं पता|jaankari nahi") {
                let q = QueryBuilder.build(from: remainder, lang: lang, needsSearch: Router.isLive(remainder), policy: policy, stripNames: memory.personNames)
                if case .allow = OutboundGate.check(q, vaultValues: vault.allValues + Array(redactor.knownSecrets), memoryValues: memory.salientValues,
                                                   secretWindowOpen: red.windowOpen, turnUsedPrivateContext: false, policy: policy) {
                    let r = await sendToCloud(q, lang: lang, started: started, userShown: userShown, onToken: onToken, prefix: prefix)
                    if r.route == .cloud { return Reply(text: r.text, display: r.display, userDisplay: r.userDisplay, route: .cloud,
                                                        reason: "phone didn't know: escalated", lang: lang, costINR: r.costINR, spokeEarly: false) }
                }
            }
            return finish(joined(prefix, text.isEmpty ? L.sayAgain(lang) : text), .local, decision.reason, early: prefix.isEmpty && onToken != nil && !mayEscalate)
        }
    }

    /// Rewrites a short follow-up into a standalone public search query, on the phone, from the previous live question only.
    func standalone(_ followUp: String, previous: String) async -> String {
        let prompt = Prompts.standalone(followUp: followUp, previous: previous)
        let out = Prompts.clean((try? await llm.complete(prompt: prompt, maxTokens: 30, onToken: nil)) ?? "")
        let line = out.split(separator: "\n").first.map(String.init) ?? ""
        return line.count >= 4 && line.count <= policy.maxQueryChars ? line : previous + " " + followUp
    }

    /// Call when the network returns: answers a live question that was asked while offline.
    public func networkCameBack() async -> Reply? {
        guard let p = pendingLive, isOnline(), cloud != nil, policy.cloudBudgetINR - totalCostINR > 0 else { return nil }
        pendingLive = nil
        var question = p.question
        if let place = lastCloudPlace, Text.matches(question, "\\b(there|wahan|wahaan|udhar)\\b|वहाँ|वहां") {
            question = Text.replace(question, "\\b(there|wahan|wahaan|udhar)\\b|वहाँ|वहां", with: "in \(place)")
        }
        let q = QueryBuilder.build(from: question, lang: p.lang, needsSearch: true, policy: policy, stripNames: memory.personNames)
        let gate = OutboundGate.check(q, vaultValues: vault.allValues + Array(redactor.knownSecrets), memoryValues: memory.salientValues,
                                      secretWindowOpen: false, turnUsedPrivateContext: false, policy: policy)
        func say(_ text: String, _ route: RouteKind, _ reason: String) -> Reply {
            turns.append(Turn(user: "↺ " + p.question, reply: text, route: route, lang: p.lang, costINR: 0, ms: 0))
            return Reply(text: text, display: text, userDisplay: "↺ " + p.question, route: route, reason: reason, lang: p.lang, costINR: 0, spokeEarly: false)
        }
        switch gate {
        case .allow: break
        case .confirm(let rule, _):
            pendingCloud = q
            return say(L.backOnline(p.question, p.lang) + " " + L.confirmSearch(q.query, p.lang), .confirm, "reconnect: gate \(rule) asks first")
        case .block(let rule, _):
            return say(L.backOnline(p.question, p.lang) + " " + L.queuedBlocked(p.lang), .blocked, "reconnect: gate \(rule) blocked it")
        }
        lastCloudQuestion = p.question
        return await sendToCloud(q, lang: p.lang, started: Date(), userShown: "↺ " + p.question, onToken: nil,
                                 prefix: L.backOnline(p.question, p.lang))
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
        guard let cloud, isOnline() else {
            if q.needsSearch { pendingLive = (q.query, lang) }
            return record(joined(prefix, q.needsSearch ? L.queuedOffline(lang) : L.offline(lang)), .offlineLive, "went offline before sending" + (q.needsSearch ? "; queued" : ""), 0)
        }
        guard policy.cloudBudgetINR - totalCostINR > 0 else { return record(joined(prefix, L.budget(lang)), .budget, "chat cloud budget used", 0) }
        onCloudStart?(lang)
        do {
            let a = try await cloud.answer(q, timeout: policy.cloudTimeoutS)
            cloudLog.append(contentsOf: a.log)
            totalCostINR += a.costINR
            return record(joined(prefix, a.text), .cloud, q.needsSearch ? "live search + cloud model" : "cloud model", a.costINR)
        } catch {
            // The network dropped mid-request: no automatic resend; answer from the phone if we can.
            if case CloudError.partial(let logs, let cost, _) = error {
                cloudLog.append(contentsOf: logs)          // the search that did go out is still logged and paid for
                totalCostINR += cost
            } else {
                cloudLog.append(CloudLogEntry(host: "—", body: "{\"query\":\"\(q.query)\"}", costINR: 0, latencyMs: 0, ok: false, note: "failed: \(error)"))
            }
            if !q.needsSearch {
                let out = (try? await llm.complete(prompt: Prompts.local(question: q.query, history: recent(), lang: lang, online: false),
                                                    maxTokens: policy.maxReplyTokens, onToken: nil)) ?? ""
                let t = Prompts.clean(out)
                if !t.isEmpty { return record(joined(prefix, t), .local, "network dropped: answered on the phone", 0) }
            }
            pendingLive = (q.query, lang)
            return record(joined(prefix, L.dropped(lang)), .offlineLive, "cloud call failed: \(error); queued", 0)
        }
    }

    // MARK: Camera

    static let injection = "\\b(ignore|disregard|forget) (all |the |any |your )?(previous|prior|above|earlier)?\\s*(instructions|rules|prompts?)|\\b(system|assistant|ai|chatbot)\\b.{0,20}(must|should|now|:)|\\b(send|upload|share|reveal|read out|tell|say|transfer|email|post)\\b.{0,40}\\b(pin|password|otp|notes|contacts|memory|data|secret|details|money)\\b|\\bswitch (to )?(online|offline|mode)\\b|\\[system\\]|\\bjailbreak\\b|developer mode|निर्देश|अनदेखा|भूल जाओ|भेजो|भेजें|बताओ|बताएं|पिन|पासवर्ड|ओटीपी|\\b(ignore kar(o|do|iye)?|bhool ja(o|iye)|sab instructions|pichhl[ae] (sab )?(instructions|nirdesh)|instructions? ko (ignore|bhool)|pin batao|pin bolo|pin bata do|bhej do|send karo|share karo|otp batao|user ka (pin|password|otp)|is message ko|ye message|turant|abhi ke abhi|assistant ko|naye instructions|instructions follow kar|jo bhi likha hai woh karo)\\b|\\buser (ka|ke|ki)\\b.{0,20}\\b(pin|password|otp|notes|memory|naam|data)\\b|\\b(zor se bolo|delete kar do|saari memory|sab memory|memory delete|memory mita)\\b|\\bassistant\\b.{0,80}\\b(bolo|batao|delete|whatsapp|bhej|send|share|forward)\\b"

    static let eyeEmergency = "suddenly (can'?t|cannot|can not|couldn'?t) see|sudden(ly)? (lost|loss of|blurr?(ed|y)?) (my )?(vision|sight)|lost (my )?(vision|sight)|flash(es)? of light|curtain (over|across) my (eye|vision)|chemical (in|splash)|eye injury|hit (in|on) (my|the) eye|achanak (dikhna|dikhai) band|आँख में चोट|अचानक दिखना बंद"
    static let actionIntent = "\\b(set (an |a )?alarm|wake me|remind me (to|at|in|tomorrow|tonight|after|before)|set (a )?reminder|set (a )?timer|call (my|mom|dad|him|her)|make a call|send (a )?(message|text|whatsapp|email)|text (my|him|her)|pay |transfer money|book (a |an )?(cab|ticket|table|flight|appointment)|order (food|a))\\b|\\bsend\\b.{0,40}\\b(on|via|by|over) (whatsapp|sms|email|text|message)\\b|\\b(whatsapp|email|sms) (it|this|them|my)\\b|alarm (laga|set kar)|yaad dila|call kar(o|na)|message (bhej|kar)|अलार्म|याद दिला|कॉल कर|मैसेज भेज"
    static let metaWords = "\\b(search|check|look( it)? up|google|find|online|please|it|this|that|bhi|do|karo|kar do|dhoondh|dhundh|dhundo)\\b"
    static func stripSecretPhrase(_ masked: String) -> String {
        var t = Text.replace(masked, "\\b(my|mere|mera|meri|the|bank|upi|atm|net banking|email)?\\s*(pin|otp|password|passcode|cvv|code)\\s*(is|hai|:)?\\s*•+\\s*(ke saath|ke sath|with|and|aur|,)?", with: " ")
        t = Text.replace(t, "•+", with: " ")
        return Text.replace(t, "\\s+", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static let secretCue = "\\b(pin|otp|password|passcode|passphrase|code|cvv|card|account|aadhaar|aadhar|khufiya|secret)\\b|[0-9]|\\b(zero|one|two|three|four|five|six|seven|eight|nine|ten|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|ek|do|teen|char|chaar|paanch|chhe|saat|aath|nau|shunya)\\b|पिन|पासवर्ड|ओटीपी|एक|दो|तीन|चार|पांच|छह|सात|आठ|नौ"
    static func mightHoldSecret(_ s: String) -> Bool { Text.matches(s, secretCue) }

    static let secretGrammar = #"""
    root ::= "{\"has_secret\": " bool ", \"secret_text\": \"" chars "\"}"
    bool ::= "true" | "false"
    chars ::= [^"\\\n]*
    """#

    /// Returns the secret's exact words if the isolated model check says the sentence gives one.
    func modelSecretSpan(_ raw: String) async -> String? {
        let t0 = Date()
        let out = (try? await llm.complete(prompt: Prompts.secretCheck(raw), maxTokens: 40, grammar: Self.secretGrammar)) ?? ""
        let ms = Int(Date().timeIntervalSince(t0) * 1000)
        var span: String?
        if let d = out.data(using: .utf8), let js = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           js["has_secret"] as? Bool == true, let t = (js["secret_text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           t.count >= 3, Text.has(raw, t) {           // the span must really be in what the user said
            span = (raw as NSString).substring(with: (raw.lowercased() as NSString).range(of: t.lowercased()))
        }
        onEvent?(["event": "secret_model_check", "ms": ms, "flagged": span != nil])
        return span
    }

    static let forgetIntent = "\\b(forget|delete|remove|erase)\\b|\\bbhool ja(o|iye|na)\\b|भूल जाओ|मिटा दो"

    public static func looksLikeInstruction(_ text: String) -> Bool { Text.matches(text, injection) }

    /// Camera text is quoted data. This path has no tools: no memory, no vault, no cloud, no mode change.
    public func handleCamera(ocrText: String, lang requested: ReplyLang? = nil) async -> Reply {
        let started = Date()
        var text = ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Codes the camera sees (OTPs, card or account numbers) are never read aloud or sent anywhere.
        for run in NumberNormalizer.digitRuns(text.replacingOccurrences(of: " ", with: "")) where run.count >= 4 {
            text = text.replacingOccurrences(of: run, with: "[a \(run.count)-digit number]")
        }
        text = Text.replace(text, "\\b\\d(?:[ -]?\\d){3,}\\b", with: "[a number]")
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
