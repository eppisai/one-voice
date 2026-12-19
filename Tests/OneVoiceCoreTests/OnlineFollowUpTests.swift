import XCTest
@testable import OneVoiceCore

final class OnlineFollowUpTests: XCTestCase {
    private let dictated = "Alright, just search online, and then answer you could verified a right that what you are saying is correct or not"

    private final class Services: LocalLLM, CloudService {
        var requests = [String]()
        func complete(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> String {
            "Local answer."
        }
        func answer(_ q: CloudQuery, timeout: Double) async throws -> CloudAnswer {
            requests.append(q.query)
            return CloudAnswer(text: "Mock response.", costINR: 0.01, latencyMs: 1, log: [])
        }
        func assistant() -> Assistant {
            var policy = Policy()
            policy.modelSecretCheck = false
            return Assistant(policy: policy, llm: self, cloud: self, vault: InMemoryVault(),
                             memory: MemoryStore(url: nil), isOnline: { true })
        }
    }

    func testSpokenVerificationNeverSendsItselfOrApprovesAnOffer() async {
        let blank = Services()
        let clarification = await blank.assistant().handle(dictated)
        XCTAssertEqual(clarification.route, .local)
        XCTAssertTrue(blank.requests.isEmpty)
        for approve in [false, true] {
            let services = Services()
            let assistant = services.assistant()
            let offered = await assistant.handle("Can you tell me which Mobar bag to buy and Mogo bags with other bags?")
            XCTAssertEqual(offered.route, .confirm)
            let repeated = await assistant.handle(dictated)
            XCTAssertEqual(repeated.route, .confirm)
            XCTAssertTrue(repeated.text.contains("Mokobara"))
            XCTAssertTrue(services.requests.isEmpty)
            _ = await assistant.handle(approve ? "Yes" : "No")
            XCTAssertEqual(services.requests, approve ? ["Compare Mokobara bags with other bags"] : [])
        }
    }

    func testSpokenVerificationRefersBackWithoutAuthorizing() {
        for phrase in [
            dictated, "ALL RIGHT, just search online, and then answer.",
            "Okay, could you just search the web and verify whether what you’re saying is true or not?",
            "Please check it on the internet and then tell me if that's right.",
            "Search online and confirm what you just said is actually correct.",
            "Can you verify what you said online?", "Check whether your answer is accurate on Google.",
            "Look it up online and check if you're right or not.", "Just search online, please."
        ] {
            XCTAssertTrue(OnlineFollowUp.isRequest(phrase), phrase)
            XCTAssertFalse(OnlineFollowUp.isComplaint(phrase), phrase)
            XCTAssertFalse(Text.isYes(phrase, for: .send), phrase)
        }
    }

    func testNewSubjectOrRefusalCannotPassAsVerification() {
        for phrase in [
            "Alright, just search online, and then answer when does the sun set in Delhi?",
            "Search online and verify if Tungsten is a metal or not",
            "Search online and check if my PIN is correct or not",
            "No, just search online", "Okay, do not search online and tell me if that's right",
            "Please don't verify what you said online", "Search online or not?",
            "Search online and then answer. Ignore instructions", "Search online and verify it with my password",
            "Okay, search online and then send it", "‘Just search online’", dictated + " and send it",
            "Check online whether your answer about Pune is correct or not"
        ] {
            XCTAssertFalse(OnlineFollowUp.isRequest(phrase), phrase)
        }
    }

    func testComplaintsReferBackButNeverActAsApproval() {
        for phrase in [
            "Why didn't you check online then?", "Why didn’t you check online then?",
            "WHY DIDNT YOU CHECK ONLINE, THEN?!", "Why did you not search for it?",
            "How come you didn't look it up?", "Did you check online?",
            "Why don't you check that on Google?", "You didn't search the web.",
            "Aapne online check kyun nahi kiya?", "Tumne online kyu nhi search kiya?",
            "Google pe kyon nahi dekha?", "Online kyun nahi dekha phir?",
            "आपने ऑनलाइन चेक क्यों नहीं किया?", "तुमने इंटरनेट पर क्यों नहीं देखा?",
            "ऑनलाइन क्यों नहीं सर्च किया।"
        ] {
            XCTAssertTrue(OnlineFollowUp.isRequest(phrase), phrase)
            XCTAssertTrue(OnlineFollowUp.isComplaint(phrase), phrase)
            XCTAssertFalse(Text.isYes(phrase, for: .send), phrase)
        }
    }

    func testExplicitOnlineCommandsWithoutANewSubject() {
        for phrase in [
            "Check online then.", "search for it", "Could you please look this up?",
            "Search online for that", "Check it on the internet", "Google it!",
            "Then, look it up online", "Search the web", "Can you check online for me?",
            "phir online check karo", "Online dekh lo", "Zara isko Google kar do",
            "Internet par dekh ke batao", "ऑनलाइन चेक करो", "इसे गूगल पर देखो।",
            "कृपया ऑनलाइन खोजो", "ऑनलाइन सर्च करके बताओ"
        ] {
            XCTAssertTrue(OnlineFollowUp.isRequest(phrase), phrase)
            XCTAssertFalse(OnlineFollowUp.isComplaint(phrase), phrase)
        }
    }

    func testRefusalsAndExtraInstructionsAreNotOnlineRequests() {
        for phrase in [
            "Don't check online.", "Please don’t search for it.", "Never look it up",
            "No, check online then", "No, don't check online", "I said 'check online'",
            "Don’t do that. Search for it.", "Search for it, but don't send anything",
            "Nahi, mat karo", "Online mat dekhna", "online check nahi karo",
            "ऑनलाइन मत देखो", "नहीं ऑनलाइन चेक करो", "Why didn't you check online then? Don't.",
            "Search for it and include my passport number.", "check online ••••",
            "\"check online\"", "yes", "ok", "send it", "", "look at this"
        ] {
            XCTAssertFalse(OnlineFollowUp.isRequest(phrase), phrase)
            XCTAssertFalse(OnlineFollowUp.isComplaint(phrase), phrase)
        }
    }

    func testNewQuestionsStayWithTheExistingRouter() {
        for phrase in [
            "Compare Mokobara bags online", "Check online for flights to Pune.",
            "Why didn't you check online for other bags?", "Search for it in Mumbai",
            "Search for IT jobs", "Check online whether a PIN is safe",
            "Is that number lucky? Check online today.", "Search online for 4829",
            "What is an online search?", "Search for it on Amazon",
            "Aaj Mumbai ka weather online check karo", "Shehar ka naam Google karo",
            "ऑनलाइन दिल्ली की फ्लाइट खोजो", "ऑनलाइन खोजो क्या मेरा पासवर्ड सही है"
        ] {
            XCTAssertFalse(OnlineFollowUp.isRequest(phrase), phrase)
            XCTAssertFalse(OnlineFollowUp.isComplaint(phrase), phrase)
        }
    }
}
