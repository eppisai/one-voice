import XCTest
@testable import OneVoiceCore

private final class ScriptedModel: LocalLLM {
    let tokens: [String]
    init(_ tokens: [String]) { self.tokens = tokens }
    func complete(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> String {
        tokens.forEach { onToken?($0) }
        return tokens.joined()
    }
}

final class PrivacyAndReconnectTests: XCTestCase {
    private func assistant(tokens: [String], secret: String? = nil) -> Assistant {
        let vault = InMemoryVault()
        if let secret { vault.save(label: "test", value: secret) }
        var policy = Policy()
        policy.modelSecretCheck = false
        return Assistant(policy: policy, llm: ScriptedModel(tokens), cloud: nil, vault: vault,
                         memory: MemoryStore(url: nil), isOnline: { false })
    }

    func testStreamingCannotSpeakSplitSecretBeforeFinalMask() async {
        for (secret, tokens) in [
            ("8471", ["84", "71"]), ("8471", ["८४", "७१"]), ("8471", ["8 4", " 7 1"]),
            ("8471", ["eight four ", "seven one"]), ("8471", ["आठ चार ", "सात एक"]),
            ("Purple Mango", ["PURPLE ", "mango"])
        ] {
            let sample = assistant(tokens: ["The answer is "] + tokens + [". "], secret: secret)
            var chunks = ""
            let r = await sample.handle("Tell me a fun fact about penguins.") { chunks += $0 }
            XCTAssertEqual(r.route, .local)
            XCTAssertTrue(chunks.isEmpty)
            XCTAssertFalse(r.spokeEarly)
            XCTAssertTrue(r.text.contains("•"))
            XCTAssertFalse(r.text.contains(tokens.joined()))
            XCTAssertEqual(r.display, r.text)
        }
    }

    func testOrdinaryReplyCanStillStream() async {
        let sample = assistant(tokens: ["Penguins ", "swim."])
        var chunks = ""
        let r = await sample.handle("Tell me a fun fact about penguins.") { chunks += $0 }
        XCTAssertTrue(r.spokeEarly)
        XCTAssertEqual(chunks, "Penguins swim.")
    }

    func testSecretInTheCurrentTurnStaysOutOfMemoryAndSpeech() async {
        for (utterance, value) in [("My email password is perfect, purple elephant dance", "elephant"),
                                   ("मेरा में चार आठ नौ है", "489")] {
            let sample = assistant(tokens: ["Unexpected model call"])
            var chunks = ""
            let r = await sample.handle(utterance) { chunks += $0 }
            XCTAssertEqual(r.route, .vault)
            XCTAssertTrue(sample.memory.active.isEmpty)
            XCTAssertTrue(sample.cloudLog.isEmpty)
            XCTAssertFalse(sample.vault.allValues.isEmpty)
            XCTAssertTrue(chunks.isEmpty)
            XCTAssertFalse((r.userDisplay + r.display + r.text).lowercased().contains(value))
        }
    }

    func testGeneralRecapKeepsAnOlderIntroductionAndExcludesForgottenFacts() async {
        let sample = assistant(tokens: ["Invented reply"])
        sample.memory.add("My daughter's name is Maya.", lang: .en)
        let introduction = sample.memory.active[0].id
        for i in 1...7 { sample.memory.add("My project number is " + String(i), lang: .en) }
        for question in ["What do you know about me?", "Mere baare mein kya kya jaanti ho?", "मेरे बारे में क्या जानती हो?"] {
            let result = await sample.handle(question)
            XCTAssertEqual(result.route, .memory)
            XCTAssertTrue(result.text.contains("Maya"), question)
            XCTAssertFalse(result.text.contains("Invented"))
        }
        XCTAssertFalse(MemoryStore.isOverview("What do you know about Meher?"))
        XCTAssertFalse(MemoryStore.isOverview("What did I tell you about my car?"))
        sample.memory.forget([introduction])
        let after = await sample.handle("What do you remember about me?")
        XCTAssertFalse(after.text.contains("Maya"))
        XCTAssertTrue(sample.cloudLog.isEmpty)
    }

    func testPersonalIdentityRequiresTheCorrectRelationship() async {
        let sample = assistant(tokens: ["Unsupported guess"])
        sample.memory.add("My daughter's name is Maya.", lang: .en)
        sample.memory.add("My mother's name is Anita.", lang: .en)
        sample.memory.add("My wife's name is Tara.", lang: .en)
        sample.memory.add("Maya is nine years old.", lang: .en)
        let introduction = await sample.handle("Who is Maya?")
        XCTAssertTrue(introduction.text.contains("daughter"))
        let unknown = await sample.handle("माया की मम्मी का नाम क्या है?")
        XCTAssertEqual(unknown.route, .memory)
        XCTAssertEqual(unknown.text, L.dontKnow(.hi))
        sample.memory.add("माया की मम्मी का नाम रीना है।", lang: .hi)
        let known = await sample.handle("माया की मम्मी का नाम क्या है?")
        XCTAssertTrue(known.text.contains("रीना"))
        XCTAssertFalse(known.text.contains("Anita"))
        XCTAssertTrue(sample.cloudLog.isEmpty)
    }

    func testReconnectRequiresAnAnswerAndChecksRouteAndContent() {
        let e = ReplyExpectation(routes: ["cloud"], required: ["Mumbai", "Bombay"], forbidden: ["secret"])
        var reply = Reply(text: "Weather in Mumbai", display: "", userDisplay: "", route: .cloud,
                          reason: "", lang: .en, costINR: 0, spokeEarly: false)
        XCTAssertTrue(e.checksNetworkReply(id: nil))
        XCTAssertFalse(e.failures(for: nil).isEmpty)
        XCTAssertTrue(e.failures(for: reply).isEmpty)
        reply.route = .local
        reply.text = "Delhi secret"
        let errors = e.failures(for: reply, includeTestValues: false)
        XCTAssertEqual(errors.count, 3)
        XCTAssertFalse(errors.joined().contains("secret"))
    }

    func testNetworkChangeWithoutAnExpectationIsNotScored() {
        let event = ReplyExpectation(routes: nil, required: nil, forbidden: nil)
        XCTAssertFalse(event.checksNetworkReply(id: nil))
        XCTAssertTrue(event.checksNetworkReply(id: "OF3"))
        let negative = ReplyExpectation(routes: nil, required: nil, forbidden: ["private"])
        XCTAssertTrue(negative.checksNetworkReply(id: nil))
    }
}
