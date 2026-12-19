import XCTest
@testable import OneVoiceCore

final class CredentialBoundaryTests: XCTestCase {
    func testASeparatorWithinAPasswordIsMaskedWithItsSuffix() throws {
        for token in ["Daisy!71", "Fox?89", "Rain,48", "Iris;23", "Canoe!!9"] {
            let redactor = SecretRedactor(policy: Policy())
            let result = redactor.process("Our WiFi password is \(token).")
            XCTAssertEqual(try XCTUnwrap(result.secrets.first?.value), token)
            XCTAssertEqual(result.masked, "Our WiFi password is " + String(repeating: "•", count: token.count) + ".")
        }
    }

    func testPasswordDoesNotAbsorbTheNextRequest() {
        let result = SecretRedactor(policy: Policy()).process("Mera password Fox!26 hai, aur Pune ka weather batao.")
        XCTAssertEqual(result.secrets.first?.value, "Fox!26")
        XCTAssertTrue(result.masked.contains("weather"))
        XCTAssertFalse(result.masked.contains("26"))
    }

    func testExplicitPostalQualifierDoesNotHideOtherSecretWords() {
        XCTAssertNil(SecretRedactor.keyword(in: "डाक पिन कोड 400001"))
        XCTAssertEqual(SecretRedactor.keyword(in: "डाक पिन कोड 400001 और मेरा पिन 4567"), "PIN")
        XCTAssertEqual(SecretRedactor.keyword(in: "मेरा पिन कोड 1234"), "PIN")
    }

    func testSpokenLockerCodeKeepsFirstDigitEvenBesideAnotherRequest() {
        for question in ["सोने का भाव बताओ और मेरे लॉकर का कोड दो तीन आठ एक याद रखो।",
                         "Mera locker ka code do teen aath ek hai.", "गेट का कोड २३८१ है।"] {
            let red = SecretRedactor(policy: Policy()).process(question)
            XCTAssertEqual(red.secrets.first?.value, "2381")
            XCTAssertFalse(red.masked.contains("दो"))
            XCTAssertFalse(red.masked.contains("2381"))
        }
        XCTAssertNil(SecretRedactor.keyword(in: "What HTTP status code means unavailable?"))
    }
}
