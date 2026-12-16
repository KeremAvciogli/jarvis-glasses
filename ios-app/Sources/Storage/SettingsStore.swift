import Combine
import Foundation

@MainActor
final class SettingsStore: ObservableObject {
    private enum Keys {
        static let defaultAI = "keremmeta.defaultAI"
        static let useDirectAppBridge = "keremmeta.bridge.useDirectAppBridge"
        static let customAIBaseURL = "keremmeta.customAI.baseURL"
        static let customAIModel = "keremmeta.customAI.model"
        static let customAIAPIKeyAccount = "keremmeta.customAI.apiKey"
        static let shortcutName = "keremmeta.shortcut.name"
        static let galleryBaseURL = "keremmeta.gallery.baseURL"
        static let autoSpeak = "keremmeta.audio.autoSpeak"
    }

    @Published var defaultAIProvider: AIProvider {
        didSet {
            UserDefaults.standard.set(defaultAIProvider.rawValue, forKey: Keys.defaultAI)
        }
    }

    @Published var useDirectAppBridge: Bool {
        didSet {
            UserDefaults.standard.set(useDirectAppBridge, forKey: Keys.useDirectAppBridge)
        }
    }

    @Published var customAIBaseURL: String {
        didSet {
            UserDefaults.standard.set(customAIBaseURL, forKey: Keys.customAIBaseURL)
        }
    }

    @Published var customAIModel: String {
        didSet {
            UserDefaults.standard.set(customAIModel, forKey: Keys.customAIModel)
        }
    }

    @Published var customAIAPIKey: String {
        didSet {
            // Her tuş vuruşunda ana iş parçacığında Keychain silme+yazma yapma: 0.6 sn sonra bir kez kaydet
            keychainSaveTask?.cancel()
            let value = customAIAPIKey
            keychainSaveTask = Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard !Task.isCancelled else { return }
                KeychainHelper.save(value, forAccount: Keys.customAIAPIKeyAccount)
            }
        }
    }
    private var keychainSaveTask: Task<Void, Never>?

    @Published var shortcutName: String {
        didSet {
            UserDefaults.standard.set(shortcutName, forKey: Keys.shortcutName)
        }
    }

    @Published var galleryBaseURL: String {
        didSet {
            UserDefaults.standard.set(galleryBaseURL, forKey: Keys.galleryBaseURL)
        }
    }

    @Published var autoSpeakResponses: Bool {
        didSet {
            UserDefaults.standard.set(autoSpeakResponses, forKey: Keys.autoSpeak)
        }
    }

    init() {
        let savedProvider = UserDefaults.standard.string(forKey: Keys.defaultAI) ?? AIProvider.gemini.rawValue
        self.defaultAIProvider = AIProvider(rawValue: savedProvider) ?? .gemini

        if UserDefaults.standard.object(forKey: Keys.useDirectAppBridge) == nil {
            self.useDirectAppBridge = true
        } else {
            self.useDirectAppBridge = UserDefaults.standard.bool(forKey: Keys.useDirectAppBridge)
        }

        self.customAIBaseURL = UserDefaults.standard.string(forKey: Keys.customAIBaseURL)
            ?? "https://api.openai.com/v1"
        self.customAIModel = UserDefaults.standard.string(forKey: Keys.customAIModel)
            ?? "gpt-4o-mini"
        self.customAIAPIKey = KeychainHelper.read(forAccount: Keys.customAIAPIKeyAccount)

        self.shortcutName = UserDefaults.standard.string(forKey: Keys.shortcutName)
            ?? "Jarvis_Router"
        self.galleryBaseURL = UserDefaults.standard.string(forKey: Keys.galleryBaseURL)
            ?? "http://192.168.4.1"

        if UserDefaults.standard.object(forKey: Keys.autoSpeak) == nil {
            self.autoSpeakResponses = true
        } else {
            self.autoSpeakResponses = UserDefaults.standard.bool(forKey: Keys.autoSpeak)
        }
    }
}
