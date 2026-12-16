import Foundation

struct IntentRouter {
    private static let trLocale = Locale(identifier: "tr_TR")

    /// Turkish voice/text command router with `tr_TR` + apostrophe/punctuation normalization.
    func route(command rawCommand: String, defaultProvider: AIProvider) -> JarvisIntent {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = normalizeTurkish(trimmed)
        let tokens = normalized.split(separator: " ").map(String.init)

        // 1. Glasses hardware commands (direct BLE 0x11 / 0x12 / 0x13 / 0x14)
        if matchesAny(normalized, patterns: [
            "fotoğraf çek", "fotograf cek", "foto çek", "foto cek", "resim çek", "resim cek", "kare çek"
        ]) {
            return .glassesPhoto
        }

        if matchesAny(normalized, patterns: [
            "video başlat", "video baslat", "video çek", "video cek",
            "video durdur", "videoyu durdur", "kaydı başlat", "kaydi baslat",
            "kaydı durdur", "kaydi durdur"
        ]) {
            return .glassesVideoToggle
        }

        if matchesAny(normalized, patterns: ["galeriyi aç", "galeriyi ac", "wifi galeri aç", "wi fi galeri aç"]) {
            return .glassesGallery(enable: true)
        }

        if matchesAny(normalized, patterns: ["galeriyi kapat", "wifi galeri kapat", "wi fi galeri kapat"]) {
            return .glassesGallery(enable: false)
        }

        // 2. Detect explicit AI provider override (Gemini / ChatGPT / GPT / Claude / Özel AI)
        let (effectiveProvider, cleanedPrompt, isTemporaryOverride) = extractProviderOverride(
            normalized: normalized,
            tokens: tokens,
            defaultProvider: defaultProvider
        )

        // 3. Visual AI commands (BLE 0x10 frame capture -> effective AI)
        if matchesAny(cleanedPrompt, patterns: [
            "önümdeki ne", "onumdeki ne", "önümde ne var", "onumde ne var",
            "bunu oku", "metni oku", "yazıyı oku", "yaziyi oku",
            "çevir", "cevir", "tercüme et", "tercume et",
            "ne görüyorum", "ne goruyorum", "karşımda ne var", "karsimda ne var",
            "buna bak", "şuna bak", "suna bak", "elimdeki ne", "bu nedir",
            "gördüğümü açıkla", "gordugumu acikla", "kameraya bak"
        ]) {
            return .visualAI(
                prompt: cleanedPrompt.isEmpty ? trimmed : cleanedPrompt,
                provider: effectiveProvider,
                isTemporaryOverride: isTemporaryOverride
            )
        }

        // 4. Phone & App Actions (Spotify, WhatsApp, Maps, Phone Call, Alarm, Notes, Smart Home)
        // Only check app actions when user did NOT explicitly name an AI app override
        if !isTemporaryOverride, let appPayload = detectAppAction(original: trimmed, normalized: normalized, tokens: tokens) {
            return .appAction(appPayload)
        }

        // 5. General AI query routed to effective provider (explicit or default)
        return .aiChat(
            prompt: cleanedPrompt.isEmpty ? trimmed : cleanedPrompt,
            provider: effectiveProvider,
            isTemporaryOverride: isTemporaryOverride
        )
    }

    // MARK: - Turkish Normalization (Locale tr_TR + apostrophe & punctuation cleanup)

    /// Normalizes Turkish text:
    /// - Uses `Locale(identifier: "tr_TR")` so `İ -> i`, `I -> ı`
    /// - Removes apostrophes (`'`, `’`, `` ` ``) so `"Spotify'da"` / `"Spotify’da"` -> `"spotifyda"`
    /// - Replaces punctuation (`,`, `.`, `?`, `!`, `;`, `:`, `"`) with spaces and collapses whitespace
    func normalizeTurkish(_ text: String) -> String {
        var s = text.lowercased(with: Self.trLocale)
        // Remove apostrophes without adding space so Turkish suffixes join cleanly ("spotify'da" -> "spotifyda")
        for apos in ["'", "’", "‘", "`", "ʼ"] {
            s = s.replacingOccurrences(of: apos, with: "")
        }
        // Replace other punctuation with spaces
        let punct = CharacterSet(charactersIn: ",.!?;:\"()[]{}–—-")
        let pieces = s.components(separatedBy: punct)
        return pieces
            .joined(separator: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .joined(separator: " ")
    }

    // MARK: - AI Provider Detection (Gemini / ChatGPT / GPT / Claude / Özel AI)

    private func extractProviderOverride(
        normalized: String,
        tokens: [String],
        defaultProvider: AIProvider
    ) -> (AIProvider, String, Bool) {
        let providerMatchers: [(AIProvider, [String])] = [
            (.claude, [
                "claude kullanarak", "claude ile", "claudea sor", "claudeye sor",
                "claude sor", "claudedan", "claudeda", "claudea", "claudeye", "claude"
            ]),
            (.chatgpt, [
                "chatgpt kullanarak", "chatgpt ile", "chatgptye sor", "chatgpt ye sor",
                "chat gpt kullanarak", "chat gpt ile", "chat gpt ye sor", "chatgptye",
                "chatgptde", "chatgptden", "chatgpt", "chat gpt",
                "gpt kullanarak", "gpt ile", "gptye sor", "gpt ye sor", "gptye", "gptde", "gpt"
            ]),
            (.gemini, [
                "gemini kullanarak", "gemini ile", "geminiye sor", "gemini ye sor",
                "geminia sor", "gemini sor", "geminiye", "geminide", "geminiden", "gemini"
            ]),
            (.custom, [
                "özel ai kullanarak", "ozel ai kullanarak", "özel ai ile", "ozel ai ile",
                "özel aia sor", "özel modele sor", "kendi modelime sor", "özel ai", "ozel ai"
            ])
        ]

        for (provider, phrases) in providerMatchers {
            for phrase in phrases {
                if containsPhrase(normalized: normalized, tokens: tokens, phrase: phrase) {
                    let cleaned = removePhraseAndFillers(from: normalized, phrase: phrase)
                    return (provider, cleaned.isEmpty ? normalized : cleaned, true)
                }
            }
        }

        return (defaultProvider, normalized, false)
    }

    private func containsPhrase(normalized: String, tokens: [String], phrase: String) -> Bool {
        if phrase.contains(" ") {
            return normalized.contains(phrase)
        } else {
            return tokens.contains(phrase)
        }
    }

    private func removePhraseAndFillers(from normalized: String, phrase: String) -> String {
        let phraseTokens = phrase.split(separator: " ").map(String.init)
        var words = normalized.split(separator: " ").map(String.init)

        // Remove contiguous phrase tokens
        if phraseTokens.count == 1 {
            words.removeAll { $0 == phraseTokens[0] }
        } else if words.count >= phraseTokens.count {
            var i = 0
            while i <= words.count - phraseTokens.count {
                if Array(words[i..<(i + phraseTokens.count)]) == phraseTokens {
                    words.removeSubrange(i..<(i + phraseTokens.count))
                } else {
                    i += 1
                }
            }
        }

        // Trim leading connector words left over ("sor", "ile", "kullanarak", "ye", "ya", "da", "de")
        let leadingFillers: Set<String> = ["sor", "ile", "kullanarak", "ye", "ya", "a", "e", "da", "de", "dan", "den", "aç", "ac"]
        while let first = words.first, leadingFillers.contains(first) {
            words.removeFirst()
        }
        return words.joined(separator: " ")
    }

    // MARK: - Phone App Action Detection

    private func detectAppAction(original: String, normalized: String, tokens: [String]) -> AppActionPayload? {
        // 1. Spotify ("spotify", "spotifyda", "spotifydan", "şarkı aç", "müzik aç", "çal")
        let isSpotify = tokens.contains(where: { ["spotify", "spotifyda", "spotifydan", "spotifyde", "spotifyden", "çal", "cal"].contains($0) })
            || matchesAny(normalized, patterns: ["şarkı aç", "sarki ac", "müzik aç", "muzik ac", "şarkı çal", "sarki cal", "müzik çal", "muzik cal"])

        if isSpotify {
            let spotifyFillers: Set<String> = [
                "spotify", "spotifyda", "spotifydan", "spotifyde", "spotifyden",
                "da", "de", "dan", "den", "ta", "te",
                "aç", "ac", "çal", "cal", "dinle", "ara", "bul", "oynat",
                "şarkı", "sarki", "şarkısı", "sarkisi", "şarkısını", "sarkisini",
                "müzik", "muzik", "müziği", "muzigi", "lütfen", "lutfen", "bana"
            ]
            let queryWords = tokens.filter { !spotifyFillers.contains($0) }
            let cleanQuery = queryWords.joined(separator: " ")
            return AppActionPayload(
                action: .spotify,
                targetApp: "spotify",
                query: cleanQuery,
                rawCommand: original
            )
        }

        // 2. WhatsApp ("whatsapp", "mesaj at", "mesaj gönder")
        if tokens.contains(where: { $0.hasPrefix("whatsapp") })
            || matchesAny(normalized, patterns: ["mesaj gönder", "mesaj gonder", "mesaj at", "mesaj yaz"]) {
            let waFillers: Set<String> = ["whatsapp", "whatsappta", "whatsapptan", "mesaj", "at", "gönder", "gonder", "yaz"]
            let cleanMsg = tokens.filter { !waFillers.contains($0) }.joined(separator: " ")
            return AppActionPayload(
                action: .whatsapp,
                targetApp: "whatsapp",
                query: cleanMsg.isEmpty ? original : cleanMsg,
                contact: tokens.first(where: { !waFillers.contains($0) }),
                message: cleanMsg.isEmpty ? original : cleanMsg,
                rawCommand: original
            )
        }

        // 3. Maps / Navigation ("yol tarifi", "harita", "nerede", "navigasyon", "nasıl giderim")
        if matchesAny(normalized, patterns: [
            "yol tarifi", "harita", "haritalar", "nerede", "navigasyon", "nasıl giderim", "nasil giderim", "rotası", "rotasi"
        ]) {
            let target = normalized.contains("apple") ? "apple_maps" : "google_maps"
            let mapFillers: Set<String> = [
                "google", "apple", "harita", "haritada", "haritalar", "haritalarda",
                "yol", "tarifi", "navigasyon", "nerede", "nasıl", "nasil", "giderim",
                "aç", "ac", "göster", "goster", "bul", "rotası", "rotasi", "lütfen", "lutfen"
            ]
            let cleanQuery = tokens.filter { !mapFillers.contains($0) }.joined(separator: " ")
            return AppActionPayload(
                action: .maps,
                targetApp: target,
                query: cleanQuery.isEmpty ? original : cleanQuery,
                rawCommand: original
            )
        }

        // 4. Phone Call ("ara", "telefon et", "arama yap")
        if matchesAny(normalized, patterns: ["telefon et", "arama yap"])
            || tokens.last == "ara"
            || normalized.contains("yi ara") || normalized.contains("yı ara") || normalized.contains("yu ara") || normalized.contains("yü ara") {
            let callFillers: Set<String> = ["ara", "telefon", "et", "arama", "yap", "numarayı", "numarayi", "numarasını", "numarasini"]
            let cleanContact = tokens.filter { !callFillers.contains($0) }.joined(separator: " ")
            return AppActionPayload(
                action: .phoneCall,
                targetApp: "phone",
                query: cleanContact.isEmpty ? original : cleanContact,
                contact: cleanContact.isEmpty ? original : cleanContact,
                rawCommand: original
            )
        }

        // 5. Alarm / Timer
        if matchesAny(normalized, patterns: ["alarm kur", "alarmı kur", "alarm", "zamanlayıcı", "hatırlatıcı", "hatırlat"]) {
            return AppActionPayload(
                action: .alarm,
                targetApp: "clock",
                query: original,
                rawCommand: original
            )
        }

        // 6. Notes
        if matchesAny(normalized, patterns: ["not al", "not ekle", "notlara kaydet", "not oluştur", "not olustur"]) {
            let noteFillers: Set<String> = ["not", "notlara", "al", "ekle", "kaydet", "oluştur", "olustur"]
            let body = tokens.filter { !noteFillers.contains($0) }.joined(separator: " ")
            return AppActionPayload(
                action: .notes,
                targetApp: "notes",
                query: body.isEmpty ? original : body,
                rawCommand: original
            )
        }

        // 7. Smart Home
        if matchesAny(normalized, patterns: [
            "ışıkları", "isiklari", "ışığı", "isigi", "lambayı", "lambayi",
            "klimayı", "klimayi", "akıllı ev", "akilli ev", "prizi", "perdeyi"
        ]) {
            return AppActionPayload(
                action: .smartHome,
                targetApp: "homekit",
                query: original,
                rawCommand: original
            )
        }

        return nil
    }

    private func matchesAny(_ text: String, patterns: [String]) -> Bool {
        patterns.contains { text.contains($0) }
    }
}
