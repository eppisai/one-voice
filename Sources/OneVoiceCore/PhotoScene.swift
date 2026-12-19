import Foundation

/// Only transient, local observations. The image and face geometry aren't sent
/// to a language model, serialized to memory or used as a search query.
public struct PhotoScene {
    let faces: Int
    let faceFraction: Double
    let labels: [String]
    let light: String
    let color: String
    public init(faces: Int, largestFace: Double, labels: [String], light: String, color: String) {
        self.faces = faces
        self.faceFraction = largestFace
        self.labels = Array(labels.prefix(3))
        self.light = light
        self.color = color
    }

    var portrait: Bool { faces == 1 && faceFraction >= 0.035 }

    func describe(_ lang: ReplyLang, withText: Bool) -> String {
        var lines = [String]()
        if portrait {
            let close = faceFraction >= 0.20
            lines.append(L.pick(lang, close ? "This looks like a close-up portrait." : "I see one person in a portrait.",
                                close ? "यह पास से ली गई पोर्ट्रेट फ़ोटो लगती है।" : "फ़ोटो में एक व्यक्ति दिख रहा है।",
                                close ? "Yeh close-up portrait lag raha hai." : "Photo mein ek person dikh raha hai."))
        } else if faces > 0 {
            lines.append(L.pick(lang, faces == 1 ? "I see one face in the scene." : "I can see \(faces) faces in this photo.",
                                faces == 1 ? "तस्वीर में एक चेहरा दिख रहा है।" : "तस्वीर में \(faces) चेहरे दिख रहे हैं।",
                                faces == 1 ? "Photo mein ek face dikh raha hai." : "Photo mein \(faces) faces dikh rahe hain."))
        }
        let clues = labels.prefix(2).joined(separator: lang == .hi ? " और " : " and ")
        if !clues.isEmpty {
            lines.append(L.pick(lang, "It looks like the photo includes \(clues).",
                                "इसमें \(clues) दिख रहा है।", "Isme \(clues) dikh raha hai."))
        }
        if !withText || lines.isEmpty {
            if light == "dark" || light == "dim" {
                lines.append(L.pick(lang, "The photo is dim. Try facing a light source.",
                                    "रोशनी कम है। रोशनी की ओर मुड़कर फिर कोशिश करें।", "Roshni kam hai. Light ki taraf face karein."))
            } else if !color.isEmpty {
                lines.append(L.pick(lang, "There’s a lot of \(color) in the image.", "तस्वीर में \(color) रंग ज़्यादा है।", "Photo mein \(color) prominent hai."))
            } else if light == "bright" {
                lines.append(L.pick(lang, "The image is brightly lit.", "फ़ोटो में तेज़ रोशनी है।", "Photo mein bright light hai."))
            }
        }
        if withText && lines.isEmpty {
            lines.append(L.pick(lang, "The clearest detail is the lettering.", "इस तस्वीर में लिखावट सबसे साफ़ दिख रही है।", "Photo mein text sabse clear hai."))
        }
        if !withText && portrait {
            lines.append(L.pick(lang, "For frame suggestions, tell me your face shape, like round, oval or square.",
                                "फ्रेम चुनने के लिए बताएं, चेहरा गोल, अंडाकार या चौकोर है?",
                                "Frame suggestions ke liye face shape batayein, round, oval ya square?"))
        } else if !withText && labels.isEmpty && faces == 0 && light != "dark" && light != "dim" {
            lines.append(L.pick(lang, "I can’t identify the subject clearly. Try a closer photo with it in the center.",
                                "चीज़ साफ़ नहीं दिख रही। थोड़ा पास जाकर उसे बीच में रखें।",
                                "Subject clear nahi hai. Thoda paas se center mein photo lein."))
        }
        return lines.joined(separator: " ")
    }
}
