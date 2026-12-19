import XCTest
@testable import OneVoiceCore

final class TranscriptionDeadlineTests: XCTestCase {
    @MainActor func testExpiredSpeechCannotFinishOrDisturbRetry() async {
        let deadline = TranscriptionDeadline()
        let expired = expectation(description: "release capture without waiting for recognizer")
        let stuck = UUID(), next = UUID()
        deadline.start(stuck, timeout: .milliseconds(10)) { expired.fulfill() }
        await fulfillment(of: [expired], timeout: 1)
        deadline.start(next) { XCTFail("stale timer") }
        XCTAssertFalse(deadline.finish(stuck))
        XCTAssertTrue(deadline.finish(next))
        XCTAssertFalse(deadline.finish(next))
    }

    @MainActor func testCancelledOrFinishedSpeechCannotFireTheTimer() async {
        let deadline = TranscriptionDeadline()
        let first = UUID(), second = UUID()
        deadline.start(first, timeout: .milliseconds(10)) { XCTFail("cancelled timer") }
        deadline.cancel()
        XCTAssertFalse(deadline.finish(first))
        deadline.start(second, timeout: .milliseconds(10)) { XCTFail("finished timer") }
        XCTAssertTrue(deadline.finish(second))
        try? await Task.sleep(for: .milliseconds(40))
    }
}
