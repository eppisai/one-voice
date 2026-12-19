import XCTest
@testable import OneVoiceCore

final class ASRChooserTests: XCTestCase {
    // Only the selected Hindi transcript and en-IN confidence were recorded.
    // Both English alternatives below are synthetic.
    private let observed = "मुक़ाबला बस आईएम 50 यू मुंबई एंड लेट में व्हाट्स ऐप"

    func testReportedEnglishRequestWithTransliteratedHindiCandidate() {
        for en in ["Compare Mokobara bags and let me know what's better.",
                   "Could you compare two travel bags for me?",
                   "What's the difference between these two bags?"] {
            let pick = ASRChooser.pick(en: en, enConfidence: 0.55, hi: observed)
            XCTAssertEqual(pick.text, en)
            XCTAssertFalse(pick.hindi)
            XCTAssertFalse(pick.needsRetry)
        }
    }

    func testUnclearRecognitionsRequestAnotherUtterance() {
        for en in ["bus am fifty you Mumbai let me", "what is", ""] {
            let pick = ASRChooser.pick(en: en, enConfidence: 0.55, hi: observed)
            XCTAssertTrue(pick.needsRetry, en)
        }
    }

    func testClearHindiAndHinglishRemainAvailable() {
        for hi in ["मुंबई में सबसे अच्छी बस कौन सी है?", "मेरी बहन पुणे में रहती है",
                   "आई फोन एंड सैमसंग में क्या अंतर है?", "ऑनलाइन चेक करो"] {
            let pick = ASRChooser.pick(en: "What is Mumbai bus", enConfidence: 0.55, hi: hi)
            XCTAssertTrue(pick.hindi, hi)
            XCTAssertFalse(pick.needsRetry, hi)
        }
        let spoken = "Delhi mein mausam kaisa hai"
        let latin = ASRChooser.pick(en: spoken, enConfidence: 0.82, hi: "दिल्ली में मौसम कैसा है")
        XCTAssertEqual(latin.text, spoken)
        XCTAssertFalse(latin.needsRetry)
    }

    func testSecretSignalsTakePriorityOverLanguage() {
        let hi = "आई एम यू पिन २३०९"
        let protected = ASRChooser.pick(en: "Can you check online?", enConfidence: 0.55, hi: hi)
        XCTAssertTrue(protected.hindi)
        XCTAssertFalse(protected.needsRetry)
        let en = "My bank PIN is 2409"
        let english = ASRChooser.pick(en: en, enConfidence: 0.55, hi: observed)
        XCTAssertEqual(english.text, en)
        XCTAssertFalse(english.needsRetry)
        XCTAssertTrue(VoiceCredentialGuard.needsClarification(selected: en, en: en, hi: hi))
    }
}
