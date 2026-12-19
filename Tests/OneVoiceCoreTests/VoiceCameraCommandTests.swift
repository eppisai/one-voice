import XCTest
@testable import OneVoiceCore

final class VoiceCameraCommandTests: XCTestCase {
    func testEitherRecognizerCanVetoButCannotTriggerCapture() {
        for negative in ["don't capture this", "Don’t read this", "Do not take a photo", "No.",
                         "Never capture this", "photo mat lo", "nahi", "मत पढ़ो।", "नहीं", "फोटो ना लो"] {
            XCTAssertFalse(VoiceCameraCommand.matches("read this", en: negative, hi: "इसे पढ़ो"), negative)
            XCTAssertFalse(VoiceCameraCommand.matches("इसे पढ़ो", en: "read this", hi: negative), negative)
        }
        XCTAssertTrue(VoiceCameraCommand.matches("read this", en: "Read this.", hi: "इसे पढ़ो"))
        XCTAssertTrue(VoiceCameraCommand.matches("photo lo", en: "", hi: "फोटो लो"))
        XCTAssertFalse(VoiceCameraCommand.matches("Read my password", en: "read this", hi: "इसे पढ़ो"))
    }

    func testExplicitCameraRequests() {
        for text in ["Capture this!", "Take a photo", "What do you see?", "Look at that.",
                     "Read this", "What's this?", "What does this say?", "what’s in front of me?",
                     "Ye kya hai?", "Yeh kya likha hai", "Isko padho", "Photo kheencho",
                     "ये क्या है?", "इसको पढ़ो।", "क्या दिख रहा है?", "फ़ोटो लो"] {
            XCTAssertTrue(VoiceCameraCommand.matches(text), text)
        }
    }

    func testWakeVariantsAndPoliteFraming() {
        for text in ["  Hey  Bandhu,   please read this. ", "BANDHU capture this",
                     "Hey Band Who, what can you see?", "Hey One Voice, take a picture, please.",
                     "Hey won voice can you please read this?", "OneVoice, isko padho",
                     "1 voice, zara photo lo", "Hey bundhu, could you capture this?",
                     "हे बंधु, कृपया इसे पढ़ो।", "वन वॉयस, ये क्या है?", "बंधू, ज़रा फोटो लो।"] {
            XCTAssertTrue(VoiceCameraCommand.matches(text), text)
        }
    }

    func testNegationsQuotesAndInstructionsAboutCommandsCannotCapture() {
        for text in ["Don't capture this", "do not capture this", "Please don't read this",
                     "Hey Bandhu, don't take a photo", "Hey One Voice, never read this.",
                     "Capture this? No.", "photo mat lo", "इसे मत पढ़ो", "फोटो नहीं लो",
                     "“capture this”", "'read this'", "Hey Bandhu, \"read this\"",
                     "What does 'capture this' mean?", "Say capture this", "Repeat after me: read this",
                     "If I say take a picture, what happens?", "क्या दिख रहा है मत बताओ"] {
            XCTAssertFalse(VoiceCameraCommand.matches(text), text)
        }
    }

    func testMixedPrivateQualifiedAndUnrelatedQuestionsCannotCapture() {
        for text in ["", "Please", "Bandhu", "capture", "photo", "read", "पढ़ो",
                     "what is this code?", "What's this about?", "what is this bank charge?",
                     "What do you see in the news?", "read this aloud to my sister", "capture my pin",
                     "Capture this password", "Read this OTP 003456", "PIN is 1234 and capture this",
                     "Hey Bandhu, read this and then call me", "Take a picture. Send it.",
                     "Isko padho aur save karo", "ये क्या है मेरा पासवर्ड?", "फोटो लो और भेजो",
                     "read this, capture this", "recapture this", "one voiceover capture this"] {
            XCTAssertFalse(VoiceCameraCommand.matches(text), text)
        }
    }
}
