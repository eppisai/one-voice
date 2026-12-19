import XCTest
@testable import OneVoiceCore

final class ContextGraphTests: XCTestCase {
    private final class NoGeneration: LocalLLM {
        func complete(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> String {
            XCTFail("A grounded answer should not require a model call")
            return ""
        }
    }

    private let memory = MemoryStore(url: nil)
    private let question = "Where does my friend's mother live?"

    private func seed() {
        memory.add("Remember my friend’s name is Mira.", lang: .en)
        memory.add("Remember Mira’s mother’s name is Tara.", lang: .en)
        memory.add("Remember Tara lives in Pune.", lang: .en)
    }

    func testDirectNameRecallAcrossLanguages() async {
        var policy = Policy()
        policy.modelSecretCheck = false
        let assistant = Assistant(policy: policy, llm: NoGeneration(), cloud: nil, vault: InMemoryVault(),
                                  memory: memory, isOnline: { false })
        let saved = await assistant.handle("Acha sun, meri beti ka naam Meher hai.")
        XCTAssertEqual(saved.route, .memorySave)
        let recalled = await assistant.handle("What's my daughter's name again?")
        XCTAssertEqual(recalled.text, "Meher.")
        XCTAssertEqual(recalled.route, .memory)
        for question in ["What's my daughter's name again?", "What is my daughter’s name?",
                         "Meri beti ka naam kya hai?", "मेरी बेटी का नाम क्या है?"] {
            XCTAssertEqual(ContextGraph.lookup(question, in: memory), .answer("Meher", memory.active.map(\.id)))
        }
        XCTAssertNil(ContextGraph.lookup("What is my son's name?", in: memory))
        XCTAssertNil(ContextGraph.lookup("What's my daughter's school name?", in: memory))
        XCTAssertNil(ContextGraph.lookup("Who is my daughter?", in: memory))
    }

    func testAssistantTraversesThreeFactsWithoutGenerationOrCloud() async {
        var policy = Policy()
        policy.modelSecretCheck = false
        policy.llmFirst = false
        let assistant = Assistant(policy: policy, llm: NoGeneration(), cloud: nil, vault: InMemoryVault(),
                                  memory: memory, isOnline: { true })
        for saved in ["Remember my friend’s name is Mira.", "Remember Mira’s mother’s name is Tara.",
                      "Remember Tara lives in Pune."] {
            let result = await assistant.handle(saved)
            XCTAssertEqual(result.route, .memorySave, result.reason)
        }
        let original = memory.active.map(\.id)
        for text in [question, "मेरी दोस्त की माँ कहाँ रहती हैं?"] {
            let answer = await assistant.handle(text)
            XCTAssertEqual(answer.route, .memory)
            XCTAssertTrue(answer.text.contains("Pune"), answer.text)
            XCTAssertEqual(answer.reason, "linked 3 saved facts")
            XCTAssertEqual(answer.supportingFactIDs, original)
            XCTAssertEqual(assistant.supportingFacts(for: answer.supportingFactIDs), memory.active.map(\.text))
        }
        let correction = await assistant.handle("Actually Tara lives in Kochi.")
        XCTAssertEqual(correction.route, .memorySave, correction.reason)
        let corrected = await assistant.handle(question)
        XCTAssertEqual(corrected.text, "Kochi.")
        XCTAssertTrue(assistant.supportingFacts(for: original).isEmpty)
        XCTAssertEqual(corrected.supportingFactIDs, memory.active.map(\.id))
        XCTAssertEqual(corrected.supportingFactIDs.prefix(2), original.prefix(2))
        XCTAssertNotEqual(corrected.supportingFactIDs.last, original.last)
        XCTAssertEqual(assistant.supportingFacts(for: corrected.supportingFactIDs), memory.active.map(\.text))
        memory.forget(memory.active.filter { $0.text.contains("mother") }.map(\.id))
        let after = await assistant.handle(question)
        XCTAssertEqual(after.text, L.dontKnow(.en))
        XCTAssertEqual(after.route, .memory)
        XCTAssertTrue(after.supportingFactIDs.isEmpty)
        XCTAssertTrue(assistant.supportingFacts(for: corrected.supportingFactIDs).isEmpty)
        XCTAssertTrue(assistant.cloudLog.isEmpty)
    }

    func testSpokenPossessivesAndCorrectedRelationships() async {
        for cue in ["Actually,", "Correction:", "No wait,"] {
            let store = MemoryStore(url: nil)
            var policy = Policy()
            policy.modelSecretCheck = false
            let app = Assistant(policy: policy, llm: NoGeneration(), cloud: nil, vault: InMemoryVault(),
                                memory: store, isOnline: { false })
            for fact in ["My sister is Priya.", "Priya's husband is Rahul."] {
                let saved = await app.handle(fact)
                XCTAssertEqual(saved.route, .memorySave)
            }
            let first = await app.handle("uh, whats my sisters husbands name again??")
            XCTAssertEqual(first.text, "Rahul.")
            XCTAssertEqual(first.supportingFactIDs, store.active.map(\.id))
            for fact in [cue + " my sister is Neha.", "Neha's husband is Arjun."] {
                let saved = await app.handle(fact)
                XCTAssertEqual(saved.route, .memorySave)
            }
            XCTAssertTrue(app.supportingFacts(for: first.supportingFactIDs).isEmpty)
            let answer = await app.handle("What's my sister's husband's name?")
            XCTAssertEqual(answer.text, "Arjun.", cue)
            XCTAssertEqual(answer.supportingFactIDs, store.active.suffix(2).map(\.id))
            XCTAssertEqual(app.supportingFacts(for: answer.supportingFactIDs), store.active.suffix(2).map(\.text))
        }
    }

    func testMissingApostrophesCannotResolveAmbiguityOrChangeTheQuestion() {
        memory.add("My sister is Priya.", lang: .en)
        memory.add("Priya's husband is Rahul.", lang: .en)
        memory.add("My sister is Anya.", lang: .en)
        XCTAssertEqual(ContextGraph.lookup("um whats my sisters husbands name", in: memory), .ambiguous)
        for question in ["whats my sisters and husbands name", "whats my sisters husbands passport number",
                         "whats my sisters schools name", "whats James husbands name"] {
            XCTAssertNil(ContextGraph.lookup(question, in: memory), question)
        }
    }

    func testUsesExactActiveLinksAcrossLanguages() {
        seed()
        let proof = memory.active.map(\.id)
        XCTAssertEqual(proof.count, 3)
        memory.add("My mother's name is Ada.", lang: .en)
        memory.add("Ada lives in Delhi.", lang: .en)
        for text in [question, "मेरी दोस्त की माँ कहाँ रहती हैं?", "Meri dost ki mummy kahan rehti hai?"] {
            XCTAssertEqual(ContextGraph.lookup(text, in: memory), .answer("Pune", proof), text)
        }
        XCTAssertEqual(ContextGraph.lookup("Who is my friend's mom?", in: memory), .answer("Tara", Array(proof.prefix(2))))
        XCTAssertEqual(memory.groundedContext(question, lang: .en)?.reason, "linked 3 saved facts")
    }

    func testHindiFactsEnglishQuestion() {
        memory.add("मेरे भाई का नाम राहुल है।", lang: .hi)
        memory.add("राहुल की बेटी का नाम रिया है।", lang: .hi)
        memory.add("रिया जयपुर में रहती है।", lang: .hi)
        XCTAssertEqual(ContextGraph.lookup("Where does my brother’s daughter live?", in: memory),
                       .answer("जयपुर", memory.active.map(\.id)))
    }

    func testMissingEdgeIsNotInferredFromOtherPeople() {
        memory.add("My daughter's name is Meher.", lang: .en)
        memory.add("My mother's name is Neha.", lang: .en)
        memory.add("My wife's name is Amrita.", lang: .en)
        for text in ["Who is Meher's mother?", "Meher ki mummy ka naam kya hai?", "Who is my daughter's mother?"] {
            XCTAssertEqual(ContextGraph.lookup(text, in: memory), .missing, text)
        }
        memory.add("Meher's mother is Aruna.", lang: .en)
        XCTAssertEqual(memory.groundedContext("Who is Meher's mother?", lang: .en)?.text, "Aruna.")
    }

    func testCorrectionThenDeletionBreaksThePath() throws {
        seed()
        let link = try XCTUnwrap(memory.active.first { $0.text.contains("Tara") })
        let old = try XCTUnwrap(memory.active.last)
        memory.replaceFact(old, with: "Tara lives in Kochi")
        XCTAssertEqual(ContextGraph.lookup(question, in: memory), .answer("Kochi", memory.active.map(\.id)))
        memory.forget([link.id])
        XCTAssertEqual(ContextGraph.lookup(question, in: memory), .missing)
        XCTAssertTrue(memory.active.contains { $0.text.contains("Kochi") })
        memory.clear()
        XCTAssertEqual(ContextGraph.lookup(question, in: memory), .missing)
    }

    func testAmbiguousRoleOrSameNameDoesNotChooseByRecency() {
        seed()
        memory.add("My friend's name is Anya.", lang: .en)
        XCTAssertEqual(ContextGraph.lookup(question, in: memory), .ambiguous)
        memory.clear()
        seed()
        memory.add("My sister's name is Mira.", lang: .en)
        XCTAssertEqual(ContextGraph.lookup(question, in: memory), .ambiguous)
        XCTAssertEqual(ContextGraph.lookup("Who is Mira's mother?", in: memory), .ambiguous)
    }

    func testNoQuotedPayloadOrUnrelatedRouting() {
        memory.add("My sister's name is Ina", lang: .en)
        memory.add("Ina lives in Madrid and my PIN is ••••", lang: .en)
        XCTAssertEqual(ContextGraph.lookup("Where does my sister live?", in: memory), .missing)
        memory.add("My sister lives in London", lang: .en)
        let direct = "Where does my sister live?"
        XCTAssertNil(ContextGraph.lookup(direct, in: memory))
        XCTAssertTrue(memory.followUp(direct, previousUser: nil, lang: .en)?.text.contains("London") == true)
        for text in ["What is my friend's password?", "Who is a mother?", "Where does the president live?",
                     "What is the weather in Mumbai?", "Who is my sister?", "My friend lives in Paris."] {
            XCTAssertNil(memory.groundedContext(text, lang: .en), text)
        }
    }
}
