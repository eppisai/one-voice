import XCTest
@testable import OneVoiceCore

/// Replays logged on-device transcript pairs (evals/asr/asr-script.json: en-IN + hi-IN dictation from real phone runs)
/// through ASRChooser. Every transcript must come out in Latin letters, and a PIN said in Hindi must still be vaulted as digits.
final class ASRReplayTests: XCTestCase {
    struct Row: Decodable { let id: String; let lang: String; let en: String; let enConf: Double?; let hi: String; let secret: String? }
    struct Doc: Decodable { let rows: [Row] }

    func rows() throws -> [Row] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("evals/asr/asr-script.json")
        return try JSONDecoder().decode(Doc.self, from: Data(contentsOf: url)).rows
    }

    func testEveryLoggedPickIsLatin() throws {
        let rows = try rows()
        XCTAssertEqual(rows.count, 54)
        for r in rows {
            let p = ASRChooser.pick(en: r.en, enConfidence: r.enConf, hi: r.hi)
            XCTAssertFalse(Text.hasDevanagari(p.text), "\(r.id): \(p.text)")
        }
    }

    /// Secrets that the chooser read correctly before romanisation are still vaulted with the same digits.
    func testLoggedSecretsStillVaultedAsDigits() throws {
        for r in try rows() where ["hi05", "en03", "E03", "E04", "G04"].contains(r.id) {
            let p = ASRChooser.pick(en: r.en, enConfidence: r.enConf, hi: r.hi)
            let red = SecretRedactor(policy: Policy()).process(p.text)
            XCTAssertEqual(red.secrets.first?.value, r.secret, "\(r.id): \(p.text)")
            XCTAssertFalse(red.masked.contains(r.secret ?? "-"), r.id)
        }
    }

    /// A PIN said in Hindi, picked from the Hindi dictation, is romanised and still reaches the vault as digits.
    func testHindiPINThroughChooserAndRedactor() {
        let cases: [(hi: String, en: String, value: String)] = [
            ("मेरा बैंक पिन चार आठ दो नौ है", "Mera bank pe charge do na hai", "4829"),
            ("मेरा पिन चार आठ दो नौ है", "", "4829"),
            ("मेरा पिन ४८२१ है", "Mera pe", "4821"),
            ("ओटीपी छह शून्य चार नौ एक सात है", "", "604917"),
            ("मेरा एटीएम पिन सेवन थ्री वन सिक्स है", "", "7316"),
            ("लॉकर का कोड चार आठ दो एक है", "", "4821"),
            ("मेरा पिन्चारात डो एक है", "", "4821"),
        ]
        for c in cases {
            let p = ASRChooser.pick(en: c.en, enConfidence: 0.2, hi: c.hi)
            XCTAssertFalse(Text.hasDevanagari(p.text), p.text)
            XCTAssertTrue(p.hindi, c.hi)
            let red = SecretRedactor(policy: Policy()).process(p.text)
            XCTAssertNotNil(red.keywordLabel, p.text)
            XCTAssertEqual(red.secrets.first?.value, c.value, "\(c.hi) → \(p.text)")
            XCTAssertFalse(red.masked.contains(c.value), red.masked)
        }
    }

    func testRomanizeCommonWords() {
        XCTAssertEqual(Romanize.latin("हाय"), "hi")
        XCTAssertEqual(Romanize.latin("अच्छा"), "accha")
        XCTAssertEqual(Romanize.latin("यू कुड हैव सर्च्ड ऑनलाइन"), "you could have searched online")
        XCTAssertEqual(Romanize.latin("मेरी बहन कहाँ रहती है"), "meri behen kahan rehti hai")
        XCTAssertEqual(Romanize.latin("मुझे एक छोटा सा चुटकुला सुनाओ"), "mujhe ek chhota sa chutkula sunao")
        XCTAssertEqual(Romanize.latin("ऑनलाइन चेक करो"), "online check karo")
        XCTAssertEqual(Romanize.latin("मोकोबारा बैग"), "Mokobara bag")
        // Letter-level fallback: final inherent "a" dropped, medial schwa dropped, nukta letters.
        XCTAssertEqual(Romanize.latin("समझना"), "samajhna")
        XCTAssertEqual(Romanize.latin("ज़रूर"), "zaroor")
        XCTAssertEqual(Romanize.latin("Already Latin 42"), "Already Latin 42")
    }

    /// Every Devanagari secret word keeps a Latin form the secret check recognises.
    func testRomanizedSecretWordsStillDetected() {
        for s in ["मेरा पिन 4821 है", "मेरा पासवर्ड नीला आसमान है", "ओटीपी 604917 है", "सीवीवी 345 है", "आधार 1234 5678 9012",
                  "खाता संख्या 12345678", "गुप्त कोड 4821", "तिजोरी का कोड 4821 है", "अलमारी का कोड 4821 है", "दरवाज़े का कोड 4821",
                  "ताले का कोड 4821", "गेट कोड 4821"] {
            XCTAssertNotNil(SecretRedactor.keyword(in: s), s)
            XCTAssertNotNil(SecretRedactor.keyword(in: Romanize.latin(s)), "\(s) → \(Romanize.latin(s))")
        }
    }

    /// The user's report: English speech must stay English.
    func testEnglishSpeechStaysLatinEnglish() {
        let p = ASRChooser.pick(en: "You could have searched online", enConfidence: 0.55, hi: "यू कुड हैव सर्च्ड ऑनलाइन")
        XCTAssertEqual(p.text, "You could have searched online")
        XCTAssertFalse(p.hindi)
        XCTAssertFalse(p.needsRetry)
    }
}
