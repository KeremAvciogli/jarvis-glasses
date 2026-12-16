import Foundation

/// Türkçe sesli/yazılı komut yönlendirici.
///
/// Her kelime iki biçimde tutulur:
/// - `text` : duyulan/yazılan hâli (noktalama temizlenmiş, apostrof korunmuş) -> sorguda kullanılır
/// - `key`  : `tr_TR` küçük harf + apostrofsuz + Türkçe karakter katlama (ç→c ğ→g ı→i ö→o ş→s ü→u)
///            -> eşleştirmede kullanılır; böylece "Spotify'da", "spotifyda", "SPOTIFY’DA" aynıdır.
/// Uygulama adları Türkçe hâl ekleriyle tanınır ("Gemini'ye", "Claude'a", "WhatsApp'tan").
/// Birden fazla uygulama adı geçerse cümlede ilk geçen kazanır ("ChatGPT'ye Spotify nedir sor" -> ChatGPT).
struct IntentRouter {
    struct Word: Equatable {
        let text: String      // "Spotify'da"
        let key: String       // "spotifyda"
        let stem: String      // apostroftan önceki kök, katlanmış: "spotify"
        let stemText: String  // apostroftan önceki kök, orijinal: "Spotify"
    }

    static let trLocale = Locale(identifier: "tr_TR")

    // MARK: - Sözlükler (katlanmış biçimde)

    private static let wakeWords: Set<String> = ["hey", "hay", "jarvis", "carvis", "cervis", "kerem", "meta"]

    private static let spotifyNames = ["spotify", "spotifay", "spotfy"]
    private static let whatsappNames = ["whatsapp", "whatsap", "watsap", "vatsap", "wpden"]
    private static let providerNames: [(AIProvider, [String])] = [
        (.chatgpt, ["chatgpt", "chatgbt", "cetgpt", "gpt"]),
        (.claude, ["claude", "claud", "klod", "clod"]),
        (.gemini, ["gemini", "cemini", "jemini"]),
        (.custom, ["ozelai"])
    ]
    /// Ayrı söylenen bileşik adlar tek kelimeye birleştirilir: "Chat GPT'ye" -> "chatgptye"
    private static let compoundPairs: [(String, String)] = [
        ("chat", "gpt"), ("cet", "gpt"), ("wi", "fi"), ("whats", "app"), ("ozel", "ai")
    ]
    /// Ad + hâl eki ("" = eksiz). Katlanmış biçimde: ı->i, ü->u.
    private static let caseSuffixes: Set<String> = [
        "", "a", "e", "ya", "ye", "na", "ne", "da", "de", "ta", "te", "dan", "den", "tan", "ten",
        "i", "yi", "u", "yu", "in", "nin", "un", "nun", "la", "le", "yla", "yle", "ile"
    ]

    private static let aiFillers: Set<String> = [
        "sor", "sorar", "sorsana", "sorun", "sorabilir", "misin", "musun", "kullanarak", "ile", "uzerinden",
        "ac", "acip", "acarak", "bana", "lutfen", "soru", "a", "e", "ya", "ye", "da", "de", "dan", "den"
    ]
    private static let spotifyFillers: Set<String> = [
        "ac", "acar", "acsana", "acin", "acabilir", "cal", "calar", "calsana", "calin", "calabilir",
        "dinle", "dinlet", "oynat", "ara", "bul", "misin", "musun", "lutfen", "bana", "biraz", "icin",
        "sarki", "sarkisi", "sarkisini", "sarkiyi", "sarkilari", "sarkilarini", "sarkilarindan",
        "muzik", "muzigi", "muzigini", "muzikleri", "parca", "parcasi", "parcasini", "parcayi",
        "da", "de", "dan", "den", "ta", "te", "tan", "ten"
    ]
    private static let messageFillers: Set<String> = [
        "mesaj", "mesaji", "mesajini", "at", "atar", "atsana", "atabilir", "gonder", "gonderir", "gondersene",
        "yaz", "yazar", "yazsana", "yolla", "yollar", "yollasana", "diye", "de", "misin", "musun",
        "lutfen", "bir", "bana", "uzerinden"
    ]
    private static let mapFillers: Set<String> = [
        "google", "apple", "harita", "haritada", "haritalar", "haritalarda", "haritadan", "haritalardan",
        "yol", "tarifi", "tarif", "navigasyon", "nerede", "neresi", "nasil", "giderim", "gidilir", "gidebilirim",
        "ac", "goster", "bul", "rota", "rotasi", "lutfen", "bana", "konum", "konumu", "misin", "e", "a", "ye", "ya"
    ]
    private static let callFillers: Set<String> = [
        "ara", "arar", "arasana", "arayin", "telefon", "telefonla", "et", "arama", "yap", "misin", "lutfen",
        "numarayi", "numarasini", "beni", "bana"
    ]
    private static let noteFillers: Set<String> = [
        "not", "notu", "notlara", "nota", "al", "ekle", "kaydet", "olustur", "yaz", "lutfen", "bir"
    ]

    private static let photoPhrases = [
        "fotograf cek*", "fotografini cek*", "fotograf al*", "foto cek*", "resim cek*", "resmini cek*", "kare cek*"
    ]
    private static let videoPhrases = [
        "video cek*", "video baslat*", "videoyu baslat*", "video kaydi*", "videoyu durdur*", "video durdur*",
        "videoyu bitir*", "kayda basla*", "kaydi baslat*", "kaydi durdur*", "kaydi bitir*",
        "kayit baslat*", "kayit durdur*"
    ]
    private static let galleryOpenPhrases = ["galeriyi ac*", "galeri ac*", "wifi galeri ac*", "wifi galeriyi ac*"]
    private static let galleryClosePhrases = [
        "galeriyi kapat*", "galeri kapat*", "wifi galeri kapat*", "wifi galeriyi kapat*"
    ]
    private static let visualPhrases = [
        "onumdeki*", "onumde ne", "karsimdaki*", "karsimda ne", "elimdeki*", "etrafimda*",
        "bunu oku*", "metni oku*", "yaziyi oku*", "tabelayi oku*", "suradaki*",
        "bunu cevir*", "sunu cevir*", "yaziyi cevir*", "metni cevir*", "tabelayi cevir*",
        "bunu tercume*", "yaziyi tercume*", "ne goruyor*", "buna bak*", "suna bak*", "kameraya bak*",
        "gordugumu*", "bu ne", "bu nedir", "bu kim"
    ]
    private static let messagePhrases = ["mesaj* at*", "mesaj* gonder*", "mesaj* yaz*", "mesaj* yolla*"]
    private static let musicPhrases = [
        "sarki* ac*", "sarki* cal*", "sarki* dinle*", "muzi* ac*", "muzi* cal*", "muzi* dinle*",
        "parca* ac*", "parca* cal*"
    ]
    private static let musicVerbs: Set<String> = ["cal", "calsana", "calar", "calin", "calabilir"]
    private static let mapPhrases = [
        "yol tarif*", "harita*", "navigasyon*", "nasil gider*", "nasil gidilir", "nerede", "neresi", "rota*"
    ]
    private static let callPhrases = ["telefon et*", "arama yap*", "telefonla ara*"]
    private static let callVerbs: Set<String> = ["ara", "arar", "arasana", "arayin"]
    private static let searchContextStems: Set<String> = ["google", "internet", "internette", "webde", "youtube"]
    private static let alarmPhrases = ["alarm*", "zamanlayici*", "hatirlat*", "geri sayim*"]
    private static let notePhrases = ["not al*", "not ekle*", "nota ekle*", "notlara*", "not olustur*", "not yaz*"]
    private static let smartHomePhrases = [
        "isiklari*", "isigi*", "lambayi*", "lambalari*", "klimayi*", "akilli ev*", "prizi*", "perdeyi*", "kombiyi*"
    ]

    // MARK: - Route

    func route(command rawCommand: String, defaultProvider: AIProvider) -> JarvisIntent {
        let original = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        var words = Self.mergeCompounds(Self.tokenize(original))
        while let first = words.first, Self.wakeWords.contains(first.key) { words.removeFirst() }

        guard !words.isEmpty else {
            return .ignored(reason: "Komut içeriği yok (yalnızca \"Hey Jarvis\" duyuldu).")
        }

        // 1) Açıkça adı geçen uygulama: cümlede ilk geçen kazanır
        let spotifyIndex = words.firstIndex { Self.matchesName($0, Self.spotifyNames) }
        let whatsappIndex = words.firstIndex { Self.matchesName($0, Self.whatsappNames) }
        let provider = Self.providerMention(in: words)
        let firstMention = [spotifyIndex, whatsappIndex, provider?.index].compactMap { $0 }.min()

        if let first = firstMention {
            if first == spotifyIndex {
                return .appAction(Self.spotifyPayload(words, removing: first, original: original))
            }
            if first == whatsappIndex {
                return .appAction(Self.whatsappPayload(words, original: original))
            }
            if let provider, first == provider.index {
                var rest = words
                rest.remove(at: provider.index)
                rest = Self.trimEnds(rest, Self.aiFillers)
                let prompt = Self.join(rest)
                if Self.containsAny(rest, Self.visualPhrases) {
                    return .visualAI(prompt: prompt.isEmpty ? original : prompt, provider: provider.provider, isTemporaryOverride: true)
                }
                return .aiChat(prompt: prompt, provider: provider.provider, isTemporaryOverride: true)
            }
        }

        // 2) Gözlük donanım komutları (BLE 0x11 / 0x12 / 0x13 / 0x14)
        if Self.containsAny(words, Self.photoPhrases) { return .glassesPhoto }
        if Self.containsAny(words, Self.videoPhrases) { return .glassesVideoToggle }
        if Self.containsAny(words, Self.galleryClosePhrases) { return .glassesGallery(enable: false) }
        if Self.containsAny(words, Self.galleryOpenPhrases) { return .glassesGallery(enable: true) }

        // 3) Görsel AI (BLE 0x10 kare + varsayılan AI)
        if Self.containsAny(words, Self.visualPhrases) {
            let prompt = Self.join(Self.trimEnds(words, Self.aiFillers))
            return .visualAI(prompt: prompt.isEmpty ? original : prompt, provider: defaultProvider, isTemporaryOverride: false)
        }

        // 4) Adı geçmeyen uygulama aksiyonları (mesaj, müzik, harita, arama, alarm, not, akıllı ev)
        if Self.containsAny(words, Self.messagePhrases) {
            return .appAction(Self.whatsappPayload(words, original: original))
        }
        if let payload = Self.genericAppAction(words, original: original) {
            return .appAction(payload)
        }

        // 5) Genel soru -> varsayılan AI uygulaması
        let prompt = Self.join(Self.trimEnds(words, Self.aiFillers))
        return .aiChat(prompt: prompt.isEmpty ? original : prompt, provider: defaultProvider, isTemporaryOverride: false)
    }

    // MARK: - Payload Builders

    private static func spotifyPayload(_ words: [Word], removing index: Int?, original: String) -> AppActionPayload {
        var rest = words
        if let index { rest.remove(at: index) }
        rest = trimEnds(rest, spotifyFillers)
        // "Tarkan'ın Şımarık" -> "Tarkan Şımarık": Spotify aramasında iyelik ekleri gürültü
        let query = rest.map(\.stemText).joined(separator: " ")
        return AppActionPayload(action: .spotify, targetApp: "spotify", query: query, rawCommand: original)
    }

    /// "WhatsApp'tan Ahmet'e merhaba mesajı at" -> kişi "Ahmet", mesaj "merhaba"
    private static func whatsappPayload(_ words: [Word], original: String) -> AppActionPayload {
        var rest = trimEnds(words.filter { !matchesName($0, whatsappNames) }, messageFillers)
        var contact: String? = nil
        if let first = rest.first, rest.count > 1, let name = dativeName(first) {
            contact = name
            rest.removeFirst()
            rest = trimEnds(rest, messageFillers)
        }
        let message = join(rest)
        return AppActionPayload(
            action: .whatsapp,
            targetApp: "whatsapp",
            query: message,
            contact: contact,
            message: message,
            rawCommand: original
        )
    }

    private static func genericAppAction(_ words: [Word], original: String) -> AppActionPayload? {
        if containsAny(words, musicPhrases) || words.contains(where: { musicVerbs.contains($0.key) }) {
            return spotifyPayload(words, removing: nil, original: original)
        }

        if containsAny(words, mapPhrases) {
            let target = words.contains { $0.stem == "apple" } ? "apple_maps" : "google_maps"
            let query = trimEnds(words, mapFillers).map(\.stemText).joined(separator: " ")  // "Kadıköy'e" -> "Kadıköy"
            return AppActionPayload(action: .maps, targetApp: target, query: query.isEmpty ? original : query, rawCommand: original)
        }

        let isSearch = words.contains { searchContextStems.contains($0.stem) }
        if !isSearch, containsAny(words, callPhrases) || (words.last.map { callVerbs.contains($0.key) } ?? false) {
            let contact = join(trimEnds(words, callFillers))
            return AppActionPayload(
                action: .phoneCall,
                targetApp: "phone",
                query: contact.isEmpty ? original : contact,
                contact: contact.isEmpty ? original : contact,
                rawCommand: original
            )
        }

        if containsAny(words, alarmPhrases) {
            return AppActionPayload(action: .alarm, targetApp: "clock", query: original, rawCommand: original)
        }

        if containsAny(words, notePhrases) {
            let body = join(trimEnds(words, noteFillers))
            return AppActionPayload(action: .notes, targetApp: "notes", query: body.isEmpty ? original : body, rawCommand: original)
        }

        if containsAny(words, smartHomePhrases) {
            return AppActionPayload(action: .smartHome, targetApp: "homekit", query: original, rawCommand: original)
        }
        return nil
    }

    // MARK: - Turkish Normalization

    /// tr_TR küçük harf (İ→i, I→ı) + Türkçe karakter katlama. Eşleştirme anahtarı üretir.
    static func fold(_ text: String) -> String {
        var out = ""
        for ch in text.lowercased(with: trLocale) {
            switch ch {
            case "ç": out.append("c")
            case "ğ": out.append("g")
            case "ı", "î": out.append("i")
            case "ö": out.append("o")
            case "ş": out.append("s")
            case "ü", "û": out.append("u")
            case "â": out.append("a")
            default: out.append(ch)
            }
        }
        return out
    }

    private static let apostrophes: Set<Character> = ["'", "’", "‘", "`", "ʼ", "´"]

    /// Boşluklardan böl; harf/rakam/apostrof dışındaki her şeyi (.,!?;:"()-) at.
    static func tokenize(_ text: String) -> [Word] {
        var words: [Word] = []
        for chunk in text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" || $0 == "/" }) {
            var t = String(chunk.filter { $0.isLetter || $0.isNumber || apostrophes.contains($0) })
                .map { apostrophes.contains($0) ? "'" : String($0) }
                .joined()
            while t.hasPrefix("'") { t.removeFirst() }
            while t.hasSuffix("'") { t.removeLast() }
            guard !t.isEmpty else { continue }
            let stemText = String(t.split(separator: "'", maxSplits: 1).first ?? Substring(t))
            words.append(Word(
                text: t,
                key: fold(t.replacingOccurrences(of: "'", with: "")),
                stem: fold(stemText),
                stemText: stemText
            ))
        }
        return words
    }

    private static func mergeCompounds(_ words: [Word]) -> [Word] {
        var out: [Word] = []
        var i = 0
        while i < words.count {
            if i + 1 < words.count,
               compoundPairs.contains(where: { words[i].key == $0.0 && words[i + 1].stem.hasPrefix($0.1) && words[i + 1].stem.count <= $0.1.count + 3 }) {
                let a = words[i], b = words[i + 1]
                out.append(Word(text: "\(a.text) \(b.text)", key: a.key + b.key, stem: a.key + b.stem, stemText: "\(a.text) \(b.stemText)"))
                i += 2
            } else {
                out.append(words[i])
                i += 1
            }
        }
        return out
    }

    // MARK: - Matching Helpers

    /// Ad + izinli hâl eki: "geminiye" = "gemini" + "ye"
    static func matchesName(_ word: Word, _ names: [String]) -> Bool {
        names.contains { name in
            if word.stem == name { return true }
            guard word.key.hasPrefix(name) else { return false }
            return caseSuffixes.contains(String(word.key.dropFirst(name.count)))
        }
    }

    private static func providerMention(in words: [Word]) -> (provider: AIProvider, index: Int)? {
        var best: (provider: AIProvider, index: Int)? = nil
        for (provider, names) in providerNames {
            if let i = words.firstIndex(where: { matchesName($0, names) }), i < (best?.index ?? Int.max) {
                best = (provider, i)
            }
        }
        return best
    }

    /// Kalıp: boşlukla ayrılmış anahtarlar; "*" ile biten öğe önek eşleşir ("cek*" = çek, çeker, çekermisin).
    static func containsAny(_ words: [Word], _ phrases: [String]) -> Bool {
        let keys = words.map(\.key)
        return phrases.contains { phrase in
            let parts = phrase.split(separator: " ").map(String.init)
            guard !parts.isEmpty, keys.count >= parts.count else { return false }
            for start in 0...(keys.count - parts.count) {
                var matched = true
                for (offset, part) in parts.enumerated() {
                    let key = keys[start + offset]
                    let ok = part.hasSuffix("*") ? key.hasPrefix(String(part.dropLast())) : key == part
                    if !ok { matched = false; break }
                }
                if matched { return true }
            }
            return false
        }
    }

    /// Yalnızca baştaki/sondaki dolgu kelimelerini atar; ortadaki kelimeler (şarkı adı vb.) korunur.
    static func trimEnds(_ words: [Word], _ fillers: Set<String>) -> [Word] {
        var slice = words[...]
        while let first = slice.first, fillers.contains(first.key) { slice = slice.dropFirst() }
        while let last = slice.last, fillers.contains(last.key) { slice = slice.dropLast() }
        return Array(slice)
    }

    static func join(_ words: [Word]) -> String {
        words.map(\.text).joined(separator: " ")
    }

    /// Yönelme hâli: "Ahmet'e" -> "Ahmet", "anneme" -> "annem". Apostrofsuz tahmin yalnızca 1. tekil iyelik
    /// (-ime/-ıma/-me/-ma) için yapılır; "merhaba" gibi kelimeler kişi sanılmaz.
    static func dativeName(_ word: Word) -> String? {
        if word.text.contains("'") {
            let suffix = String(word.key.dropFirst(word.stem.count))
            return ["a", "e", "ya", "ye", "na", "ne"].contains(suffix) ? word.stemText : nil
        }
        guard word.key.count > 3, word.key.hasSuffix("me") || word.key.hasSuffix("ma") else { return nil }
        return String(word.text.dropLast())
    }
}
