import XCTest
@testable import OneVoiceCore

final class GeneralRoutingTests: XCTestCase {
    func testUnambiguousActionSpecificConsent() {
        for refusal in ["Nahi, mat karo", "Yes but cancel", "जी नहीं", "Okay, don't send", "I'm not sure",
                        "I said yes yesterday", "No, do not search", "हाँ लेकिन मत भेजो", "Sunita ji", "search karo kya?"] {
            for action in [Text.ConfirmationAction.general, .send, .forget] {
                XCTAssertFalse(Text.isYes(refusal, for: action), refusal)
            }
        }
        for positive in ["Yes.", "Sure", "हाँ।", "Haan ji", "yes please", "Go ahead"] {
            XCTAssertTrue(Text.isYes(positive, for: .send), positive)
        }
        XCTAssertTrue(Text.isYes("Yes, forget it", for: .forget))
        XCTAssertFalse(Text.isYes("Yes, forget it", for: .send))
        XCTAssertFalse(Text.isYes("Yes, send it", for: .forget))
        XCTAssertTrue(Text.isYes("Yes, send it", for: .send))
        XCTAssertTrue(Text.isNo("No, okay"))
    }

    func testLoanComparisonUsesOnlyOneFixedRateAndTwoTerms() {
        XCTAssertTrue(Calculator.answer("At 8% on a loan, is total interest lower over 9 years or 4 years?", lang: .en)?.contains("4-year") == true)
        XCTAssertTrue(Calculator.answer("Loan 6.5 percent par 2 saal mein kam total byaaj ya 8 saal mein?", lang: .hinglish)?.contains("2 saal") == true)
        for question in [
            "Which loan has lower total interest at 8% over 2 years or at 4% over 5 years?",
            "Do I pay less total interest at 0% on a loan over 2 years or 5 years?",
            "Is total interest lower for a loan with fees over 3 years or 7 years at 4%?",
            "Do I pay lower monthly interest on a loan at 6% over 4 years or 9 years?",
            "Is total interest lower on 2 lakh loan at 6% over 4 years or 7 lakh over 9 years?",
            "What is my loan balance at 9% after 3 years?"
        ] {
            XCTAssertNil(Calculator.answer(question, lang: .en), question)
        }
    }

    func testStaticAndLiveSubjects() {
        for input in ["What is the atomic number of silver?", "At what temperature does mercury freeze?",
                      "How are you feeling this morning?", "How are you today?"] {
            XCTAssertFalse(Router.isLive(input), input)
        }
        for input in ["Silver prices today", "Flight status now", "How is the weather today?",
                      "Search online for the atomic number of gold", "How many international wickets did the bowler take?",
                      "कुल कितने अंतरराष्ट्रीय गोल हुए?"] {
            XCTAssertTrue(Router.isLive(input), input)
        }
        XCTAssertFalse(Router.isLive("How many international goals did my brother make?"))
        XCTAssertFalse(Router.isLive("How many international wickets did they take?"))
        XCTAssertEqual(Router.decide("How many international wickets did the bowler take?", online: false,
                                     budgetLeftINR: 1, policy: Policy()).kind, .offlineLive)
    }

    func testCountDaysInGregorianYear() {
        for (year, count) in [("1900", 365), ("2000", 366), ("2024", 366), ("2100", 365)] {
            XCTAssertTrue(Calculator.answer("How many days in the year \(year)?", lang: .en)?.contains("\(count)") == true)
        }
        XCTAssertTrue(Calculator.answer("Leap year mein kitne din hain?", lang: .hinglish)?.contains("366") == true)
        XCTAssertNil(Calculator.answer("How many days are left in this year?", lang: .en))
        XCTAssertNil(Calculator.answer("How many rainy days in a leap year?", lang: .en))
        XCTAssertNil(Calculator.answer("How many days in March of a leap year?", lang: .en))
    }

    func testContextAndArithmeticGuards() {
        XCTAssertTrue(Router.isPublicFollowUp("When was she born?", previousQuestion: "Who wrote this novel?"))
        XCTAssertFalse(Router.isPublicFollowUp("When was she born?", previousQuestion: "Who wrote my invitation?"))
        XCTAssertFalse(Router.isPublicFollowUp("What was her name?", previousQuestion: "Who is my aunt?"))
        XCTAssertNil(Calculator.answer("Give a discount of 10% or 20% off", lang: .en))
        XCTAssertNil(Calculator.answer("What is the total discount with 15% off then 10% tax?", lang: .en))
        XCTAssertNil(Calculator.answer("How many outfits can I wear with only 1 shirt and 4 pants?", lang: .en))
        XCTAssertNil(Calculator.answer("Check the temperature today at 6 pm", lang: .en))
    }

    func testCompoundingAndIndependentChoices() {
        XCTAssertTrue(Calculator.answer("25% off then 20% off. Total discount?", lang: .en)?.contains("40%") == true)
        XCTAssertTrue(Calculator.answer("10 percent off phir 15 percent off. Kul discount?", lang: .hinglish)?.contains("23.5%") == true)
        XCTAssertNil(Calculator.answer("10% off then 12% tax. Total?", lang: .en))
        XCTAssertTrue(Calculator.answer("I have 2 tops, 3 skirts and 5 hats. How many outfits?", lang: .en)?.contains("30") == true)
        XCTAssertTrue(Calculator.answer("Mere paas 4 shirts aur 6 pants hain. Kitne alag outfit?", lang: .hinglish)?.contains("24") == true)
        XCTAssertNil(Calculator.answer("How many outfits with 2 shirts and 5 tops?", lang: .en))
    }
}
