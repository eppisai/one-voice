import Foundation

/// The spoken copy of a Hinglish reply. The Hindi voice (Lekha, hi-IN) garbles Hindi written in Latin letters
/// ("hai" → "high", "is phone par" → "is phone pod"): 36% character error in the T10 test, against 6% from a
/// Devanagari copy. This swaps the Hindi words of a Latin-letter reply for Devanagari, from a fixed dictionary.
/// No letter-by-letter guessing: a word not in the dictionary stays as it is, so English words, names and
/// brands are still read as English. Punctuation, digits and spacing are kept. The screen keeps the Latin text.
public enum HinglishSpeech {
    /// The reply with its known Hindi words in Devanagari, ready for the hi-IN voice.
    public static func spoken(_ text: String) -> String {
        let toks = tokens(text)
        let words = toks.filter(\.isWord).map { $0.text.lowercased() }
        var out = ""
        var wi = 0
        for t in toks {
            guard t.isWord else { out += t.text; continue }
            let prev = wi > 0 ? words[wi - 1] : nil
            let next = wi + 1 < words.count ? words[wi + 1] : nil
            out += convert(words[wi], prev: prev, next: next) ?? t.text
            wi += 1
        }
        return out
    }

    /// True when the text is Hindi in Latin letters (Hinglish): no Devanagari, and at least two words that are
    /// Hindi and never English ("hai", "nahi", "mein"), or one in a short text ("Theek hai"). English with the
    /// odd "is", "main" or "do" stays English.
    public static func isLatinHinglish(_ text: String) -> Bool {
        if text.unicodeScalars.contains(where: { (0x0900...0x097F).contains($0.value) }) { return false }
        let w = tokens(text).filter(\.isWord).map { $0.text.lowercased() }
        guard !w.isEmpty else { return false }
        let hits = w.filter { dict[$0] != nil && !weak.contains($0) }.count
        return hits >= 2 || (hits >= 1 && w.count <= 4)
    }

    // MARK: Rules for words that read two ways

    static func convert(_ k: String, prev: String?, next: String?) -> String? {
        switch k {
        case "ki":      // कि "that" before a clause ("yaad rakh liya ki aap..."); की otherwise ("saal ki hai")
            return next.map { clauseStarts.contains($0) } == true ? "कि" : "की"
        case "saath":   // साठ "sixty" before an amount ("saath hazaar"); साथ "with" otherwise
            return next.map { amounts.contains($0) } == true ? "साठ" : "साथ"
        case "use":     // English "use" before a verb ("apps use kijiye"); उसे otherwise ("use hata diya")
            if let n = next, ["kar", "kij", "kiy", "kare", "karo"].contains(where: { n.hasPrefix($0) }) { return nil }
            return "उसे"
        case "hi":      // ही after a word ("phone par hi rakha"); a greeting at the start stays English
            return prev == nil ? nil : "ही"
        default:
            return dict[k]
        }
    }

    static let clauseStarts: Set<String> = ["aap", "main", "mai", "woh", "wo", "vo", "yeh", "ye", "hum", "tum", "ve",
        "mujhe", "aapko", "aapne", "maine", "agar", "abhi", "kal", "aaj", "isse", "usse", "unhone", "koi", "kuch"]
    static let amounts: Set<String> = ["hazaar", "hazar", "hajar", "lakh", "crore", "karod", "sau", "rupaye", "rupay",
        "rupees", "rs", "percent", "pratishat", "saal", "minute", "ghante", "din", "kilo", "gram", "degree"]

    /// Dictionary words that are also common English words (or names, or a letter): converted inside a Hinglish
    /// reply, but never counted as proof that a text is Hinglish.
    static let weak: Set<String> = ["is", "us", "do", "main", "par", "pe", "na", "ye", "hum", "kam", "din", "beta",
        "papa", "maa", "sona", "hi", "use", "mat", "jab", "tab", "de", "di", "le", "lo", "teen", "chai", "kal", "das",
        "bas", "ho", "aa", "ji", "jo", "sau", "sab", "saath", "ghar", "naam", "bhai", "acha", "accha", "mil", "char",
        "sham", "bees", "tees", "mile", "ache", "fir", "hue", "karen", "jana", "dena", "lena", "li", "dun", "der",
        "band", "chal", "aise", "pura", "puri", "saari"]

    // MARK: Dictionary

    /// "latin,variant:देवनागरी" entries. Keep spellings the way LLMs and people write Hinglish.
    static let source = """
    hai:है hain,hein:हैं tha:था thi:थी ho:हो hoon,hun,hu:हूँ hoga:होगा hogi:होगी honge:होंगे hota:होता hoti:होती
    hote:होते hona:होना hua:हुआ hui:हुई hue:हुए hoke:होके hokar:होकर
    mein:में ka:का ke:के ko:को ne:ने se:से par:पर pe:पे tak:तक liye:लिए wala,waala,vala:वाला wali,waali,vali:वाली
    wale,waale,vale:वाले aur:और ya:या bhi:भी toh:तो nahi,nahin,nhi:नहीं na:ना mat:मत haan:हाँ ji:जी
    agar:अगर lekin:लेकिन magar:मगर kyunki,kyuki,kyonki:क्योंकि isliye:इसलिए jab:जब tab:तब jo:जो jaise:जैसे
    aap:आप aapka:आपका aapki:आपकी aapke:आपके aapko:आपको aapne:आपने aapse:आपसे
    main:मैं mera:मेरा meri:मेरी mere:मेरे mujhe:मुझे mujhse:मुझसे maine:मैंने
    hum:हम humara,hamara:हमारा humari,hamari:हमारी humare,hamare:हमारे humein,hamein,hume,hame:हमें humne,hamne:हमने
    tum:तुम tumhara:तुम्हारा tumhari:तुम्हारी tumhe,tumhein:तुम्हें
    yeh:यह ye:ये woh,wo,vo:वो is:इस us:उस iska:इसका iski:इसकी iske:इसके uska:उसका uski:उसकी uske:उसके
    inka:इनका inki:इनकी inke:इनके unka:उनका unki:उनकी unke:उनके unhe,unhein:उन्हें inhe,inhein:इन्हें unhone:उन्होंने
    ise:इसे isse:इससे usse:उससे ismein,isme:इसमें usmein,usme:उसमें
    kya:क्या kaun:कौन kaunsa:कौनसा kaunsi:कौनसी kab:कब kahan,kahaan:कहाँ kaise:कैसे kaisa:कैसा kaisi:कैसी
    kitna:कितना kitni:कितनी kitne:कितने kyun,kyon:क्यों kis:किस kisi:किसी kise:किसे kisko:किसको koi:कोई kuch:कुछ
    sab:सब sabhi:सभी sabse:सबसे har:हर
    abhi:अभी aaj:आज kal:कल parso:परसों kabhi:कभी hamesha:हमेशा pehle,pahle:पहले baad:बाद phir,fir:फिर
    wapas,vapas:वापस jaldi:जल्दी der:देर thodi:थोड़ी thoda:थोड़ा thode:थोड़े bahut:बहुत zyada,jyada:ज़्यादा kam:कम
    sirf:सिर्फ़ bas:बस bilkul:बिल्कुल zaroor,jarur:ज़रूर shayad:शायद pakka:पक्का sach:सच sahi:सही galat:ग़लत
    theek,thik:ठीक accha,acha,achha:अच्छा acchi,achi,achhi:अच्छी acche,ache,achhe:अच्छे
    yahan,yahaan:यहाँ wahan,wahaan,vahan:वहाँ andar:अंदर bahar:बाहर upar:ऊपर neeche:नीचे saath:साथ bina:बिना
    taraf:तरफ़ paas:पास baare:बारे
    kar:कर karo:करो karna:करना karne:करने karke:करके kiya:किया kiye:किए ki:की karta:करता karti:करती karte:करते
    karein,karen:करें kariye:करिए kijiye,kijie:कीजिए karunga:करूँगा karungi:करूँगी karenge:करेंगे karun:करूँ
    karegi:करेगी karega:करेगा
    le:ले lo:लो liya:लिया li:ली lena:लेना leni:लेनी lene:लेने lijiye:लीजिए lunga:लूँगा lungi:लूँगी
    de:दे do:दो diya:दिया di:दी dena:देना deni:देनी dene:देने dijiye:दीजिए doon,dun:दूँ dunga:दूँगा dungi:दूँगी
    ja:जा jaa:जा jana,jaana:जाना jaata,jata:जाता jaati,jati:जाती jaate,jate:जाते jaiye:जाइए jaun:जाऊँ
    jayega,jaayega,jaega:जाएगा jayegi,jaayegi,jaegi:जाएगी jayenge,jaenge:जाएँगे gaya:गया gayi,gai:गई gaye:गए
    aa:आ aana:आना aata:आता aati:आती aate:आते aane:आने aaya:आया aayi,aai:आई aaye:आए aayega:आएगा aayegi:आएगी
    raha:रहा rahi:रही rahe:रहे rahega:रहेगा rahegi:रहेगी rahenge:रहेंगे rahungi:रहूँगी rahunga:रहूँगा rehta:रहता
    rehti:रहती rehte:रहते
    sakta:सकता sakti:सकती sakte:सकते
    rakh:रख rakha:रखा rakhi:रखी rakhe:रखे rakhna:रखना rakho:रखो rakhti:रखती rakhta:रखता rakhungi:रखूँगी rakhunga:रखूँगा
    bata:बता batao:बताओ bataiye:बताइए bataya:बताया batayi:बताई bataye:बताए batati:बताती batata:बताता
    bataun,bataoon:बताऊँ bataungi:बताऊँगी bataunga:बताऊँगा batana:बताना
    dekh:देख dekho:देखो dekhiye:देखिए dekha:देखा dekhi:देखी dekhti:देखती dekhta:देखता dekhna:देखना dekhkar:देखकर
    poocha,pucha:पूछा poochiye,puchiye:पूछिए poocho,pucho:पूछो poochna:पूछना
    bol:बोल bolo:बोलो boliye:बोलिए bola:बोला boli:बोली kaha:कहा kahiye:कहिए kehna:कहना
    suno:सुनो suniye:सुनिए suna:सुना
    bhej:भेज bheja:भेजा bhejo:भेजो bhejti:भेजती bhejta:भेजता bhejun:भेजूँ bhejungi:भेजूँगी bhejunga:भेजूँगा
    bhool,bhul:भूल bhoola:भूला bhooli:भूली
    mil:मिल mila:मिला mili:मिली mile:मिले milega:मिलेगा milegi:मिलेगी
    laga:लगा lagi:लगी lage:लगे lagta:लगता lagti:लगती lagega:लगेगा lagegi:लगेगी lagaungi:लगाऊँगी lagaunga:लगाऊँगा
    chahiye:चाहिए chahte:चाहते chahti:चाहती chahta:चाहता
    chala:चला chali:चली chale:चले hata:हटा hatao:हटाओ dikha:दिखा dikhao:दिखाओ dabaiye:दबाइए maliye:मलिए
    padh:पढ़ padha:पढ़ा padhi:पढ़ी paati:पाती paata:पाता paayi,payi:पाई paaya:पाया likha:लिखा likhe:लिखे likhi:लिखी
    socha:सोचा soch:सोच khao:खाओ khana,khaana:खाना khane,khaane:खाने khaate,khate:खाते khaati:खाती
    banaye,banae:बनाए banaya:बनाया banayi:बनाई
    pata:पता yaad:याद baat:बात kaam:काम ghar:घर naam:नाम umar,umr:उम्र din:दिन raat:रात subah,subha:सुबह
    shaam,sham:शाम dopahar:दोपहर saal:साल mahina:महीना mahine:महीने hafta:हफ़्ता hafte:हफ़्ते ghanta:घंटा ghante:घंटे
    baje:बजे samay:समय waqt:वक़्त
    mausam:मौसम barish,baarish:बारिश dhoop:धूप garmi:गर्मी thand:ठंड sardi:सर्दी hawa:हवा badal:बादल
    halki:हल्की halka:हल्का tez:तेज़ garam:गरम thanda:ठंडा
    khabar:ख़बर khabrein:ख़बरें daam:दाम keemat,kimat:क़ीमत bhaav,bhav:भाव sona:सोना sone:सोने chandi:चाँदी
    paisa:पैसा paise:पैसे rupaye,rupaiye,rupay:रुपये hazaar,hazar:हज़ार lakh:लाख karod:करोड़
    dawai,dawa,davai:दवाई aankh:आँख aankhein:आँखें dard:दर्द bukhar:बुख़ार
    beti:बेटी beta:बेटा behen,bahen,behan:बहन bhai:भाई maa:माँ papa:पापा pati:पति patni:पत्नी dost:दोस्त bachche,bacche:बच्चे
    sheher,shahar:शहर gaon:गाँव desh:देश duniya:दुनिया cheez:चीज़ sawaal,sawal:सवाल jawab:जवाब madad:मदद
    bada:बड़ा badi:बड़ी bade:बड़े chhota:छोटा chhoti:छोटी naya:नया nayi:नई purana:पुराना
    khatam,khatm:ख़त्म andaaza,andaza:अंदाज़ा zikr:ज़िक्र dhyan,dhyaan:ध्यान apna:अपना apni:अपनी apne:अपने
    kahin:कहीं
    ek:एक do:दो teen:तीन chaar,char:चार paanch,panch:पाँच chhe,chhah,chah:छह saat:सात aath:आठ nau:नौ das:दस
    gyarah:ग्यारह barah,baarah:बारह terah:तेरह chaudah:चौदह pandrah:पंद्रह solah:सोलह satrah:सत्रह atharah:अठारह
    unnees:उन्नीस bees:बीस pachees,pachchees:पच्चीस chhabbis,chabbis:छब्बीस tees:तीस chaalis,chalis:चालीस
    iktaalis,iktalis:इकतालीस pachaas,pachas:पचास sattar:सत्तर assi:अस्सी nabbe:नब्बे sau:सौ dedh:डेढ़ dhai:ढाई
    saadhe,sadhe:साढ़े sawa:सवा paune:पौने
    saaf:साफ़ aas:आस band:बंद chhata:छाता matlab:मतलब yaani:यानी lagbhag:लगभग kareeb:क़रीब tapmaan:तापमान
    jaankari,jankari:जानकारी zaroorat,jarurat:ज़रूरत zaroori,zaruri,jaruri:ज़रूरी dikkat:दिक़्क़त pareshani:परेशानी
    samajh:समझ samjha:समझा samjhi:समझी chal:चल chalo:चलो chaliye:चलिए milta:मिलता milti:मिलती
    dhanyavaad,dhanyawad:धन्यवाद shukriya:शुक्रिया namaste:नमस्ते maaf:माफ़ khush:ख़ुश khushi:ख़ुशी
    aasaan,asaan:आसान mushkil:मुश्किल wajah:वजह tarah:तरह aise:ऐसे waise,vaise:वैसे itna:इतना itni:इतनी itne:इतने
    zara:ज़रा aage:आगे peeche:पीछे baaki,baki:बाक़ी poora,pura:पूरा poori,puri:पूरी saare:सारे saari:सारी
    """

    static let dict: [String: String] = {
        var d: [String: String] = [:]
        for entry in source.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            for k in parts[0].split(separator: ",") { d[String(k)] = String(parts[1]) }
        }
        return d
    }()

    // MARK: Tokens

    struct Token { let text: String; let isWord: Bool }

    /// Runs of ASCII letters are words; everything else (spaces, punctuation, digits, Devanagari) is kept as is.
    static func tokens(_ s: String) -> [Token] {
        var out: [Token] = []
        var cur = ""
        var inWord = false
        for ch in s {
            let letter = ch.isASCII && ch.isLetter
            if letter != inWord, !cur.isEmpty { out.append(Token(text: cur, isWord: inWord)); cur = "" }
            inWord = letter
            cur.append(ch)
        }
        if !cur.isEmpty { out.append(Token(text: cur, isWord: inWord)) }
        return out
    }
}
