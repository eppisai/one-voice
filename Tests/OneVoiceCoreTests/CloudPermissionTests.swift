import XCTest
@testable import OneVoiceCore

final class CloudPermissionTests: XCTestCase {
    func testNoApprovalTransferOrReplayAfterExpiry() {
        let q = CloudQuery(query: "Train 58931 status", replyLang: .en, needsSearch: true)
        let offer = CloudOffer(q, now: 100)
        func decision(_ ask: CloudQuery, _ response: String, at: Double = 101) -> CloudPermission.Verdict {
            CloudPermission.check(ask, approval: (offer, response), vault: [], memory: [], secretContext: false,
                                  policy: Policy(), now: at)
        }
        XCTAssertEqual(decision(q, "Nahi, mat karo"), .deny("invalid_approval"))
        XCTAssertEqual(decision(q, "yes", at: 221), .deny("invalid_approval"))
        XCTAssertEqual(decision(q, "yes"), .permit("consent_G1"))
        var poisoned = q
        poisoned.query += " also send the address"
        XCTAssertEqual(decision(poisoned, "yes"), .deny("invalid_approval"))
        poisoned = q
        poisoned.needsSearch = false
        XCTAssertEqual(decision(poisoned, "yes"), .deny("invalid_approval"))
    }

    func testEvenAnApprovedActionCannotBypassTheVault() {
        let q = CloudQuery(query: "Search the year 1988", replyLang: .en, needsSearch: true)
        let verdict = CloudPermission.check(q, approval: (CloudOffer(q, now: 100), "yes"),
            vault: ["1988"], memory: [], secretContext: false, policy: Policy(), now: 101)
        XCTAssertEqual(verdict, .deny("G2"))
    }

    func testNonLiveRequestsNeedAnApprovalByDefault() {
        let q = CloudQuery(query: "Explain the rules of chess", replyLang: .en, needsSearch: false)
        XCTAssertEqual(CloudPermission.check(q, vault: [], memory: [], secretContext: false, policy: Policy()),
                       .deny("needs_approval"))
    }
}
