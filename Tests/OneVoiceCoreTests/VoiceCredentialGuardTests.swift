import XCTest
@testable import OneVoiceCore

final class VoiceCredentialGuardTests: XCTestCase {
    private func retry(_ en: String, _ hi: String = "") -> Bool {
        let pick = ASRChooser.pick(en: en, enConfidence: 0.9, hi: hi)
        return VoiceCredentialGuard.needsClarification(selected: pick.text, en: en, hi: hi)
    }

    func testDisagreeingLabelsDigitsAndPasswordsNeedClarification() {
        XCTAssertTrue(retry("My bank PIN is 2309", "मेरा पिन दो तीन शून्य आठ है"))
        XCTAssertTrue(retry("OTP is 102345", "कोड 102355"))
        XCTAssertTrue(retry("My PIN is 2309", "ओटीपी २३०९ है"))
        XCTAssertTrue(retry("My password is blue meadow", "My password is glue meadow"))
        XCTAssertTrue(VoiceCredentialGuard.needsClarification(selected: "The weather today", hi: "मेरा पिन २३०९ है"))
        XCTAssertTrue(VoiceCredentialGuard.needsClarification(selected: "मेरा पिन 2309 है",
                                                              en: "2309", hi: "मेरा पिन २३०८ है"))
    }

    func testMishearingsIncompleteAndReformattedNumbers() {
        for text in ["My bank pen is 301", "मेरा में तीन चार पांच है", "My OTP is", "My PIN is four",
                     "My OTP is 7:09", "My PIN starts with 28", "My PIN is 2200 or 2208",
                     "My PIN is 12…", "The first two digits of my PIN are 73",
                     "My password is tree, green meadow"] {
            XCTAssertTrue(retry(text), text)
        }
    }

    func testAgreementAndClearSingleReadsAreLengthIndependent() {
        XCTAssertFalse(retry("My PIN is two three zero nine", "मेरा पिन २३०९ है"))
        XCTAssertFalse(retry("OTP is 001927", "ओटीपी शून्य शून्य एक नौ दो सात है"))
        XCTAssertFalse(retry("My PIN is 305", "मेरा पिन ३०५ है"))
        XCTAssertFalse(retry("My OTP is 21098473"))
        XCTAssertFalse(retry("My PIN is 1235 and what is the weather in Chennai?"))
        XCTAssertFalse(retry("My PIN is 1235", "३५"))
    }

    func testRegularQuestionsAndPublicNumbersRemainAvailable() {
        for text in ["What is my PIN?", "How do I reset my password?", "What is a bank PIN?",
                     "What is the weather today?", "Will it rain at 7:30?", "The pen is red", "My pen costs 29 rupees",
                     "Check train number 12784", "My bus leaves at 8:30", "Our postal code is 560001",
                     "मेरे शहर का मौसम क्या है?", "I was born in 1996", "What is 54 times 12?"] {
            XCTAssertFalse(retry(text), text)
        }
        XCTAssertFalse(retry("Weather at 12:30?", "मौसम १२:४५ बजे"))
    }

    func testChangedValueCannotOverwriteTheVaultByVoice() {
        let vault = InMemoryVault()
        vault.save(label: "PIN", value: "1708")
        XCTAssertTrue(VoiceCredentialGuard.needsClarification(selected: "My PIN is 1709", vault: vault))
        XCTAssertFalse(VoiceCredentialGuard.needsClarification(selected: "My PIN is 1708", vault: vault))
        XCTAssertFalse(VoiceCredentialGuard.needsClarification(selected: "What is my PIN?", vault: vault))
        XCTAssertEqual(vault.value(label: "PIN"), "1708")
    }
}
