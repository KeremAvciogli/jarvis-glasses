import Foundation
import UIKit
import UniformTypeIdentifiers

struct BridgeExecutionResult {
    let summary: String
    let openedURL: String
    let succeeded: Bool
    let statusDetail: String
}

@MainActor
final class AppBridge {
    /// Triggers the master iOS Shortcut (`Jarvis_Router`) with a JSON payload in `input=text`.
    func runMasterShortcut(
        payload: AppActionPayload,
        shortcutName: String,
        attachedImage: UIImage? = nil
    ) async -> (url: String, succeeded: Bool) {
        if let image = attachedImage {
            UIPasteboard.general.image = image
        }

        guard let jsonString = payload.toJSONString() else {
            return ("", false)
        }

        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [
            URLQueryItem(name: "name", value: shortcutName.isEmpty ? "Jarvis_Router" : shortcutName),
            URLQueryItem(name: "input", value: "text"),
            URLQueryItem(name: "text", value: jsonString)
        ]

        guard let url = components.url else {
            return ("", false)
        }

        let ok = await UIApplication.shared.open(url)
        return (url.absoluteString, ok)
    }

    /// Executes an app action on `@MainActor`, awaiting `UIApplication.shared.open(url)` and recording exact `Bool` result.
    func execute(
        payload: AppActionPayload,
        shortcutName: String,
        useDirectAppBridge: Bool = true,
        attachedImage: UIImage? = nil
    ) async -> BridgeExecutionResult {
        // iOS, arka plandaki bir uygulamanın başka uygulama açmasına izin vermez (open() false döner).
        // Gözlükten gelen "Hey Jarvis" ekran kilitliyken/arka plandayken geldiyse bunu açıkça raporla.
        guard UIApplication.shared.applicationState == .active else {
            return BridgeExecutionResult(
                summary: "KeremMeta arka planda olduğu için iOS başka uygulama açmaya izin vermedi. Uygulamayı öne alıp tekrar deneyin.",
                openedURL: "-",
                succeeded: false,
                statusDetail: "Hata: Uygulama arka planda (iOS kısıtı)"
            )
        }
        if useDirectAppBridge {
            return await executeDirect(payload: payload, attachedImage: attachedImage)
        } else {
            return await executeViaShortcut(payload: payload, shortcutName: shortcutName, attachedImage: attachedImage)
        }
    }

    // MARK: - Direct Native URL Scheme Mode (Sıfır Kurulum / Kestirmesiz)

    private func executeDirect(payload: AppActionPayload, attachedImage: UIImage?) async -> BridgeExecutionResult {
        switch payload.action {
        case .aiQuery, .aiVision:
            let provider = (payload.provider ?? payload.targetApp).lowercased()
            copyPromptAndImageToClipboard(text: payload.query, image: attachedImage)

            let appScheme: String
            let webFallback: String
            let displayName: String
            let prompt = payload.query.trimmingCharacters(in: .whitespacesAndNewlines)
            let promptQuery = prompt.isEmpty ? "" : "?q=\(encodeForURLQuery(prompt))"

            switch provider {
            case "chatgpt":
                appScheme = "chatgpt://"
                webFallback = "https://chatgpt.com/\(promptQuery)"  // web'de soru hazır doldurulur
                displayName = "ChatGPT"
            case "claude":
                appScheme = "claude://"
                webFallback = "https://claude.ai/new\(promptQuery)"
                displayName = "Claude"
            default:
                appScheme = "googlegemini://"
                webFallback = "https://gemini.google.com/app"
                displayName = "Gemini"
            }

            let openResult = await openPrimaryOrFallback(primary: appScheme, fallback: webFallback)
            let mediaNote = attachedImage != nil ? "Görüntü ve soru panoya kopyalandı" : "Soru panoya kopyalandı"
            if openResult.succeeded {
                let targetDesc = openResult.usedFallback ? "\(displayName) web sayfası" : "\(displayName) uygulaması"
                return BridgeExecutionResult(
                    summary: "\(mediaNote). \(targetDesc) açılıyor.",
                    openedURL: openResult.openedURL,
                    succeeded: true,
                    statusDetail: openResult.usedFallback ? "Başarılı (Web fallback)" : "Başarılı (Native)"
                )
            } else {
                return BridgeExecutionResult(
                    summary: "\(displayName) açılamadı.",
                    openedURL: openResult.openedURL,
                    succeeded: false,
                    statusDetail: "Hata: URL açılamadı"
                )
            }

        case .spotify:
            let q = payload.query.trimmingCharacters(in: .whitespacesAndNewlines)
            let primary: String
            let fallback: String
            if q.isEmpty {
                primary = "spotify://"
                fallback = "https://open.spotify.com"
            } else {
                let encoded = encodeForURLPath(q)
                primary = "spotify:search:\(encoded)"
                fallback = "https://open.spotify.com/search/\(encoded)"
            }

            let openResult = await openPrimaryOrFallback(primary: primary, fallback: fallback)
            if openResult.succeeded {
                let msg = q.isEmpty ? "Spotify açılıyor." : "Spotify'da \"\(q)\" açılıyor."
                return BridgeExecutionResult(
                    summary: msg,
                    openedURL: openResult.openedURL,
                    succeeded: true,
                    statusDetail: openResult.usedFallback ? "Başarılı (Spotify Web)" : "Başarılı (Spotify App)"
                )
            } else {
                return BridgeExecutionResult(
                    summary: "Spotify açılamadı.",
                    openedURL: openResult.openedURL,
                    succeeded: false,
                    statusDetail: "Hata: Spotify URL açılamadı"
                )
            }

        case .whatsapp:
            let text = (payload.message ?? payload.query).trimmingCharacters(in: .whitespacesAndNewlines)
            let encoded = encodeForURLQuery(text)
            let primary = "whatsapp://send?text=\(encoded)"
            let fallback = "https://wa.me/?text=\(encoded)"
            let openResult = await openPrimaryOrFallback(primary: primary, fallback: fallback)
            return BridgeExecutionResult(
                summary: openResult.succeeded ? "WhatsApp mesaj ekranı açılıyor." : "WhatsApp açılamadı.",
                openedURL: openResult.openedURL,
                succeeded: openResult.succeeded,
                statusDetail: openResult.succeeded ? "Başarılı" : "Hata: WhatsApp açılamadı"
            )

        case .phoneCall:
            let source = payload.contact ?? payload.query
            let digits = source.filter { $0.isNumber || $0 == "+" }
            if digits.count >= 3, let telURL = URL(string: "tel://\(digits)") {
                let ok = await UIApplication.shared.open(telURL)
                return BridgeExecutionResult(
                    summary: ok ? "\(digits) numarası aranıyor." : "Arama başlatılamadı.",
                    openedURL: telURL.absoluteString,
                    succeeded: ok,
                    statusDetail: ok ? "Başarılı" : "Hata: tel:// açılamadı"
                )
            }
            return BridgeExecutionResult(
                summary: "Doğrudan arama için telefon numarası söyleyin veya Ayarlar'dan Jarvis_Router modunu açın.",
                openedURL: "-",
                succeeded: false,
                statusDetail: "Hata: Geçerli numara bulunamadı"
            )

        case .maps:
            let q = payload.query.trimmingCharacters(in: .whitespacesAndNewlines)
            let encoded = encodeForURLQuery(q)
            let primary = "comgooglemaps://?q=\(encoded)"
            let fallback = "maps://?q=\(encoded)"
            let openResult = await openPrimaryOrFallback(primary: primary, fallback: fallback)
            return BridgeExecutionResult(
                summary: openResult.succeeded
                    ? (openResult.usedFallback ? "Apple Haritalar'da \"\(q)\" açılıyor." : "Google Haritalar'da \"\(q)\" açılıyor.")
                    : "Harita uygulaması açılamadı.",
                openedURL: openResult.openedURL,
                succeeded: openResult.succeeded,
                statusDetail: openResult.succeeded ? (openResult.usedFallback ? "Başarılı (Apple Maps)" : "Başarılı (Google Maps)") : "Hata"
            )

        case .alarm, .notes, .smartHome, .systemShortcut:
            return BridgeExecutionResult(
                summary: "Bu sistem komutu (\(payload.targetApp)) kestirmesiz doğrudan modda desteklenmiyor. Ayarlar'dan Jarvis_Router modunu açabilirsiniz.",
                openedURL: "-",
                succeeded: false,
                statusDetail: "Doğrudan modda desteklenmiyor"
            )
        }
    }

    // MARK: - Shortcut Mode (`Jarvis_Router`)

    private func executeViaShortcut(
        payload: AppActionPayload,
        shortcutName: String,
        attachedImage: UIImage?
    ) async -> BridgeExecutionResult {
        let res = await runMasterShortcut(payload: payload, shortcutName: shortcutName, attachedImage: attachedImage)
        return BridgeExecutionResult(
            summary: res.succeeded
                ? "\(payload.targetApp) aksiyonu \(shortcutName) kestirmesine gönderildi."
                : "\(shortcutName) kestirmesi açılamadı.",
            openedURL: res.url.isEmpty ? "shortcuts://run-shortcut?name=\(shortcutName)" : res.url,
            succeeded: res.succeeded,
            statusDetail: res.succeeded ? "Başarılı (Jarvis_Router)" : "Hata: Kestirme açılamadı"
        )
    }

    // MARK: - Helpers

    private func openPrimaryOrFallback(primary: String, fallback: String) async -> (openedURL: String, succeeded: Bool, usedFallback: Bool) {
        if let primaryURL = URL(string: primary) {
            let opened = await UIApplication.shared.open(primaryURL)
            if opened {
                return (primary, true, false)
            }
        }
        if let fallbackURL = URL(string: fallback) {
            let opened = await UIApplication.shared.open(fallbackURL)
            return (fallback, opened, true)
        }
        return (primary, false, false)
    }

    private func encodeForURLPath(_ text: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/:?#[]@!$&'()*+,;=")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    private func encodeForURLQuery(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=?#")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    private func copyPromptAndImageToClipboard(text: String, image: UIImage?) {
        if let image = image, let jpegData = image.jpegData(compressionQuality: 0.85) {
            var item: [String: Any] = [
                UTType.jpeg.identifier: jpegData
            ]
            if !text.isEmpty {
                item[UTType.plainText.identifier] = text
            }
            UIPasteboard.general.setItems([item], options: [:])
        } else if !text.isEmpty {
            UIPasteboard.general.string = text
        }
    }
}
