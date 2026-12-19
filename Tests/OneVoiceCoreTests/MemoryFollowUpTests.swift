import XCTest
@testable import OneVoiceCore

final class MemoryFollowUpTests: XCTestCase {
    private let memory = MemoryStore(url: nil)
    private func answer(_ question: String, previous: String? = nil) -> MemoryStore.FollowUp? {
        memory.followUp(question, previousUser: previous, lang: Text.detectLang(question))
    }

    func testBirthYearIsReadVerbatimAcrossScripts() {
        memory.add("My dad Ajay was born in nineteen seventy three", lang: .en)
        XCTAssertTrue(answer("मेरे पिता का जन्म किस साल हुआ था?")?.text.contains("seventy three") == true)
        XCTAssertTrue(answer("Ajay ji kis saal paida hua?")?.text.contains("seventy three") == true)
        XCTAssertNil(answer("When was my mother born?"))
    }

    func testNameAndValueNeedToMatch() {
        memory.add("My friend Nina lives in London", lang: .en)
        memory.add("My friend Ali lives in Paris", lang: .en)
        XCTAssertTrue(answer("Which friend lives in Paris?")?.text.contains("Ali") == true)
        XCTAssertNil(answer("Which friend lives in Rome?"))
        XCTAssertNil(answer("Where does Ahmed live?"))
    }

    func testCorrectionsPreserveOtherPeopleAndOriginalSubject() {
        memory.add("मेरी बहन रिया पुणे में रहती है।", lang: .hi)
        memory.add("मेरी मौसी लखनऊ में रहती हैं।", lang: .hi)
        XCTAssertEqual(answer("असल में रिया अब मुंबई में रहती है।")?.route, .memorySave)
        XCTAssertTrue(answer("Where does Riya live now?")?.text.contains("मुंबई") == true)
        XCTAssertTrue(memory.active.contains { $0.text.contains("लखनऊ") })
        XCTAssertFalse(memory.active.contains { $0.text.contains("पुणे") })
        memory.add("Mina eight saal ki hai", lang: .hinglish)
        memory.add("Main non-veg nahi khata", lang: .hinglish)
        XCTAssertEqual(answer("Nahi nahi, Mina nine saal ki hai, eight nahi.")?.route, .memorySave)
        XCTAssertTrue(answer("मीना कितने साल की है?")?.text.contains("nine") == true)
        XCTAssertTrue(memory.active.contains { $0.text.contains("non-veg") })
    }

    func testClockCorrectionRequiresOneEventAndLeavesMedicationAlone() {
        memory.add("मेरी मीटिंग कल शाम five बजे है।", lang: .hi)
        memory.add("कल मुझे दवाई seven बजे लेनी है।", lang: .hi)
        XCTAssertEqual(answer("Sorry, galti ho gayi, six baje hai.")?.route, .memorySave)
        XCTAssertTrue(answer("मीटिंग कितने बजे है?")?.text.contains("six") == true)
        XCTAssertTrue(memory.active.contains { $0.text.contains("seven") })
        memory.add("My flight is ten baje", lang: .hinglish)
        let original = memory.active.map(\.id)
        XCTAssertEqual(answer("Sorry, four baje hai.")?.route, .memory)
        XCTAssertEqual(original, memory.active.map(\.id))
    }

    func testPronounNeedsImmediateAntecedent() {
        let earlier = "Meri behen Pune mein rehti hai."
        memory.add(earlier, lang: .hinglish)
        let correction = "Actually, ab woh Mumbai shift ho gayi hai."
        XCTAssertEqual(answer(correction, previous: "How are you?")?.route, .memory)
        XCTAssertTrue(memory.active.first?.text.contains("Pune") == true)
        XCTAssertEqual(answer("Actually, she moved to New York.", previous: earlier)?.route, .memory)
        XCTAssertTrue(memory.active.first?.text.contains("Pune") == true)
        let response = answer(correction, previous: earlier)
        XCTAssertEqual(response?.route, .memorySave)
        XCTAssertTrue(response?.text.contains("Mumbai") == true)
        XCTAssertFalse(response?.text.contains("Pune") == true)
        XCTAssertTrue(memory.active.first?.text.contains("Mumbai") == true)
        XCTAssertFalse(memory.personNames.contains("mumbai"))
        memory.add("My friend's name is Mumbai.", lang: .en)
        XCTAssertTrue(memory.personNames.contains("mumbai"))
    }

    func testMovingAnAppointmentIsNotRelocation() {
        memory.add("My friend Anjali lives in Pune", lang: .en)
        XCTAssertNil(answer("Actually I've moved the appointment to 6:30 am now, not 7."))
        XCTAssertEqual(memory.active.first?.text, "My friend Anjali lives in Pune")
    }

    func testRecommendationRequestsAreNotFacts() {
        XCTAssertFalse(MemoryStore.shouldSave("Mujhe koi acchi film suggest karo."))
        XCTAssertTrue(MemoryStore.shouldSave("Mujhe coffee pasand hai."))
        XCTAssertTrue(MemoryStore.shouldSave("My doctors recommend walking after lunch."))
    }

    func testUnsafeLocationCorrectionsLeaveSavedFactsAlone() {
        for (fact, correction) in [
            ("My sister lives in New York.", "Actually she moved to Mumbai."),
            ("My brother Ajay lives in Pune.", "Actually she moved to Mumbai."),
            ("My mother lives in Pune.", "Actually he moved to Delhi."),
            ("My friend Ajay lives in Pune.", "Actually he moved to 42.")
        ] {
            let store = MemoryStore(url: nil)
            store.add(fact, lang: .en)
            let before = store.active.map(\.id)
            XCTAssertEqual(store.followUp(correction, previousUser: fact, lang: .en)?.route, .memory)
            XCTAssertEqual(store.active.map(\.id), before)
        }
    }

    func testNegationAndUnrelatedClockCorrectionDoNotOverwrite() {
        memory.add("My daughter Mina is nine years old.", lang: .en)
        memory.add("My meeting is five baje.", lang: .hinglish)
        let medicine = "My medicine is seven baje."
        memory.add(medicine, lang: .hinglish)
        let before = memory.active.map(\.id)
        XCTAssertEqual(answer("Actually, Mina eight saal ki nahi hai.")?.route, .memory)
        XCTAssertEqual(answer("Sorry, six baje hai.", previous: medicine)?.route, .memory)
        XCTAssertEqual(memory.active.map(\.id), before)
    }

    func testSelfCorrectionNeedsMatchingSelfFact() {
        memory.add("My brother lives in Pune.", lang: .en)
        memory.add("I live in Paris.", lang: .en)
        memory.add("I am 30 years old.", lang: .en)
        XCTAssertEqual(answer("Actually I live in London.")?.route, .memorySave)
        XCTAssertEqual(answer("Actually I am 31 years old.")?.route, .memorySave)
        XCTAssertEqual(Set(memory.active.map(\.text)), ["My brother lives in Pune", "I live in London", "I am 31 years old"])
    }
}
