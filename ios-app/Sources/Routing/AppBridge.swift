import Foundation
import UIKit

@MainActor
final class AppBridge {
    /// Triggers the master iOS Shortcut (`Jarvis_Router`) with a JSON payload in `input=text`.
    /// When `attachedImage` is provided (e.g. for Gemini/ChatGPT/Claude vision flows), it is placed on the system clipboard
    /// immediately before launching the Shortcut so the Shortcut can read it via "Get Clipboard".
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

    /// Executes an app action using direct URL scheme where safe/immediate, or delegates to `Jarvis_Router` for rich actions.
    func execute(
        payload: AppActionPayload,
        shortcutName: String,
        attachedImage: UIImage? = nil
    ) -> String {
        switch payload.action {
        case .spotify:
            if !payload.query.isEmpty,
               let encoded = payload.query.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
               let url = URL(string: "spotify:search:\(encoded)"),
               UIApplication.shared.canOpenURL(url) {
                UIApplication.shared.open(url)
                return "Spotify'da \"\(payload.query)\" açılıyor."
            }
            _ = runMasterShortcut(payload: payload, shortcutName: shortcutName)
            return "Spotify komutu \(shortcutName) kestirmesine iletildi."

        case .maps:
            if !payload.query.isEmpty,
               let encoded = payload.query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
                if payload.targetApp == "google_maps",
                   let gmapsURL = URL(string: "comgooglemaps://?daddr=\(encoded)&directionsmode=driving"),
                   UIApplication.shared.canOpenURL(gmapsURL) {
                    UIApplication.shared.open(gmapsURL)
                    return "Google Haritalar'da \"\(payload.query)\" rotası açılıyor."
                }
                if let appleMapsURL = URL(string: "maps://?daddr=\(encoded)") {
                    UIApplication.shared.open(appleMapsURL)
                    return "Apple Haritalar'da \"\(payload.query)\" rotası açılıyor."
                }
            }
            _ = runMasterShortcut(payload: payload, shortcutName: shortcutName)
            return "Harita komutu \(shortcutName) kestirmesine iletildi."

        case .phoneCall:
            // If contact is purely numeric, call directly via tel://; otherwise let Jarvis_Router resolve contact name.
            if let contact = payload.contact {
                let digits = contact.filter { $0.isNumber || $0 == "+" }
                if digits.count >= 7, let telURL = URL(string: "tel://\(digits)") {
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
}
