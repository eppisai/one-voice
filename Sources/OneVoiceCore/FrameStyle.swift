import Foundation

/// A local try-on conversation. Only explicit choices survive until the next
/// relevant turn. No photos, measurements, raw utterances or saved facts.
public struct FrameStyle {
    private enum Shape: String {
        case round, oval, square, heart, long, diamond
        func suggestion(_ lang: ReplyLang) -> String {
            switch self {
            case .round: return L.pick(lang, "Try soft rectangular or gently upswept frames for contrast.", "हल्के आयताकार या किनारों से थोड़े उठे फ्रेम आज़माएँ।", "Soft rectangular ya halke upswept frames try karein.")
            case .oval: return L.pick(lang, "Try a softly squared frame or a classic wayfarer.", "हल्का चौकोर या वेफ़ेयरर फ्रेम आज़माएँ।", "Soft square ya classic wayfarer frame try karein.")
            case .square: return L.pick(lang, "Try oval or softly rounded frames to contrast with the jawline.", "अंडाकार या हल्के गोल फ्रेम आज़माएँ।", "Oval ya soft round frames try karein.")
            case .heart: return L.pick(lang, "Try a rounded frame with a light upper rim and a fuller lower edge.", "गोल फ्रेम आज़माएँ जिसका ऊपरी किनारा हल्का और निचला थोड़ा चौड़ा हो।", "Round frame try karein, upar halka rim aur neeche thoda fuller edge.")
            case .long: return L.pick(lang, "Try a deeper rectangular frame or a tall, rounded lens shape.", "ऊँचे आयताकार या गोल फ्रेम आज़माएँ।", "Thoda tall rectangular ya round frame try karein.")
            case .diamond: return L.pick(lang, "Try oval frames or a gentle cat-eye with lifted corners.", "अंडाकार या हल्के उठे कोनों वाला कैट-आई फ्रेम आज़माएँ।", "Oval ya soft cat-eye frame try karein.")
            }
        }
    }
    private struct Choices {
        var shape: Shape?
        var wide: Bool?
        var bold: Bool?
    }
    private var pending: Choices?
    public init() {}

    private static let eyewear = Set(Text.words("glasses spectacles spectacle specs spec eyeglasses eyewear sunglasses frames frame chashma chashme chasma chasme चश्मा चश्मे फ्रेम सनग्लासेस"))
    private static let facial = Set(Text.words("face faces jawline chehra chehre chehara चेहरा चेहरे फेस"))
    private static let excluded = Set(Text.words("prescription power number diopter eyesight medical vision pain painful headache blurry blurred injury dry infection doctor astigmatism progressive bifocal surgery reading lenses contacts medicine optometrist treatment protection protect strain distance hurt hurts sudden suddenly flashes swelling swollen order pay payment checkout deliver delivery book send cost price prices offer discount compare versus vs cheapest store camera photo scan see read smart display monitor screen laptop phone window picture water wine save remember forget password pin otp passport नज़र नजर नंबर दर्द दवा डॉक्टर कीमत ऑर्डर पैसे"))
    private static let shapes: [String: Shape] = [
        "round": .round, "gol": .round, "गोल": .round, "oval": .oval, "ओवल": .oval, "अंडाकार": .oval,
        "square": .square, "angular": .square, "चौकोर": .square, "chaurasa": .square, "स्क्वायर": .square,
        "heart": .heart, "हार्ट": .heart, "long": .long, "oblong": .long, "लंबा": .long, "lamba": .long,
        "diamond": .diamond, "डायमंड": .diamond
    ]
    private static let broad = Set(Text.words("wide wider broad large चौड़ा चौड़े bada chauda"))
    private static let narrow = Set(Text.words("narrow narrower small petite slim छोटा छोटे patla chhota"))
    private static let strong = Set(Text.words("bold statement chunky thick मोटा बोल्ड"))
    private static let subtle = Set(Text.words("subtle minimalist minimal understated thin light simple discreet हल्का हल्के पतला सादा"))
    private static let fillers = Set(Text.words("my i it's it is a an the looks like would prefer want something please actually more quite fairly very little bit on side and with but also shape shaped fit style size width face frames frame glasses look one know not sure don't unsure think maybe or nahi pata mujhe mera meri hai hain sa chahiye aur थोड़ा है मेरा मुझे चाहिए और नहीं पता आकार"))
    private static let choices = Set(shapes.keys).union(broad).union(narrow).union(strong).union(subtle)

    public mutating func answer(_ text: String, lang: ReplyLang) -> String? {
        let previous = pending
        pending = nil
        let words = Text.words(text.replacingOccurrences(of: "’", with: "'"))
        let tokens = Set(words)
        guard !words.isEmpty, tokens.isDisjoint(with: Self.excluded), !OutboundGate.namesSecret(text),
              !Assistant.looksLikeInstruction(text), !text.contains("•"), !text.contains(where: \.isNumber),
              !Text.matches(text, #"^\s*(?:please )?(?:buy|purchase|get me|shop for|find|search)\b"#) else { return nil }
        let face = !tokens.isDisjoint(with: Self.facial)
        let hasProduct = !tokens.isDisjoint(with: Self.eyewear)
        let style = Text.matches(text, #"\b(?:suit|suits|flatter|style|stylish|fit|look good|look best|recommend|should i (?:buy|get|choose|pick|purchase)|jachega|jachegi|kaisa|kaunsa)\b|जचेगा|कैसा|कौन सा|कैसे लगेंगे"#)
        let start = hasProduct && (face || style) && (!tokens.contains("spec") || face)
            && (!tokens.isDisjoint(with: Self.eyewear.subtracting(["frame", "frames"])) || face || tokens.contains("style") || tokens.contains("suit"))
        let uncertain = Text.matches(text, #"\b(?:not sure|don't know|unsure|maybe|i think|nahi pata)\b|नहीं पता"#)
        let follow = previous != nil && words.count <= 16 && tokens.subtracting(Self.facial).subtracting(Self.choices).isSubset(of: Self.fillers)
            && (!tokens.isDisjoint(with: Self.choices) || uncertain)
        guard start || follow else { return nil }
        var selection = follow ? previous ?? Choices() : Choices()
        let negated = !tokens.isDisjoint(with: ["not", "don't", "never", "no", "nahi", "नहीं"])
        let candidates = words.indices.compactMap { i -> Shape? in
            guard let shape = Self.shapes[words[i]] else { return nil }
            // "Round glasses" describes the product, not a person's face.
            let next = words.dropFirst(i + 1).drop(while: { $0 == "shaped" || $0 == "shape" }).first
            if let next, Self.eyewear.contains(next) { return nil }
            if let next, Self.facial.contains(next) { return shape }
            if follow && !hasProduct { return shape }
            let left = words.prefix(i).suffix(5)
            guard let subject = left.lastIndex(where: Self.facial.contains),
                  left[subject...].dropFirst().allSatisfy({ ["shape", "is", "looks", "a", "little", "bit", "quite", "very", "slightly", "ka", "थोड़ा"].contains($0) }) else { return nil }
            return shape
        }
        if !candidates.isEmpty {
            let ambiguous = Set(words.compactMap { Self.shapes[$0] }).count > 1
            selection.shape = !ambiguous && !uncertain && !negated ? candidates.first : nil
        }
        if !negated && !uncertain {
            let wide = !tokens.isDisjoint(with: Self.broad), small = !tokens.isDisjoint(with: Self.narrow)
            let bold = !tokens.isDisjoint(with: Self.strong), light = !tokens.isDisjoint(with: Self.subtle)
            if wide != small { selection.wide = wide }
            if bold != light { selection.bold = bold }
        }
        pending = selection
        var hints = [String]()
        if let shape = selection.shape { hints.append(shape.suggestion(lang)) }
        if let wide = selection.wide {
            hints.append(wide
                ? L.pick(lang, "Try a wide fit so the arms don't bow out.", "चौड़ा फिट लें ताकि डंडियाँ बाहर न मुड़ें।", "Wide fit try karein taaki sides bahar na mudein.")
                : L.pick(lang, "Try a narrow fit that stays put when you nod.", "छोटा फिट आज़माएँ जो सिर हिलाने पर न फिसले।", "Narrow fit try karein jo sir hilaane par na phisle."))
        }
        if let bold = selection.bold {
            hints.append(bold
                ? L.pick(lang, "For a bold look, try a dark acetate rim.", "बोल्ड लुक के लिए गहरा एसीटेट फ्रेम आज़माएँ।", "Bold look ke liye dark acetate rim try karein.")
                : L.pick(lang, "For a subtle look, try a thin metal rim.", "सादे लुक के लिए पतला मेटल फ्रेम आज़माएँ।", "Subtle look ke liye thin metal rim try karein."))
        }
        if selection.shape == nil && !uncertain {
            hints.append(L.pick(lang, "Which face shape is closest, round, oval, square, heart-shaped or long?", "आपके चेहरे का आकार कैसा है, गोल, अंडाकार, चौकोर, दिल जैसा या लंबा?", "Aapka face shape round, oval, square, heart jaisa ya long hai?"))
        } else if selection.bold == nil {
            hints.append(L.pick(lang, "Do you prefer a subtle or bold look?", "सादा या बोल्ड लुक पसंद है?", "Subtle ya bold look pasand hai?"))
        } else if selection.wide == nil {
            hints.append(L.pick(lang, "Do you usually need a narrow or wide fit?", "छोटा या चौड़ा फिट चाहिए?", "Narrow ya wide fit chahiye?"))
        }
        return hints.joined(separator: " ")
    }
}
