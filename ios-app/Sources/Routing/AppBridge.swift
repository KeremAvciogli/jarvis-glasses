import Foundation
import UIKit
import UniformTypeIdentifiers

@MainActor
final class AppBridge {
    /// Triggers the master iOS Shortcut (`Jarvis_Router`) with a JSON payload in `input=text`.
    @discardableResult
    func runMasterShortcut(
        payload: AppActionPayload,
        shortcutName: String,
        attachedImage: UIImage? = nil
    ) -> Bool {
        if let image = attachedImage {
            UIPasteboard.general.image = image
        }

        guard let jsonString = payload.toJSONString() else {
            return false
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
            return false
        }

        UIApplication.shared.open(url, options: [:], completionHandler: nil)
        return true
    }

    /// Executes an app action.
    /// - When `useDirectAppBridge == true` (default): opens native app URL Schemes / web fallbacks directly without calling `Jarvis_Router`.
    /// - When `useDirectAppBridge == false`: delegates to `Jarvis_Router` iOS Shortcut.
    func execute(
        payload: AppActionPayload,
        shortcutName: String,
        useDirectAppBridge: Bool = true,
        attachedImage: UIImage? = nil
    ) -> String {
        if useDirectAppBridge {
            return executeDirect(payload: payload, attachedImage: attachedImage)
        } else {
            return executeViaShortcut(payload: payload, shortcutName: shortcutName, attachedImage: attachedImage)
        }
    }

    // MARK: - Direct Native URL Scheme Mode (Sıfır Kurulum / Kestirmesiz)

    private func executeDirect(payload: AppActionPayload, attachedImage: UIImage?) -> String {
        switch payload.action {
        case .aiQuery, .aiVision:
            let provider = (payload.provider ?? payload.targetApp).lowercased()
            copyPromptAndImageToClipboard(text: payload.query, image: attachedImage)

            let appScheme: String
            let webFallback: String
            let displayName: String

            switch provider {
            case "chatgpt":
                appScheme = "chatgpt://"
                webFallback = "https://chatgpt.com"
                displayName = "ChatGPT"
            case "claude":
                appScheme = "claude://"
                webFallback = "https://claude.ai"
                displayName = "Claude"
            default:
                appScheme = "googlegemini://"
                webFallback = "https://gemini.google.com/app"
                displayName = "Gemini"
            }

            let openedNative = openURLWithFallback(primary: appScheme, fallback: webFallback)
            let mediaNote = attachedImage != nil ? "Görüntü ve soru panoya kopyalandı" : "Soru panoya kopyalandı"
            if openedNative {
                return "\(mediaNote). \(displayName) uygulaması açılıyor, yapıştırıp gönderebilirsiniz."
            } else {
                return "\(mediaNote). \(displayName) web sayfası açılıyor, yapıştırıp gönderebilirsiniz."
            }

        case .spotify:
            let q = payload.query.trimmingCharacters(in: .whitespacesAndNewlines)
            let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? q
            let primary = "spotify:search:\(encoded)"
            let fallback = "https://open.spotify.com/search/\(encoded)"
            _ = openURLWithFallback(primary: primary, fallback: fallback)
            return "Spotify'da \"\(q)\" aranıyor."

        case .whatsapp:
            let text = (payload.message ?? payload.query).trimmingCharacters(in: .whitespacesAndNewlines)
            let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
            let urlString = "whatsapp://send?text=\(encoded)"
            if let url = URL(string: urlString), UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
                return "WhatsApp mesaj ekranı açılıyor."
            }
            return "WhatsApp uygulaması bu telefonda bulunamadı."

        case .phoneCall:
            let source = payload.contact ?? payload.query
            let digits = source.filter { $0.isNumber || $0 == "+" }
            if digits.count >= 3, let telURL = URL(string: "tel://\(digits)") {
                UIApplication.shared.open(telURL)
                return "\(digits) numarası aranıyor."
            }
            return "Doğrudan arama için telefon numarası söyleyin veya Ayarlar'dan Jarvis_Router kestirme modunu açın."

        case .maps:
            let q = payload.query.trimmingCharacters(in: .whitespacesAndNewlines)
            let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
            let primary = "comgooglemaps://?q=\(encoded)"
            let fallback = "maps://?q=\(encoded)"
            let openedGoogle = openURLWithFallback(primary: primary, fallback: fallback)
            return openedGoogle
                ? "Google Haritalar'da \"\(q)\" açılıyor."
                : "Apple Haritalar'da \"\(q)\" açılıyor."

        case .alarm, .notes, .smartHome, .systemShortcut:
            return "Bu sistem komutu (\(payload.targetApp)) kestirmesiz doğrudan modda desteklenmiyor. İsterseniz Ayarlar'dan Jarvis_Router Kestirme modunu açabilirsiniz."
        }
    }

    // MARK: - Shortcut Mode (`Jarvis_Router`)

    private func executeViaShortcut(
        payload: AppActionPayload,
        shortcutName: String,
        attachedImage: UIImage?
    ) -> String {
        switch payload.action {
        case .spotify:
            let encoded = payload.query.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? payload.query
            if !payload.query.isEmpty,
               let url = URL(string: "spotify:search:\(encoded)"),
               UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
                return "Spotify'da \"\(payload.query)\" açılıyor."
            }
            _ = runMasterShortcut(payload: payload, shortcutName: shortcutName)
            return "Spotify komutu \(shortcutName) kestirmesine iletildi."

        case .maps:
            let encoded = payload.query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? payload.query
            if !payload.query.isEmpty {
                if payload.targetApp == "google_maps",
                   let gmapsURL = URL(string: "comgooglemaps://?q=\(encoded)"),
                   UIApplication.shared.canOpenURL(gmapsURL) {
                    UIApplication.shared.open(gmapsURL)
                    return "Google Haritalar'da \"\(payload.query)\" açılıyor."
                }
                if let appleMapsURL = URL(string: "maps://?q=\(encoded)") {
                    UIApplication.shared.open(appleMapsURL)
                    return "Apple Haritalar'da \"\(payload.query)\" açılıyor."
                }
            }
            _ = runMasterShortcut(payload: payload, shortcutName: shortcutName)
            return "Harita komutu \(shortcutName) kestirmesine iletildi."

        case .phoneCall:
            if let contact = payload.contact {
                let digits = contact.filter { $0.isNumber || $0 == "+" }
                if digits.count >= 3, let telURL = URL(string: "tel://\(digits)") {
                    UIApplication.shared.open(telURL)
                    return "\(digits) aranıyor."
                }
            }
            _ = runMasterShortcut(payload: payload, shortcutName: shortcutName)
            return "Arama komutu \(shortcutName) kestirmesine iletildi."

        case .whatsapp, .alarm, .notes, .smartHome, .systemShortcut:
            _ = runMasterShortcut(payload: payload, shortcutName: shortcutName)
            return "\(payload.targetApp) aksiyonu \(shortcutName) kestirmesine gönderildi."

        case .aiQuery, .aiVision:
            _ = runMasterShortcut(
                payload: payload,
                shortcutName: shortcutName,
                attachedImage: attachedImage
            )
            let providerLabel = payload.provider?.capitalized ?? "AI"
            if attachedImage != nil {
                return "Kare panoya kopyalandı ve \(providerLabel) görsel isteği \(shortcutName) kestirmesine gönderildi."
            }
            return "\(providerLabel) isteği \(shortcutName) kestirmesine gönderildi."
        }
    }

    // MARK: - Helpers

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

    @discardableResult
    private func openURLWithFallback(primary: String, fallback: String) -> Bool {
        if let primaryURL = URL(string: primary), UIApplication.shared.canOpenURL(primaryURL) {
            UIApplication.shared.open(primaryURL, options: [:], completionHandler: nil)
            return true
        }
        if let fallbackURL = URL(string: fallback) {
            UIApplication.shared.open(fallbackURL, options: [:], completionHandler: nil)
        }
        return false
    }
}
