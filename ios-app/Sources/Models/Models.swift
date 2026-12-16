import Foundation
import UIKit

// MARK: - AI Provider

enum AIProvider: String, CaseIterable, Identifiable, Codable {
    case gemini = "gemini"
    case chatgpt = "chatgpt"
    case claude = "claude"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini: return "Gemini"
        case .chatgpt: return "ChatGPT"
        case .claude: return "Claude"
        case .custom: return "Özel AI"
        }
    }

    var shortBadge: String {
        switch self {
        case .gemini: return "Gemini"
        case .chatgpt: return "ChatGPT"
        case .claude: return "Claude"
        case .custom: return "Özel"
        }
    }

    var systemIcon: String {
        switch self {
        case .gemini: return "sparkles"
        case .chatgpt: return "bubble.left.and.text.bubble.right.fill"
        case .claude: return "brain.head.profile"
        case .custom: return "cpu.fill"
        }
    }
}

// MARK: - BLE Connection & Device Status

enum BLEConnectionState: Equatable {
    case poweredOff
    case unauthorized
    case scanning
    case connecting
    case connected
    case disconnected
    case reconnecting

    var label: String {
        switch self {
        case .poweredOff: return "Bluetooth Kapalı"
        case .unauthorized: return "Bluetooth İzni Yok"
        case .scanning: return "Kerem_Meta_BLE Aranıyor..."
        case .connecting: return "Bağlanıyor..."
        case .connected: return "Bağlı (Kerem_Meta_BLE)"
        case .disconnected: return "Bağlantı Kesildi"
        case .reconnecting: return "Yeniden Bağlanıyor..."
        }
    }

    var isConnected: Bool {
        self == .connected
    }
}

struct DeviceStatus: Equatable {
    var batteryPercent: Int? = nil
    var statusTitle: String = "Hazır"
    var statusDetail: String = "Gözlük olayı bekleniyor"
    var isRecordingVideo: Bool = false
    var isWiFiGalleryActive: Bool = false
    var lastEventCode: UInt8? = nil
    var lastEventDate: Date? = nil
}

// MARK: - Conversation Feed

enum ConversationRole: String {
    case user
    case assistant
    case system
}

struct ConversationEntry: Identifiable {
    let id = UUID()
    let timestamp: Date
    let role: ConversationRole
    let text: String
    let image: UIImage?
    let providerBadge: String?
    let actionBadge: String?

    init(
        timestamp: Date = Date(),
        role: ConversationRole,
        text: String,
        image: UIImage? = nil,
        providerBadge: String? = nil,
        actionBadge: String? = nil
    ) {
        self.timestamp = timestamp
        self.role = role
        self.text = text
        self.image = image
        self.providerBadge = providerBadge
        self.actionBadge = actionBadge
    }
}

// MARK: - AppBridge & Shortcut JSON Payload

enum AppActionType: String, Codable {
    case aiQuery = "ai_query"
    case aiVision = "ai_vision"
    case whatsapp = "whatsapp"
    case phoneCall = "phone_call"
    case spotify = "spotify"
    case maps = "maps"
    case alarm = "alarm"
    case notes = "notes"
    case smartHome = "smart_home"
    case systemShortcut = "system_shortcut"
}

struct AppActionPayload: Codable {
    let version: Int
    let action: AppActionType
    let targetApp: String
    let provider: String?
    let query: String
    let contact: String?
    let message: String?
    let rawCommand: String
    let hasImage: Bool
    let timestamp: String

    enum CodingKeys: String, CodingKey {
        case version
        case action
        case targetApp = "target_app"
        case provider
        case query
        case contact
        case message
        case rawCommand = "raw_command"
        case hasImage = "has_image"
        case timestamp
    }

    init(
        action: AppActionType,
        targetApp: String,
        provider: String? = nil,
        query: String,
        contact: String? = nil,
        message: String? = nil,
        rawCommand: String,
        hasImage: Bool = false
    ) {
        self.version = 1
        self.action = action
        self.targetApp = targetApp
        self.provider = provider
        self.query = query
        self.contact = contact
        self.message = message
        self.rawCommand = rawCommand
        self.hasImage = hasImage
        self.timestamp = ISO8601DateFormatter().string(from: Date())
    }

    func toJSONString() -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Intent Classification

enum JarvisIntent {
    case glassesPhoto
    case glassesVideoToggle
    case glassesGallery(enable: Bool)
    case visualAI(prompt: String, provider: AIProvider, isTemporaryOverride: Bool)
    case appAction(AppActionPayload)
    case aiChat(prompt: String, provider: AIProvider, isTemporaryOverride: Bool)
    /// Yalnızca "Hey Jarvis" gibi içeriksiz komut: hiçbir uygulama açılmaz
    case ignored(reason: String)
}

// MARK: - Live Diagnostic Model

enum CommandSource: String, Equatable {
    case voice = "Duyulan"
    case typed = "Yazılan"
    case system = "Test"
}

struct CommandDiagnostic: Equatable {
    let timestamp: Date
    let source: CommandSource
    let inputText: String
    let detectedTargetApp: String
    let detectedQuery: String
    let openedURL: String
    let succeeded: Bool
    let statusDetail: String

    init(
        timestamp: Date = Date(),
        source: CommandSource = .system,
        inputText: String,
        detectedTargetApp: String,
        detectedQuery: String,
        openedURL: String,
        succeeded: Bool,
        statusDetail: String
    ) {
        self.timestamp = timestamp
        self.source = source
        self.inputText = inputText
        self.detectedTargetApp = detectedTargetApp
        self.detectedQuery = detectedQuery
        self.openedURL = openedURL
        self.succeeded = succeeded
        self.statusDetail = statusDetail
    }
}

// MARK: - Wi-Fi Gallery Media Item

struct GalleryMediaItem: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let urlString: String
    let isVideo: Bool
    let sizeBytes: Int?

    init(name: String, urlString: String, isVideo: Bool, sizeBytes: Int? = nil) {
        self.id = urlString
        self.name = name
        self.urlString = urlString
        self.isVideo = isVideo
        self.sizeBytes = sizeBytes
    }
}
