import Foundation

/// Turns a Devanagari transcript into Hinglish in Latin letters ("मेरा पिन चार आठ दो नौ है" → "mera PIN 4829 hai").
/// Every voice transcript leaves the recogniser step in Latin script, so the assistant, the secret check, memory and
/// the cloud all see one script. Common words come from a dictionary (English loanwords go back to English:
/// ऑनलाइन → online); other words are spelled letter by letter.
public enum Romanize {
    /// Devanagari word → Latin. Keys are nukta-free (see `key`).
    static let words: [String: String] = {
        var d = [String: String]()
        for pair in table.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            d[key(String(parts[0]))] = String(parts[1]).replacingOccurrences(of: "_", with: " ")
        }
        return d
    }()

    // "_" stands for a space in the Latin form.
    static let table = """
    है=hai हैं=hain हूँ=hoon हूं=hoon हो=ho था=tha थी=thi थे=the थीं=thi होगा=hoga होगी=hogi होता=hota होती=hoti होते=hote
    क्या=kya कौन=kaun कौनसा=kaunsa कौनसी=kaunsi कौनसे=kaunse कहाँ=kahan कहां=kahan कहा=kaha कब=kab क्यों=kyon क्यूँ=kyun क्यूं=kyun
    कैसे=kaise कैसा=kaisa कैसी=kaisi कितना=kitna कितने=kitne कितनी=kitni किसका=kiska किसकी=kiski किसे=kise किसको=kisko कोई=koi कुछ=kuch
    मैं=main में=mein मेरा=mera मेरी=meri मेरे=mere मुझे=mujhe मुझको=mujhko मैंने=maine हम=hum हमें=hamein हमारा=hamara हमारी=hamari
    आप=aap आपका=aapka आपकी=aapki आपके=aapke आपने=aapne आपको=aapko तुम=tum तुम्हारा=tumhara तुम्हारी=tumhari तुमने=tumne तू=tu
    वह=vah वो=vo यह=yah ये=ye उस=us इस=is उसका=uska उसकी=uski उसके=uske इसका=iska इसकी=iski इसके=iske इसे=ise उसे=use इसको=isko उसको=usko
    वे=ve उन्हें=unhein उनका=unka उनकी=unki उनके=unke यहाँ=yahan यहां=yahan वहाँ=vahan वहां=vahan
    का=ka की=ki के=ke को=ko से=se पर=par पे=pe तक=tak और=aur या=ya भी=bhi तो=to ही=hi लेकिन=lekin पर=par फिर=phir अगर=agar
    नहीं=nahi नही=nahi ना=na न=na मत=mat हाँ=haan हां=haan जी=ji ठीक=theek अच्छा=accha अच्छी=acchi अच्छे=acche बहुत=bahut ज़्यादा=zyada
    कम=kam सब=sab सबसे=sabse सारा=saara सारे=saare अभी=abhi अब=ab आज=aaj कल=kal परसों=parson सुबह=subah शाम=shaam रात=raat दिन=din
    समय=samay टाइम=time बजे=baje घंटे=ghante मिनट=minute हफ्ते=hafte महीने=mahine साल=saal जल्दी=jaldi देर=der
    करो=karo करना=karna करें=karein करके=karke कर=kar किया=kiya की=ki कीजिए=kijiye करिए=kariye करता=karta करती=karti करते=karte
    बताओ=batao बताइए=bataiye बताना=batana बता=bata बतायें=bataen बताएं=bataen दिखाओ=dikhao देखो=dekho देख=dekh देखा=dekha पढ़ो=padho पढ़=padh
    खोजो=khojo ढूंढो=dhoondho ढूँढो=dhoondho ढूंढ=dhoondh ढूँढ=dhoondh सुनाओ=sunao सुनो=suno बोलो=bolo लो=lo दो=do दे=de दीजिए=dijiye
    चाहिए=chahiye चाहता=chahta चाहती=chahti सकते=sakte सकता=sakta सकती=sakti सकें=saken पता=pata लगता=lagta लगती=lagti लगा=laga
    याद=yaad रखना=rakhna रखो=rakho रखें=rakhein दिलाना=dilana दिलाओ=dilao जाना=jaana जा=ja जाओ=jao आना=aana आओ=aao आया=aaya आई=aayi
    रहा=raha रही=rahi रहे=rahe रहता=rehta रहती=rehti रहते=rehte रहेगा=rahega रहेगी=rahegi गया=gaya गई=gayi गए=gaye लेना=lena लेनी=leni लेने=lene
    खाना=khana खाने=khane पीना=peena सोना=sona चलो=chalo चल=chal चलेगा=chalega मिलेगा=milega मिला=mila मिल=mil सोचो=socho समझ=samajh
    समझे=samjhe पा=pa पाओ=pao हुआ=hua हुई=hui हुए=hue बोल=bol कहो=kaho कहना=kehna भेजो=bhejo भेजना=bhejna खरीदना=kharidna खरीदूं=kharidoon
    नाम=naam घर=ghar माँ=maa मां=maa पापा=papa भाई=bhai बहन=behen बेटी=beti बेटा=beta पत्नी=patni पति=pati दोस्त=dost भैया=bhaiya दीदी=didi
    दादी=dadi नानी=nani दादा=dada चाचा=chacha लोग=log बच्चे=bacche आदमी=aadmi औरत=aurat
    मौसम=mausam बारिश=baarish गर्मी=garmi ठंड=thand पानी=paani दवाई=dawai दवा=dawa डॉक्टर=doctor अस्पताल=aspatal खाना=khana चाय=chai
    शहर=shahar देश=desh भारत=Bharat दिल्ली=Delhi मुंबई=Mumbai बंबई=Bombay बेंगलुरु=Bengaluru बैंगलोर=Bangalore पुणे=Pune चेन्नई=Chennai
    कोलकाता=Kolkata हैदराबाद=Hyderabad राजधानी=rajdhani नदी=nadi लंबी=lambi लंबा=lamba बड़ा=bada बड़ी=badi छोटा=chhota छोटी=chhoti
    नया=naya नई=nayi पुराना=purana सस्ता=sasta महंगा=mehnga अलग=alag बेहतर=behtar सही=sahi गलत=galat ज़रूरी=zaroori आसान=aasaan
    पैसे=paise रुपये=rupaye रुपए=rupaye कीमत=keemat दाम=daam खाता=khata संख्या=sankhya गुप्त=khufiya खुफिया=khufiya प्रतिशत=pratishat
    सवाल=sawaal जवाब=jawaab बात=baat काम=kaam चीज़=cheez तरह=tarah बारे=baare लिए=liye साथ=saath बिना=bina अंदर=andar बाहर=bahar
    ऊपर=upar नीचे=neeche पास=paas दूर=door आगे=aage पीछे=peeche सच=sach झूठ=jhooth मदद=madad शुक्रिया=shukriya धन्यवाद=dhanyavaad
    नमस्ते=namaste प्लीज=please प्लीज़=please सॉरी=sorry थैंक्यू=thank_you थैंक=thank हेलो=hello हैलो=hello हाय=hi ओके=okay
    नीला=neela नीली=neeli लाल=laal हरा=hara पीला=peela काला=kaala सफेद=safed आसमान=aasmaan रंग=rang पसंद=pasand प्यार=pyaar
    मुकाबला=muqabla चुटकुला=chutkula नमकीन=namkeen मूंगफली=moongphali एलर्जी=allergy
    एक=ek तीन=teen चार=char पांच=paanch पाँच=paanch छह=chhah सात=saat आठ=aath नौ=nau दस=das सौ=sau हज़ार=hazaar लाख=laakh करोड़=crore
    शून्य=shunya अठारह=atharah बीस=bees पचास=pachaas
    पिन=PIN ओटीपी=OTP पासवर्ड=password पासकोड=passcode सीवीवी=CVV आधार=Aadhaar एटीएम=ATM यूपीआई=UPI बैंक=bank कार्ड=card
    डेबिट=debit क्रेडिट=credit अकाउंट=account नंबर=number कोड=code लॉकर=locker तिजोरी=safe ताले=lock गेट=gate अलमारी=locker दरवाज़े=door दरवाजे=door सुरक्षा=security
    ऑनलाइन=online ऑफलाइन=offline सर्च=search सर्च्ड=searched चेक=check गूगल=Google इंटरनेट=internet वेबसाइट=website ऐप=app ऐप्स=apps
    फोन=phone फ़ोन=phone मोबाइल=mobile बैटरी=battery कैमरा=camera फोटो=photo मैसेज=message कॉल=call ईमेल=email वाईफाई=wifi फाई=fi
    वेदर=weather टेम्परेचर=temperature न्यूज़=news न्यूज=news स्कोर=score मैच=match क्रिकेट=cricket टीम=team प्राइस=price गोल्ड=gold
    बैग=bag बैग्स=bags बैकपैक=backpack ट्रॉली=trolley सूटकेस=suitcase ब्रांड=brand ऑर्डर=order डिलीवरी=delivery अमेज़न=Amazon
    फ्लिपकार्ट=Flipkart मोकोबारा=Mokobara सैमसंग=Samsung आईफोन=iPhone एप्पल=Apple वनप्लस=OnePlus गूगल=Google टिकट=ticket ट्रेन=train बस=bus फ्लाइट=flight होटल=hotel ऑफिस=office मीटिंग=meeting कलर=colour कॉफी=coffee
    टेबलेट=tablet टैबलेट=tablet कस्टमर=customer केयर=care डेट=date स्टेटस=status रनिंग=running ट्रैफिक=traffic रिक्शा=rickshaw
    यू=you योर=your आई=I आईएम=I'm एम=am इज़=is एंड=and ऐंड=and ऑर=or व्हाट=what व्हाट्स=what's वॉट=what वॉट्स=what's व्हेयर=where
    व्हेन=when व्हाई=why हाउ=how हू=who विच=which कैन=can कुड=could वुड=would शुड=should विल=will हैव=have हैज़=has डू=do डिड=did
    डज़=does नॉट=not टेल=tell मी=me शो=show गिव=give फाइंड=find लेट=let नो=no सी=see  गो=go मेक=make टेक=take
    द=the दैट=that दिस=this इट=it इट्स=it's ऑफ=of ऑफ़=of फॉर=for इन=in ऑन=on एट=at ऐट=at टू=to विथ=with फ्रॉम=from अबाउट=about
    अप=up आउट=out ऑल=all सम=some एनी=any मोर=more बेस्ट=best बेटर=better गुड=good नाउ=now टुडे=today राइट=right
    रिमेम्बर=remember रिमाइंड=remind कंपेयर=compare रेकमेंड=recommend बाइंग=buying बाय=buy थिंकिंग=thinking लुकिंग=looking
    प्लान=plan बर्थडे=birthday बर्थ=birth प्लानिंग=planning बुक=book बुकिंग=booking अपडेट=update सेटिंग=setting सेटिंग्स=settings
    """

    static let phrases: [(String, String)] = [("खाता संख्या", "account number"), ("गुप्त कोड", "secret code"), ("ठीक है", "theek hai")]

    /// Unambiguous Hindi words in Latin letters: en-IN wrote Hindi speech as Hinglish when it contains one of these.
    /// (Words that are also English, such as "is", "the", "to", "do", "main", "bus", are left out.)
    public static let hinglishWords: Set<String> = [
        "hai", "hain", "hoon", "tha", "thi", "kya", "kaun", "kaunsa", "kaunsi", "kaunse", "kahan", "kahaan", "kab", "kyon", "kyun", "kyu",
        "kaise", "kaisa", "kaisi", "kitna", "kitne", "kitni", "mera", "meri", "mere", "mujhe", "maine", "mein", "hamara", "aap", "aapka",
        "aapki", "tum", "tumhara", "uska", "uski", "iska", "iski", "ka", "ki", "ke", "ko", "se", "aur", "bhi", "nahi", "nahin", "haan",
        "accha", "acha", "achha", "theek", "thik", "bahut", "sabse", "abhi", "aaj", "kal", "subah", "shaam", "raat", "karo", "karna",
        "kijiye", "batao", "bataiye", "bata", "dikhao", "dekho", "sunao", "chahiye", "sakte", "sakta", "sakti", "pata", "yaad", "rakhna",
        "rakho", "dilana", "raha", "rahi", "rahe", "rehti", "rehta", "rahti", "hota", "hoti", "hote", "gaya", "gayi", "leni", "lena",
        "naam", "ghar", "behen", "bahan", "beti", "beta", "bhai", "bhaiya", "mausam", "dawai", "dawa", "liye", "kuch", "wala", "wali",
        "lambi", "nadi", "rajdhani", "chutkula", "pasand", "kahan", "dhoondo", "dhoondho", "dhundo", "aaya", "jaana", "jaldi", "zyada",
        "lekin", "phir", "agar", "pratishat", "kar", "karke", "kiya", "lagta", "socho", "samajh", "dijiye", "khana", "paani",
    ]

    /// How many words of `latin` are clearly Hindi.
    public static func hinglishCount(_ latin: String) -> Int {
        Text.words(latin).filter { hinglishWords.contains($0) }.count
    }

    /// Canonical, nukta-free form of a Devanagari word (ज़ and ज़ and ज all look up the same entry).
    static func key(_ s: String) -> String {
        String(String.UnicodeScalarView(s.decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.value != 0x093C }))
    }

    /// Devanagari → Latin. Latin text, digits and punctuation pass through unchanged.
    public static func latin(_ devanagari: String) -> String {
        guard Text.hasDevanagari(devanagari) else { return devanagari }
        // Spoken numbers become digits first, so a PIN said in Hindi reaches the vault as digits.
        var text = devanagari
        // Phrases whose words mean something else alone (खाता = account, but also "eats").
        for (d, l) in phrases { text = text.replacingOccurrences(of: d, with: l) }
        // "पिन्चारात" (PIN glued to the digits): keep the secret word as its own word.
        text = Text.replace(text, "पिन्?(?=[\\u0915-\\u0939])", with: "पिन ")
        let numbered = numbersAsDigits(text)
        var out = [String]()
        for raw in numbered.split(separator: " ", omittingEmptySubsequences: true) {
            out.append(token(String(raw)))
        }
        return out.joined(separator: " ")
            .replacingOccurrences(of: "।", with: ".").replacingOccurrences(of: "॥", with: ".")
    }

    /// With a secret word (पिन, ओटीपी…) every number word becomes a digit, as the secret check does.
    /// Otherwise only runs of two or more number words do ("चार आठ दो नौ" → "4829"), so "एक" (a) and "दो" (give) stay words.
    static func numbersAsDigits(_ s: String) -> String {
        if SecretRedactor.keyword(in: s) != nil { return NumberNormalizer.normalize(s, secretContext: true) }
        let ascii = String(s.map { NumberNormalizer.devanagariDigits[$0] ?? $0 })
        let toks = ascii.split(separator: " ").map(String.init)
        func numeric(_ t: String) -> Bool {
            let k = t.trimmingCharacters(in: CharacterSet(charactersIn: ".,?!।"))
            guard !k.isEmpty else { return false }
            let n = NumberNormalizer.normalize(k, secretContext: true).replacingOccurrences(of: " ", with: "")
            return !n.isEmpty && n.allSatisfy(\.isNumber)
        }
        var out = [String]()
        var i = 0
        while i < toks.count {
            guard numeric(toks[i]) else { out.append(toks[i]); i += 1; continue }
            var j = i
            while j < toks.count, numeric(toks[j]) { j += 1 }
            let run = toks[i..<j].joined(separator: " ")
            // A lone number word stays a word unless it is already written in digits.
            out.append(j - i >= 2 || run.contains(where: \.isNumber) ? NumberNormalizer.normalize(run, secretContext: true) : run)
            i = j
        }
        return out.joined(separator: " ")
    }

    /// One whitespace token: leading/trailing punctuation kept, the Devanagari core looked up or spelled.
    static func token(_ t: String) -> String {
        guard Text.hasDevanagari(t) else { return t }
        let scalars = Array(t.unicodeScalars)
        func isCore(_ c: Unicode.Scalar) -> Bool {
            (0x0900...0x097F).contains(c.value) && c.value != 0x0964 && c.value != 0x0965 || c.value == 0x200C || c.value == 0x200D
        }
        guard let first = scalars.firstIndex(where: isCore), let last = scalars.lastIndex(where: isCore) else { return t }
        var lead = String.UnicodeScalarView(), core = String.UnicodeScalarView(), tail = String.UnicodeScalarView()
        lead.append(contentsOf: scalars[..<first]); core.append(contentsOf: scalars[first...last]); tail.append(contentsOf: scalars[(last + 1)...])
        let c = String(core)
        let latin = words[key(c)] ?? spell(c)
        return String(lead) + latin + String(tail)
    }

    // MARK: letter-level fallback

    static let consonants: [UInt32: String] = [
        0x0915: "k", 0x0916: "kh", 0x0917: "g", 0x0918: "gh", 0x0919: "n", 0x091A: "ch", 0x091B: "chh", 0x091C: "j", 0x091D: "jh",
        0x091E: "n", 0x091F: "t", 0x0920: "th", 0x0921: "d", 0x0922: "dh", 0x0923: "n", 0x0924: "t", 0x0925: "th", 0x0926: "d",
        0x0927: "dh", 0x0928: "n", 0x0929: "n", 0x092A: "p", 0x092B: "ph", 0x092C: "b", 0x092D: "bh", 0x092E: "m", 0x092F: "y",
        0x0930: "r", 0x0931: "r", 0x0932: "l", 0x0933: "l", 0x0934: "l", 0x0935: "v", 0x0936: "sh", 0x0937: "sh", 0x0938: "s",
        0x0939: "h", 0x0958: "q", 0x0959: "kh", 0x095A: "g", 0x095B: "z", 0x095C: "r", 0x095D: "rh", 0x095E: "f", 0x095F: "y",
    ]
    /// Consonant + nukta.
    static let nuktaForms: [UInt32: String] = [0x0915: "q", 0x0916: "kh", 0x0917: "g", 0x091C: "z", 0x0921: "r", 0x0922: "rh", 0x092B: "f"]
    static let vowels: [UInt32: String] = [
        0x0905: "a", 0x0906: "aa", 0x0907: "i", 0x0908: "ee", 0x0909: "u", 0x090A: "oo", 0x090B: "ri", 0x090F: "e", 0x0910: "ai",
        0x0913: "o", 0x0914: "au", 0x0911: "o", 0x090D: "e", 0x0972: "a",
    ]
    static let matras: [UInt32: String] = [
        0x093E: "aa", 0x093F: "i", 0x0940: "ee", 0x0941: "u", 0x0942: "oo", 0x0943: "ri", 0x0947: "e", 0x0948: "ai", 0x094B: "o",
        0x094C: "au", 0x0949: "o", 0x0945: "e",
    ]

    private struct Unit { var cons: String; var vowel: String; var inherent: Bool; var nasal: String = "" }

    /// Spells one Devanagari word: inherent "a" after a consonant, dropped at the end of the word and in the
    /// middle where Hindi drops it (करना → karna), matras, anusvara and chandrabindu as "n", nukta forms (ज़ → z).
    static func spell(_ word: String) -> String {
        let s = Array(word.unicodeScalars)
        var units = [Unit]()
        var i = 0
        while i < s.count {
            let v = s[i].value
            if var c = consonants[v] {
                if i + 1 < s.count, s[i + 1].value == 0x093C { c = nuktaForms[v] ?? c; i += 1 }
                var u = Unit(cons: c, vowel: "a", inherent: true)
                if i + 1 < s.count {
                    let n = s[i + 1].value
                    if n == 0x094D {                                 // virama: no vowel, joins the next consonant
                        u.vowel = ""; u.inherent = false; i += 1
                    } else if let m = matras[n] {
                        u.vowel = m; u.inherent = false; i += 1
                    }
                }
                units.append(u)
            } else if let vw = vowels[v] {
                units.append(Unit(cons: "", vowel: vw, inherent: false))
            } else if v == 0x0902 || v == 0x0901 {                 // anusvara, chandrabindu
                if units.isEmpty { units.append(Unit(cons: "", vowel: "", inherent: false)) }
                units[units.count - 1].nasal += "n"
            } else if v == 0x0903 {                                 // visarga
                if units.isEmpty { units.append(Unit(cons: "", vowel: "", inherent: false)) }
                units[units.count - 1].nasal += "h"
            } else if (0x0966...0x096F).contains(v) {
                units.append(Unit(cons: String(v - 0x0966), vowel: "", inherent: false))
            } else if v == 0x200C || v == 0x200D || v == 0x093C || v == 0x094D {
                // joiners, a stray nukta or virama: nothing to spell
            } else {
                units.append(Unit(cons: String(Character(s[i])), vowel: "", inherent: false))
            }
            i += 1
        }
        guard !units.isEmpty else { return word }
        // Schwa deletion: the last inherent "a" goes (घर → ghar), unless the word is a single letter.
        let consonantUnits = units.filter { !$0.cons.isEmpty }.count
        if let last = units.indices.last, units[last].inherent, units[last].nasal.isEmpty, consonantUnits > 1 {
            units[last].vowel = ""
        }
        // In the middle, between a vowel and a consonant+vowel (करना → kar-na, समझना → samajh-na).
        var k = units.count - 2
        while k >= 1 {
            let prev = units[k - 1], next = units[k + 1]
            if units[k].inherent, units[k].nasal.isEmpty, !prev.vowel.isEmpty, !next.cons.isEmpty, !next.vowel.isEmpty {
                units[k].vowel = ""
                k -= 2
            } else {
                k -= 1
            }
        }
        var out = ""
        for (idx, u) in units.enumerated() {
            var vowel = u.vowel
            // Hinglish spelling: a final long vowel is written short (मेरा → mera, मेरी → meri).
            if idx == units.count - 1, u.nasal.isEmpty {
                if vowel == "aa" { vowel = "a" } else if vowel == "ee" { vowel = "i" } else if vowel == "oo" { vowel = "u" }
            }
            out += u.cons + vowel + u.nasal
        }
        return out
    }
}
