import XCTest
@testable import OneVoiceCore

final class ConversationTests: XCTestCase {
    func testFifteenSuccessiveTurnsWaitForEndOfAudio() {
        for turn in 0..<15 {
            let t = Double(turn * 20)
            var timer = ConversationTiming(now: t)
            XCTAssertEqual(timer.recording(now: t + 2), .listen)
            timer.heardSpeech(now: t + 3)
            timer.heardSpeech(now: t + 4)
            XCTAssertEqual(timer.recording(now: t + 5), .listen)
            XCTAssertEqual(timer.recording(now: t + 5.7), .submit)
            XCTAssertFalse(timer.readyToListen(now: t + 6, speaking: false))
            XCTAssertFalse(timer.readyToListen(now: t + 6.5, speaking: false))
            XCTAssertFalse(timer.readyToListen(now: t + 8, speaking: true))
            XCTAssertFalse(timer.readyToListen(now: t + 9, speaking: false))
            XCTAssertTrue(timer.readyToListen(now: t + 9.7, speaking: false))
        }
    }

    func testNoSpeechTimesOutAndActiveUtterancesCanExceedFifteenSeconds() {
        var timer = ConversationTiming(now: 40)
        XCTAssertEqual(timer.recording(now: 49), .end)
        timer.heardSpeech(now: 60)
        XCTAssertEqual(timer.recording(now: 61), .listen)
        timer.heardSpeech(now: 84.9)
        XCTAssertEqual(timer.recording(now: 85), .submit)
    }

    func testStopCommandIsAWholeUtterance() {
        for cmd in ["Stop listening!", "बस करो।", "End conversation.", "Bas karo"] {
            XCTAssertTrue(ConversationTiming.isStop(cmd))
        }
        XCTAssertFalse(ConversationTiming.isStop("Where is the next bus stop?"))
    }

    func testOversizedQuestionIsRejectedWithoutClipping() {
        var policy = Policy()
        policy.maxQueryChars = 45
        let q = QueryBuilder.build(from: "How should I plan the trip from the office to the nearest city centre?",
                                   lang: .en, needsSearch: true, policy: policy)
        XCTAssertTrue(q.query.hasSuffix("city centre?"))
        XCTAssertEqual(OutboundGate.check(q, vaultValues: [], memoryValues: [], secretWindowOpen: false,
                                         turnUsedPrivateContext: false, policy: policy), .block(rule: "G6", why: "too long"))
    }
}
