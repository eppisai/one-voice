import Foundation

/// One short-lived trip discussion. Only canonical public place and day names
/// survive between turns. Nothing is persisted or sent while clarifying.
struct TripPlan {
    struct Response { let text: String; var lookup: String? = nil }
    private var destination: String?
    private var origin: String?
    private var day: String?
    private var updated: TimeInterval = 0

    private static let cities = [
        "लोनावला":"Lonavala", "लोनावळा":"Lonavala", "lonavla":"Lonavala", "lonavala":"Lonavala",
        "पुणे":"Pune", "पूना":"Pune", "मुंबई":"Mumbai", "दिल्ली":"Delhi", "गोवा":"Goa",
        "बेंगलुरु":"Bengaluru", "बैंगलोर":"Bangalore", "बंगलौर":"Bangalore", "चेन्नई":"Chennai",
        "हैदराबाद":"Hyderabad", "जयपुर":"Jaipur", "गुड़गांव":"Gurgaon", "नोएडा":"Noida",
        "कोलकाता":"Kolkata", "लखनऊ":"Lucknow", "अहमदाबाद":"Ahmedabad", "चंडीगढ़":"Chandigarh"
    ]
    private static let days = [
        ["Sunday","रविवार","sunday","संडे","ravivar"], ["Monday","सोमवार","monday","मंडे","somvar"],
        ["Tuesday","मंगलवार","tuesday","ट्यूसडे","mangalvar"], ["Wednesday","बुधवार","wednesday","वेडनेसडे","budhvar"],
        ["Thursday","गुरुवार","thursday","थर्सडे","guruvar"], ["Friday","शुक्रवार","friday","फ्राइडे","shukravar"],
        ["Saturday","शनिवार","saturday","सैटरडे","सैटरडेय","सैटर्डे","shanivar","shaniwar","saterday"],
        ["today","आज","aaj"],["tomorrow","कल","kal"]
    ]

    mutating func respond(_ raw: String, lang: ReplyLang) -> Response? {
        let now = ProcessInfo.processInfo.systemUptime
        let active = updated > 0 && now - updated <= 120
        if !active { self = TripPlan() }
        let words = Text.words(raw)
        let text = " " + words.joined(separator: " ") + " "
        let tokens = Set(words)
        guard words.count <= 42, tokens.isDisjoint(with: ["never","no","not","don't","cancel","book","pay","remember","save","forget","रद्द","नहीं","मत","nahi","mat","याद","पासवर्ड"]),
              !OutboundGate.containsIdentityRequest(raw), !raw.contains("•") else { return nil }
        let travel = Text.matches(text, #" (?:go|going|travel|visit|trip|leave|jaana|jana|jau|jaun|jaane|jane|jaa|ja|जाऊँ|जाऊं|जाना|जाने|जा|चलूँ|निकलूँ|यात्रा|घूमने) "#)
        let considering = Text.matches(text, #" (?:thinking|planning|should|when|considering|soch|सोच|कब|कबतक|kab|लगता) "#)
        let incomplete = Text.matches(text, #" (?:इस|इसी|iss?|isi|isse|this) (?:सात|सैट|sat|saat|7) "#)
        var places = Self.cities.filter { text.contains(" " + $0.key + " ") }.map { ($0.key,$0.value) }
            + Assistant.knownPlaces.compactMap { city -> (String,String)? in
                text.contains(" " + city.lowercased() + " ") ? (city.lowercased(),city) : nil
            }
        // Unlisted destination names can still be clarified. A subsequent
        // search always requires approval of the exact destination query.
        if places.isEmpty && travel && considering,
           let phrase = raw.range(of: #"(?i:\b(?:go to|going to|trip to|travel to|visit) )([A-Z][a-z]{2,}(?: [A-Z][a-z]{2,})?)(?=[,.! ?]|$)"#, options: .regularExpression) {
            let city = Text.replace(String(raw[phrase]), #"^(?:go to|going to|trip to|travel to|visit) "#, with: "")
            if !Assistant.notPlaces.contains(city) && !["My","The","Your","This","Next"].contains(city) { places.append((city.lowercased(),city)) }
        }
        let picked = Self.days.filter { group in group.contains { tokens.contains($0.lowercased()) } }
        guard (travel && considering && (!places.isEmpty || incomplete || !picked.isEmpty)) ||
              (active && (travel || (words.count <= 8 && (!picked.isEmpty || !places.isEmpty || incomplete)))) else { return nil }
        if active && !travel && !tokens.isDisjoint(with: ["weather","price","news","score","मौसम","खबर","mausam","birthday","medicine","meeting","appointment","flight"]) { return nil }
        for (key, city) in places {
            if text.contains(" from " + key + " ") || text.contains(" " + key + " से ") || text.contains(" " + key + " se ") || (active && destination != nil && !travel && city != destination && !text.contains(" to " + key + " ")) {
                origin = city
            } else { destination = city }
        }
        updated = now
        let dest = destination ?? ""
        let place = lang == .hi ? (Self.cities.first { $0.value == dest && Text.hasDevanagari($0.key) }?.key ?? dest) : dest
        func say(_ en: String, _ hi: String, _ mix: String) -> Response { Response(text: L.pick(lang,en,hi,mix)) }
        if incomplete && picked.isEmpty {
            day = nil
            return say((dest.isEmpty ? "" : "For \(dest), ") + "did you mean Saturday or the 7th?",
                       (dest.isEmpty ? "" : "\(place) के लिए ") + "आपने शनिवार कहा या सात तारीख?",
                       (dest.isEmpty ? "" : "\(dest) ke liye ") + "aapne Saturday kaha ya saat tareekh?")
        }
        if picked.count > 1 {
            day = nil
            return say("Which departure day should I use?", "किस दिन निकलना है?", "Kis din nikalna hai?")
        }
        if let match = picked.first {
            day = match[0]
            if Text.matches(text, #" (?:next|अगले|agle) "#) && Self.days.prefix(7).contains(match) { day = "next " + match[0] }
        }
        if dest.isEmpty {
            return say("Where are you planning to go?", "कहाँ जाने की सोच रहे हैं?", "Kahan jaane ki soch rahe hain?")
        }
        if day == nil && !active && !places.isEmpty && !tokens.isDisjoint(with: ["when","कब","kab","best"]) {
            return Response(text: say("I can compare the seasons and typical weather for " + dest + ".",
                place + " के मौसम और घूमने के अच्छे समय की तुलना कर सकती हूँ।",
                dest + " ka weather aur best season check kar sakti hoon.").text,
                lookup: "Best time to visit " + dest + " by season, weather and crowds")
        }
        guard let day else {
            return say("What day are you thinking of going to \(dest)?", "\(place) के लिए किस दिन निकलना चाहते हैं?", "\(dest) ke liye kis din nikalna chahte hain?")
        }
        let hiDay = Self.days.first { $0[0] == day }?[1] ?? day
        guard let origin, origin != destination else {
            return say("\(dest) on \(day). Which city are you leaving from?", "\(hiDay) को \(place) जाने के लिए किस शहर से निकलेंगे?", "\(day) ko \(dest) ke liye kis city se niklenge?")
        }
        return Response(text: "", lookup: "Travel options from \(origin) to \(dest) on \(day)")
    }
}
