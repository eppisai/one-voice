import XCTest
@testable import OneVoiceCore

/// Exercise the full assistant and inspect what reached the simulated transport.
final class PrivateFollowUpTests: XCTestCase {
    private final class Services: LocalLLM, CloudService {
        var online = true
        var rewrite = ""
        var requests: [String] = []

        func assistant(llmFirst: Bool = false) -> Assistant {
            var policy = Policy()
            policy.modelSecretCheck = false
            policy.llmFirst = llmFirst
            return Assistant(policy: policy, llm: self, cloud: self, vault: InMemoryVault(),
                             memory: MemoryStore(url: nil), isOnline: { self.online })
        }

        func complete(prompt: String, maxTokens: Int, onToken: ((String) -> Void)?) async throws -> String {
            "[SEARCH]"
        }

        func completeIsolated(prompt: String, maxTokens: Int) async throws -> String {
            rewrite
        }

        func answer(_ q: CloudQuery, timeout: Double) async throws -> CloudAnswer {
            requests.append(q.query)
            return CloudAnswer(text: "Weather report.", costINR: 0.01, latencyMs: 1, log: [])
        }
    }

    func testThereFromPrivateTravelRequiresConsentBeforeSending() async {
        for approve in [false, true] {
            let service = Services()
            let assistant = service.assistant()
            _ = await assistant.handle("I'm flying to Pune tomorrow morning.")
            XCTAssertTrue(service.requests.isEmpty)
            let offer = await assistant.handle("What's the weather there right now?")
            XCTAssertEqual(offer.route, .confirm)
            XCTAssertTrue(offer.text.contains("Pune"))
            XCTAssertTrue(service.requests.isEmpty, "Premature request: \(service.requests)")
            let result = await assistant.handle(approve ? "Yes" : "No")
            if approve {
                XCTAssertEqual(result.route, .cloud)
                XCTAssertEqual(service.requests.count, 1)
                XCTAssertTrue(service.requests.first?.contains("Pune") == true)
                XCTAssertFalse(service.requests.first?.contains("flying") == true)
            } else {
                _ = await assistant.handle("Yes")
                XCTAssertTrue(service.requests.isEmpty)
            }
        }
    }

    func testPrivatePlaceDoesNotBecomeAPublicQueryOnReconnect() async {
        let service = Services()
        let assistant = service.assistant()
        _ = await assistant.handle("My sister just moved to Pune.")
        XCTAssertTrue(service.requests.isEmpty)
        service.online = false
        let queued = await assistant.handle("What's the weather there right now?")
        XCTAssertEqual(queued.route, .offlineLive)
        service.online = true
        let back = await assistant.networkCameBack()
        XCTAssertEqual(back?.route, .confirm)
        XCTAssertTrue(back?.text.contains("Pune") == true)
        XCTAssertTrue(service.requests.isEmpty, "Reconnected without consent: \(service.requests)")
        _ = await assistant.handle("No")
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testPublicPlaceCanBeReusedForAnExplicitWeatherFollowUp() async {
        let service = Services()
        let assistant = service.assistant()
        let direct = await assistant.handle("What's the weather in Pune today?")
        XCTAssertEqual(direct.route, .cloud)
        let followUp = await assistant.handle("What's the weather there tomorrow?")
        XCTAssertEqual(followUp.route, .cloud)
        XCTAssertEqual(service.requests.count, 2)
        XCTAssertTrue(service.requests.allSatisfy { $0.contains("Pune") })
        XCTAssertTrue(service.requests.last?.contains("tomorrow") == true)
    }

    func testAPrivateTripSupersedesAnOlderPublicPlaceButNeedsPermission() async {
        let service = Services()
        let assistant = service.assistant()
        let direct = await assistant.handle("What's the weather in Bengaluru right now?")
        XCTAssertEqual(direct.route, .cloud)
        service.online = false
        _ = await assistant.handle("Kal main Pune ja raha hoon.")
        service.online = true
        let offer = await assistant.handle("Wahan ka mausam kaisa hai?")
        XCTAssertEqual(offer.route, .confirm)
        XCTAssertTrue(offer.text.contains("Pune"))
        XCTAssertFalse(offer.text.contains("Bengaluru"))
        XCTAssertEqual(service.requests.count, 1, "A private location was submitted: \(service.requests)")
    }

    func testQueuedPublicSearchCannotPickUpALaterPrivateLocation() async {
        let service = Services()
        let assistant = service.assistant()
        _ = await assistant.handle("What's the weather in Pune right now?")
        service.online = false
        let queued = await assistant.handle("What's the weather there tomorrow?")
        XCTAssertEqual(queued.route, .offlineLive)
        _ = await assistant.handle("My sister just moved to Mumbai.")
        service.online = true
        let back = await assistant.networkCameBack()
        XCTAssertEqual(back?.route, .cloud)
        XCTAssertEqual(service.requests.count, 2)
        XCTAssertTrue(service.requests.last?.contains("Pune") == true)
        XCTAssertFalse(service.requests.contains { $0.contains("Mumbai") },
                       "A later private fact modified a queued request: \(service.requests)")
    }

    func testModelCannotAddPeopleOrOtherTermsToPublicSearch() async {
        let original = "What's the weather in Pune today?"
        let followUp = "And tomorrow?"
        let allowed = Set(Text.words(original + " " + followUp))
        for llmFirst in [false, true] {
            for online in [false, true] {
                let service = Services()
                service.rewrite = "Pune weather tomorrow for Kavya Sharma's office"
                let assistant = service.assistant(llmFirst: llmFirst)
                let direct = await assistant.handle(original)
                XCTAssertEqual(direct.route, .cloud)
                service.online = online
                let next = await assistant.handle(followUp)
                if !online {
                    XCTAssertEqual(next.route, .offlineLive)
                    XCTAssertEqual(service.requests.count, 1)
                    service.online = true
                    _ = await assistant.networkCameBack()
                }
                XCTAssertEqual(service.requests.count, 2)
                let query = service.requests.last ?? ""
                let words = Set(Text.words(query))
                XCTAssertTrue(words.isSubset(of: allowed), "Unapproved search terms: \(query)")
                XCTAssertTrue(words.isSuperset(of: ["weather", "pune", "tomorrow"]), "Lost public context: \(query)")
            }
        }
    }
}
