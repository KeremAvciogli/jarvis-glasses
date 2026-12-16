import Foundation

struct IntentRouter {
    private static let trLocale = Locale(identifier: "tr_TR")

    /// Classifies a Turkish voice command into a concrete `JarvisIntent`.
    /// Supports temporary per-request AI provider overrides without changing `defaultProvider`.
    func route(command rawCommand: String, defaultProvider: AIProvider) -> JarvisIntent {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.lowercased(with: Self.trLocale)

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

        if matchesAny(normalized, patterns: ["galeriyi aç", "galeriyi ac", "wifi galeri aç", "wi-fi galeri aç"]) {
            return .glassesGallery(enable: true)
        }

        if matchesAny(normalized, patterns: ["galeriyi kapat", "wifi galeri kapat", "wi-fi galeri kapat"]) {
            return .glassesGallery(enable: false)
        }

        // 2. Detect temporary one-shot AI provider override (does NOT mutate defaultProvider)
        let (effectiveProvider, cleanedPrompt, isTemporaryOverride) = extractProviderOverride(
            original: trimmed,
            normalized: normalized,
            defaultProvider: defaultProvider
        )
        let cleanedNormalized = cleanedPrompt.lowercased(with: Self.trLocale)

        // 3. Visual AI commands (BLE 0x10 frame capture -> effective AI)
        if matchesAny(cleanedNormalized, patterns: [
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

        // 4. Phone & System App Actions (via AppBridge -> Jarvis_Router / URL Schemes)
        if let appPayload = detectAppAction(original: trimmed, normalized: normalized) {
            return .appAction(appPayload)
        }

        // 5. General AI query routed to effective provider (default or temporary override)
        return .aiChat(
            prompt: cleanedPrompt.isEmpty ? trimmed : cleanedPrompt,
            provider: effectiveProvider,
            isTemporaryOverride: isTemporaryOverride
        )
    }

    // MARK: - One-Shot AI Provider Override Detection

    private func extractProviderOverride(
        original: String,
        normalized: String,
        defaultProvider: AIProvider
    ) -> (AIProvider, String, Bool) {
        let providerTriggers: [(AIProvider, [String])] = [
            (.claude, [
                "claude kullanarak", "claude ile", "claude'a sor", "claudea sor", "claude'ye sor",
                "claude sor", "claude'dan", "claude"
            ]),
            (.chatgpt, [
                "chatgpt kullanarak", "chatgpt ile", "chatgpt'ye sor", "chatgpt ye sor",
                "chat gpt kullanarak", "chat gpt ile", "chat gpt'ye sor", "chat gpt", "chatgpt"
            ]),
            (.gemini, [
                "gemini kullanarak", "gemini ile", "gemini'ye sor", "gemini ye sor",
                "gemini'a sor", "gemini sor", "gemini"
            ]),
            (.custom, [
                "özel ai kullanarak", "ozel ai kullanarak", "özel ai ile", "ozel ai ile",
                "özel ai'a sor", "özel modele sor", "kendi modelime sor", "özel ai"
            ])
        ]

        for (provider, keywords) in providerTriggers {
            for keyword in keywords {
                if let range = normalized.range(of: keyword) {
                    var stripped = original
                    // Remove matching trigger phrase safely if lengths align
                    let startOffset = normalized.distance(from: normalized.startIndex, to: range.lowerBound)
                    let length = normalized.distance(from: range.lowerBound, to: range.upperBound)
                    if startOffset + length <= stripped.count {
                        let startIdx = stripped.index(stripped.startIndex, offsetBy: startOffset)
                        let endIdx = stripped.index(startIdx, offsetBy: length)
                        stripped.removeSubrange(startIdx..<endIdx)
                    }
                    stripped = stripped.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                    return (provider, stripped.isEmpty ? original : stripped, provider != defaultProvider)
                }
            }
        }

        return (defaultProvider, original, false)
    }

    // MARK: - Phone App Action Detection

    private func detectAppAction(original: String, normalized: String) -> AppActionPayload? {
        // WhatsApp
        if matchesAny(normalized, patterns: ["whatsapp", "mesaj gönder", "mesaj gonder", "mesaj at"]) {
            return AppActionPayload(
                action: .whatsapp,
                targetApp: "whatsapp",
                query: original,
                contact: extractContactHint(from: original),
                message: original,
                rawCommand: original
            )
        }

        // Phone Call
        if matchesAny(normalized, patterns: ["telefon et", "arama yap"]) || normalized.hasSuffix(" ara") || normalized.contains("yı ara") || normalized.contains("yi ara") || normalized.contains("yu ara") || normalized.contains("yü ara") {
            return AppActionPayload(
                action: .phoneCall,
                targetApp: "phone",
                query: original,
                contact: extractContactHint(from: original),
                rawCommand: original
            )
        }

        // Spotify / Music
        if matchesAny(normalized, patterns: ["spotify", "müzik aç", "muzik ac", "şarkı çal", "sarki cal", "şarkı aç", "sarki ac"]) {
            let query = removeKeywords(from: original, keywords: ["spotify'da", "spotifyda", "spotify", "müzik aç", "şarkı çal", "çal", "aç"])
            return AppActionPayload(
                action: .spotify,
                targetApp: "spotify",
                query: query,
                rawCommand: original
            )
        }

        // Maps / Navigation
        if matchesAny(normalized, patterns: ["harita", "yol tarifi", "navigasyon", "nasıl giderim", "nasil giderim", "rotası"]) {
            let target = normalized.contains("google") ? "google_maps" : "apple_maps"
            let query = removeKeywords(from: original, keywords: [
                "google haritalar", "apple haritalar", "haritalar", "harita",
                "yol tarifi", "navigasyon", "nasıl giderim", "nasil giderim", "aç", "göster"
            ])
            return AppActionPayload(
                action: .maps,
                targetApp: target,
                query: query,
                rawCommand: original
            )
        }

        // Alarm / Timer
        if matchesAny(normalized, patterns: ["alarm kur", "alarmı kur", "alarm", "zamanlayıcı", "hatırlatıcı", "hatırlat"]) {
            return AppActionPayload(
                action: .alarm,
                targetApp: "clock",
                query: original,
                rawCommand: original
            )
        }

        // Notes
        if matchesAny(normalized, patterns: ["not al", "not ekle", "notlara kaydet", "not oluştur", "not olustur"]) {
            let noteBody = removeKeywords(from: original, keywords: ["not al", "not ekle", "notlara kaydet", "not oluştur", "not olustur"])
            return AppActionPayload(
                action: .notes,
                targetApp: "notes",
                query: noteBody.isEmpty ? original : noteBody,
                rawCommand: original
            )
        }

        // Smart Home / HomeKit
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

    // MARK: - String Helpers

    private func matchesAny(_ text: String, patterns: [String]) -> Bool {
        patterns.contains { text.contains($0) }
    }

    private func removeKeywords(from text: String, keywords: [String]) -> String {
        var result = text
        for keyword in keywords {
            result = result.replacingOccurrences(of: keyword, with: "", options: [.caseInsensitive])
        }
        return result.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
    }

    private func extractContactHint(from text: String) -> String? {
        let words = text.split(separator: " ").map(String.init)
        return words.first
    }
}
