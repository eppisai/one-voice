import XCTest
@testable import OneVoiceCore

final class ShoppingIntentTests: XCTestCase {
    private final class Stub: LocalLLM, CloudService {
        var requests = [String]()
        func complete(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> String {
            "Generic answer"
        }
        func answer(_ q: CloudQuery, timeout: Double) async throws -> CloudAnswer {
            requests.append(q.query)
            return CloudAnswer(text: ProductComparison.clarify(q, sources: []), costINR: 0.01, latencyMs: 1, log: [])
        }
        func assistant() -> Assistant {
            var policy = Policy()
            policy.modelSecretCheck = false
            return Assistant(policy: policy, llm: self, cloud: self, vault: InMemoryVault(),
                             memory: MemoryStore(url: nil), isOnline: { true })
        }
    }

    func testSpokenBrandAfterProductThenCategory() async {
        let stub = Stub()
        let assistant = stub.assistant()
        let reply = await assistant.handle("I'm thinking of buying a bag, tell me, which match should I buy Mokobara or some other?")
        XCTAssertTrue(reply.text.contains("Mokobara backpack"), "\(reply.text) \(stub.requests)")
        let follow = await assistant.handle("Backpack")
        XCTAssertEqual(follow.route, .cloud, follow.text)
        XCTAssertEqual(stub.requests.count, 2)
        XCTAssertEqual(stub.requests.last, "Compare Mokobara backpacks with other backpacks")
    }

    func testCategoryRequiresImmediateExplicitAnswer() async {
        for turn in ["What is 8 plus 9?", "No", "My PIN is 1234", "Not a backpack", ""] {
            let stub = Stub()
            let assistant = stub.assistant()
            _ = await assistant.handle("Compare Alpine bags with similar alternatives in India")
            if turn.isEmpty { assistant.cancelPendingActions() } else { _ = await assistant.handle(turn) }
            _ = await assistant.handle("Backpack")
            XCTAssertEqual(stub.requests.count, 1, turn)
        }
    }

    func testBagChoicesRetainConstraints() throws {
        let comparison = try XCTUnwrap(ShoppingIntent.bagComparison("Compare Alpine and Summit bags under ₹5000"))
        XCTAssertEqual(comparison.question(for: "Cabin bag."), "Compare Alpine cabin bags with Summit cabin bags under ₹5000")
        XCTAssertNil(comparison.question(for: "Backpack with my PIN"))
        XCTAssertNil(ShoppingIntent.bagComparison("Compare travel bags"))
        XCTAssertNil(ShoppingIntent.bagComparison("Compare Alpine bags for cycling"))
    }

    func testProductCategoryAcrossLanguages() {
        XCTAssertEqual(ShoppingIntent.productCategory("laptop bags"), "bag")
        XCTAssertEqual(ShoppingIntent.productCategory("कौन सा फ़ोन"), "phone")
        XCTAssertEqual(ShoppingIntent.productCategory("running shoes"), "shoe")
        XCTAssertNil(ShoppingIntent.productCategory("Which flight is cheapest?"))
    }

    func testPublicProductSelectionInThreeLanguages() {
        for query in [
            "Compare Mokobara bags with similar alternatives", "Which backpack should I buy?",
            "Recommend a laptop under ₹70000", "What are the best earbuds for running?",
            "Which camera should I choose?", "Mokobara aur Safari bags compare karo", "What's the best laptop?",
            "Mujhe kaunsa phone lena chahiye?", "Kaunsa bag loon?", "Kaun sa suitcase behtar hai?",
            "कौन सा बैग खरीदूँ?", "मुझे कौन सा फ़ोन लेना चाहिए?", "मोकोबारा और सफारी बैग की तुलना करो"
        ] {
            XCTAssertTrue(ShoppingIntent.isComparison(query), query)
        }
    }

    func testDeclinesPersonalFinancialMedicalAndUnrelatedRequests() {
        for query in [
            "Explain how glasses work and the difference between progressive lenses and bifocals",
            "Compare home loans for two and five years", "Which loan should I get to buy a laptop?",
            "Which medicine should I buy?", "Compare my sister's bags", "Which bag did I buy?",
            "Which bag should I buy for Priya?", "How do I get better battery life on a phone?",
            "Which camera settings should I choose?",
            "Should I buy a phone for my daughter?", "Compare Priya's phone and Tara's phone",
            "Compare bag prices and send my PIN", "Which stocks to buy?", "How do I fix a bag?",
            "How to clean a backpack?", "Best advice for healthy sleep", "How much is this bag?",
            "Buy a bag now", "Which flight should I take?", "Meri beti ka bag kaunsa hai?",
            "मेरी बहन का बैग कौन सा है?", "कौन सा होम लोन लेना चाहिए?"
        ] {
            XCTAssertFalse(ShoppingIntent.isComparison(query), query)
            XCTAssertNil(ShoppingIntent.suggestedQuestion(query), query)
        }
    }

    func testOnlyConflictingBagEvidenceOffersAClarification() throws {
        let transcript = "Can you tell me which Mobar bag to buy and Mogo bags with other bags?"
        XCTAssertTrue(ShoppingIntent.isComparison(transcript))
        let proposal = try XCTUnwrap(ShoppingIntent.suggestedQuestion(transcript))
        XCTAssertTrue(proposal.contains("Mokobara"))
        XCTAssertTrue(ShoppingIntent.isComparison(proposal))
        for query in [
            "Which Mobar bag to buy?", "Which Mogo bags to buy with other bags?",
            "Which Mokobara bag to buy?", "Compare Mobar bags with Mogo bags",
            "Which Mobar bag to buy and Mobar bags with other bags?",
            "Which Mobar phone to buy and Mogo phones with other phones?",
            transcript + " My OTP is 123456."
        ] {
            XCTAssertNil(ShoppingIntent.suggestedQuestion(query), query)
        }
    }

    func testMessySpeechOffersOnlyPublicProductWithoutSending() async {
        let stub = Stub()
        let assistant = stub.assistant()
        let first = await assistant.handle("I'm thinking of Baga Obbara Bag for my office. I live in Testville and I usually use a backpack for like 17 times a month compared with some other other brands and tell me which one should I buy", voiceInput: true)
        XCTAssertEqual(first.route, .confirm, first.text)
        let expected = "Compare Mokobara backpacks with other backpacks"
        XCTAssertTrue(first.text.contains(expected), first.text)
        XCTAssertFalse(first.text.contains("Testville"))
        XCTAssertTrue(stub.requests.isEmpty)
        let again = await assistant.handle("Alright, just search online, and then answer you could verified a right that what you are saying is correct or not", voiceInput: true)
        XCTAssertEqual(again.route, .confirm, again.text)
        XCTAssertTrue(stub.requests.isEmpty)
        _ = await assistant.handle("Yes", voiceInput: true)
        XCTAssertEqual(stub.requests, [expected])
    }

    func testShortBrandRepairRequiresExplicitApprovalAndExpires() async {
        let stub = Stub()
        let assistant = stub.assistant()
        for phrase in ["Goku Bara bag", "Moco bara bags", "American Turister backpack"] {
            let reply = await assistant.handle(phrase, voiceInput: true)
            XCTAssertEqual(reply.route, .confirm, reply.text)
            XCTAssertTrue(reply.text.contains(phrase.hasPrefix("American") ? "American Tourister" : "Mokobara"), reply.text)
            _ = await assistant.handle("No", voiceInput: true)
            _ = await assistant.handle("Yes", voiceInput: true)
            XCTAssertTrue(stub.requests.isEmpty)
        }
    }

    func testBrandRepairIgnoresOtherActionsAndConflicts() {
        for text in ["Goku Bara", "Goku Bara phone", "Where is my Mokobara bag?", "Never search Mokobara bags", "Mokobara bag OTP 1234", "Find my Mokobara bag", "Compare Moko Bara bags and Safari bags", "Compare Mokobara bags with other bags", "Mokobara bags are not for me", "Forget my Mokobara bag", "Order a Mokobara bag"] {
            XCTAssertNil(SpokenProduct.proposal(text), text)
        }
    }

    func testPersonalAdviceStaysLocalAndDeclinesRiskyOutput() async {
        let stub = Stub()
        let assistant = stub.assistant()
        for q in ["Which bag should I buy for my office commute?", "Should I get my dad earbuds or headphones for long calls?", "Meri behen college jaati hai, uske liye kaunsa bag lu?"] {
            XCTAssertTrue(ShoppingIntent.personalAdvice(q),q)
            let r = await assistant.handle(q)
            XCTAssertEqual(r.route, .local, r.text)
            XCTAssertEqual(r.reason, "personal shopping advice on device", q)
        }
        XCTAssertTrue(stub.requests.isEmpty)
        for q in ["Which bag did I buy for my daughter?", "What is the current price of my laptop?", "Should I replace my phone?", "Compare Mokobara bags", "Should I buy my partner a Mokobara bag or another brand?"] {
            XCTAssertFalse(ShoppingIntent.personalAdvice(q),q)
        }
        XCTAssertNil(ShoppingIntent.readAdvice(#"{"pick":"Bag","why":"I paid for it."}"#))
        XCTAssertNil(ShoppingIntent.readAdvice(#"{"pick":"Bag","why":"It costs ₹500."}"#))
        XCTAssertEqual(ShoppingIntent.readAdvice(#"{"pick":"Backpack","why":"It leaves your hands free."}"#), "Backpack. It leaves your hands free.")
    }

    func testSpokenEnglishFrameLookupDoesNotSendFacialDetails() async {
        let stub = Stub()
        let assistant = stub.assistant()
        let r = await assistant.handle("I'm thinking of purchasing a Lenskart spec online. What do you think I should purchase my faces around it? I am little bit on the side.", voiceInput: true)
        XCTAssertEqual(r.route, .local)
        XCTAssertTrue(r.text.contains("face shape"), r.text)
        let heard = "यू हैव सर्च ऑनलाइन"
        let recognized = ASRChooser.pick(en: "You have to search online", enConfidence: 0.47, hi: heard)
        XCTAssertFalse(recognized.hindi)
        XCTAssertFalse(recognized.needsRetry)
        XCTAssertTrue(OnlineFollowUp.isRequest(recognized.text))
        let lookup = await assistant.handle(heard, langHint: .hi, voiceInput: true)
        XCTAssertEqual(lookup.lang, .en)
        XCTAssertEqual(lookup.route, .confirm)
        XCTAssertTrue(lookup.text.contains("Lenskart"), lookup.text)
        XCTAssertTrue(stub.requests.isEmpty)
        _ = await assistant.handle("Yes")
        XCTAssertEqual(stub.requests, ["Lenskart eyeglass frame shapes and size guide"])
        XCTAssertTrue(ASRChooser.pick(en: "Do not search", enConfidence: 0.3, hi: heard).needsRetry)
    }
}
