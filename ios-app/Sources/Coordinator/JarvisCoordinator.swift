import Combine
import Foundation
import UIKit

enum SetupStepState {
    case pending
    case running
    case success
    case warning
}

struct SetupStepStatus: Identifiable {
    let id = UUID()
    let title: String
    var state: SetupStepState
    var detail: String
}

@MainActor
final class JarvisCoordinator: ObservableObject {
    var bleManager: BLEManager
    var speechManager: SpeechManager
    var settings: SettingsStore

    private let router = IntentRouter()
    private let appBridge = AppBridge()
    private let customAIClient = CustomAIClient()

    @Published var entries: [ConversationEntry] = []
    @Published var isProcessingCommand: Bool = false
    @Published var activeTemporaryProvider: AIProvider? = nil
    @Published var setupSteps: [SetupStepStatus] = []
    @Published var isRunningOneTapSetup: Bool = false
    @Published var oneTapSetupCompleted: Bool = false

    private var cancellables = Set<AnyCancellable>()

    init(
        bleManager: BLEManager? = nil,
        speechManager: SpeechManager? = nil,
        settings: SettingsStore? = nil
    ) {
        self.bleManager = bleManager ?? BLEManager()
        self.speechManager = speechManager ?? SpeechManager()
        self.settings = settings ?? SettingsStore()

        bindCallbacks()
        appendEntry(
            role: .system,
            text: "KeremMeta hazır. \(BLEConstants.targetDeviceName) bağlantısı bekleniyor."
        )
    }

    private func bindCallbacks() {
        // Forward nested ObservableObject changes so SwiftUI views stay reactive
        bleManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        speechManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        settings.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        // BLE 0x01 ("Hey Jarvis") -> start live Turkish listening
        bleManager.onWakeWordReceived = { [weak self] in
            guard let self = self else { return }
            self.appendEntry(role: .system, text: "Hey Jarvis algılandı (BLE 0x01). Dinleniyor...", actionBadge: "0x01")
            self.speechManager.startListening()
        }

        // BLE 0x02 / 0x03 / 0x04 -> log status updates
        bleManager.onStatusEventReceived = { [weak self] event, _ in
            guard let self = self else { return }
            let hex = String(format: "0x%02X", event.rawValue)
            self.appendEntry(
                role: .system,
                text: "\(self.bleManager.deviceStatus.statusTitle): \(self.bleManager.deviceStatus.statusDetail)",
                actionBadge: hex
            )
        }

        bleManager.onErrorMessage = { [weak self] message in
            self?.appendEntry(role: .system, text: "BLE Uyarı: \(message)", actionBadge: "BLE")
        }

        speechManager.onFinalTranscript = { [weak self] transcript in
            guard let self = self else { return }
            Task {
                await self.handleSpokenCommand(transcript)
            }
        }

        speechManager.onError = { [weak self] message in
            self?.appendEntry(role: .system, text: message, actionBadge: "Ses")
        }
    }

    // MARK: - One-Tap Automatic Setup & Self-Test

    func runOneTapSetup() {
        guard !isRunningOneTapSetup else { return }
        Task {
            isRunningOneTapSetup = true
            oneTapSetupCompleted = false
            defer { isRunningOneTapSetup = false }

            setupSteps = [
                SetupStepStatus(title: "1. Mikrofon ve Türkçe Konuşma İzni", state: .running, detail: "İzinler isteniyor..."),
                SetupStepStatus(title: "2. BLE & Sanal Gözlük Bağlantısı", state: .pending, detail: "Bekleniyor"),
                SetupStepStatus(title: "3. Kestirmesiz Doğrudan Uygulama Köprüsü", state: .pending, detail: "Bekleniyor"),
                SetupStepStatus(title: "4. BLE JPEG + CRC-16 Protokol Testi", state: .pending, detail: "Bekleniyor"),
                SetupStepStatus(title: "5. Türkçe Sesli Onay", state: .pending, detail: "Bekleniyor")
            ]

            // Adım 1: Mikrofon & Konuşma Tanıma izinleri
            await speechManager.requestPermissions()
            if speechManager.microphoneAuthorized && speechManager.speechAuthorized {
                setupSteps[0].state = .success
                setupSteps[0].detail = "Mikrofon ve Türkçe konuşma tanıma hazır"
            } else {
                setupSteps[0].state = .warning
                setupSteps[0].detail = "Eksik izin var (Ayarlar'dan açabilirsiniz)"
            }

            // Adım 2: BLE başlat; fiziksel gözlük bağlı değilse Sanal Gözlük Modunu aç
            setupSteps[1].state = .running
            setupSteps[1].detail = "Kerem_Meta_BLE kontrol ediliyor..."
            bleManager.startAutoConnect()
            try? await Task.sleep(nanoseconds: 350_000_000)

            if bleManager.connectionState.isConnected {
                setupSteps[1].state = .success
                setupSteps[1].detail = "Fiziksel Kerem_Meta_BLE bağlı"
            } else {
                bleManager.isSimulationMode = true
                setupSteps[1].state = .success
                setupSteps[1].detail = "Fiziksel gözlük yok → Sanal Gözlük Modu açıldı"
            }

            // Adım 3: Kestirmesiz Doğrudan Mod aktif
            setupSteps[2].state = .running
            settings.useDirectAppBridge = true
            setupSteps[2].state = .success
            setupSteps[2].detail = "Doğrudan URL Scheme modu aktif (kestirme gerekmez)"

            // Adım 4: Örnek JPEG ile BLEImagePacketizer -> BLEImageAssembler -> CRC-16 doğrulaması
            setupSteps[3].state = .running
            setupSteps[3].detail = "Paketleme ve CRC-16 test ediliyor..."
            let sampleJPEG = BLEImagePacketizer.makeSampleSimulationJPEG()
            let packets = BLEImagePacketizer.packetize(jpegData: sampleJPEG, mtu: 247)
            let verifier = BLEImageAssembler()
            var verifiedResult: AssembledImageResult? = nil
            for pkt in packets {
                if case .completed(let res) = verifier.processPacket(pkt) {
                    verifiedResult = res
                }
            }
            if let res = verifiedResult, res.crcVerified {
                let crcHex = String(format: "0x%04X", res.crc16)
                setupSteps[3].state = .success
                setupSteps[3].detail = "\(res.receivedSize) B • \(res.packetCount) paket • CRC \(crcHex) OK"
            } else {
                setupSteps[3].state = .warning
                setupSteps[3].detail = "Protokol doğrulaması başarısız"
            }

            // Adım 5: Türkçe sesli onay
            setupSteps[4].state = .running
            let readyMessage = "Kerem Meta hazır, komut verebilirsin"
            speechManager.speak(readyMessage)
            setupSteps[4].state = .success
            setupSteps[4].detail = "\"\(readyMessage)\" seslendirildi"

            oneTapSetupCompleted = true
            appendEntry(
                role: .assistant,
                text: "Tek tıkla kurulum tamamlandı. \(readyMessage).",
                actionBadge: "Hazır"
            )
        }
    }

    // MARK: - User Actions (UI Buttons)

    func triggerHeyJarvisTest() {
        if speechManager.isListening {
            speechManager.stopListening(deliverIfNonEmpty: true)
        } else {
            appendEntry(role: .system, text: "Manuel \"Hey Jarvis Test\" başlatıldı. Konuşabilirsiniz.", actionBadge: "Test")
            speechManager.startListening()
        }
    }

    /// Sanal Gözlük Modu: Gerçek BLE `0x01` uyandırma paketini simüle ederek Speech -> IntentRouter -> Jarvis_Router akışını çalıştırır.
    func triggerSimulatedWakeWord() {
        if speechManager.isListening {
            speechManager.stopListening(deliverIfNonEmpty: true)
        } else {
            bleManager.simulateWakeWordEvent()
        }
    }

    /// Sanal Gözlük Modu: Örnek JPEG'i gerçek BLE `0x10` paketlerine bölüp CRC-16 doğrulamasıyla birleştirir, panoya kopyalar ve Jarvis_Router'a gönderir.
    func runSimulatedVisualAITest() {
        Task {
            isProcessingCommand = true
            defer { isProcessingCommand = false }

            let provider = settings.defaultAIProvider
            appendEntry(
                role: .system,
                text: "Sanal Görsel AI Testi (0x10): Örnek JPEG BLE paketlerine bölünüp CRC-16 doğrulamasından geçiriliyor...",
                providerBadge: provider.shortBadge,
                actionBadge: "Sim 0x10"
            )

            do {
                let frame = try await bleManager.requestVisualFrame()
                let crcHex = String(format: "0x%04X", frame.crc16)
                appendEntry(
                    role: .system,
                    text: "BLE paket birleştirme tamamlandı: \(frame.receivedSize) B, \(frame.packetCount) paket, CRC-16 \(crcHex) OK.",
                    actionBadge: "CRC OK"
                )

                let testPrompt = "Önümdeki görüntüde ne görüyorsun? Kısaca açıkla."
                if provider == .custom {
                    let answer = try await customAIClient.sendChatCompletion(
                        prompt: testPrompt,
                        jpegData: frame.jpegData,
                        baseURL: settings.customAIBaseURL,
                        model: settings.customAIModel,
                        apiKey: settings.customAIAPIKey
                    )
                    respond(answer, image: frame.image, providerBadge: provider.shortBadge, actionBadge: "Vision")
                } else {
                    let payload = AppActionPayload(
                        action: .aiVision,
                        targetApp: provider.rawValue,
                        provider: provider.rawValue,
                        query: testPrompt,
                        rawCommand: "Sanal Görsel AI Testi: önümdeki ne?",
                        hasImage: true
                    )
                    let summary = appBridge.execute(
                        payload: payload,
                        shortcutName: settings.shortcutName,
                        useDirectAppBridge: settings.useDirectAppBridge,
                        attachedImage: frame.image
                    )
                    respond(summary, image: frame.image, providerBadge: provider.shortBadge, actionBadge: settings.useDirectAppBridge ? "Doğrudan" : "Jarvis_Router")
                }
            } catch {
                appendEntry(role: .system, text: "Sanal Görsel AI testi başarısız: \(error.localizedDescription)", actionBadge: "Hata")
            }
        }
    }

    func captureInstantFrame() {
        Task {
            isProcessingCommand = true
            defer { isProcessingCommand = false }

            appendEntry(role: .system, text: "Anlık kare isteniyor (BLE 0x10)...", actionBadge: "0x10")
            do {
                let result = try await bleManager.requestVisualFrame()
                let crcHex = String(format: "0x%04X", result.crc16)
                appendEntry(
                    role: .assistant,
                    text: "Kare alındı (\(result.receivedSize) bayt, \(result.packetCount) paket, CRC-16 \(crcHex) doğrulandı).",
                    image: result.image,
                    actionBadge: "JPEG"
                )
            } catch {
                appendEntry(role: .system, text: "Kare alınamadı: \(error.localizedDescription)", actionBadge: "Hata")
            }
        }
    }

    func submitManualCommand(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        Task {
            await handleSpokenCommand(trimmed)
        }
    }

    func toggleWiFiGallery(enable: Bool) {
        let cmd: BLECommandCode = enable ? .enableWiFiGallery : .disableWiFiGallery
        let sent = bleManager.sendCommand(cmd)
        if sent {
            appendEntry(
                role: .system,
                text: enable ? "Wi-Fi Galeri Modu açıldı (0x13)." : "Wi-Fi Galeri Modu kapatıldı (0x14).",
                actionBadge: enable ? "0x13" : "0x14"
            )
        }
    }

    func testMasterShortcut() {
        let sample = AppActionPayload(
            action: .systemShortcut,
            targetApp: "jarvis_test",
            provider: settings.defaultAIProvider.rawValue,
            query: "KeremMeta Jarvis_Router bağlantı testi",
            rawCommand: "Jarvis test"
        )
        _ = appBridge.runMasterShortcut(payload: sample, shortcutName: settings.shortcutName)
        appendEntry(role: .system, text: "\(settings.shortcutName) kestirmesi test payload ile tetiklendi.", actionBadge: "Kestirme")
    }

    // MARK: - Core Intent Execution Pipeline

    func handleSpokenCommand(_ command: String) async {
        isProcessingCommand = true
        defer {
            isProcessingCommand = false
            activeTemporaryProvider = nil
        }

        appendEntry(role: .user, text: command)

        let intent = router.route(command: command, defaultProvider: settings.defaultAIProvider)

        switch intent {
        case .glassesPhoto:
            let sent = bleManager.sendCommand(.captureSDPhoto)
            let reply = sent
                ? "Fotoğraf çekiliyor."
                : "Gözlük bağlı olmadığı için fotoğraf komutu gönderilemedi."
            respond(reply, actionBadge: "0x11")

        case .glassesVideoToggle:
            let sent = bleManager.sendCommand(.toggleSDVideo)
            let reply = sent
                ? "Video kayıt durumu değiştirildi."
                : "Gözlük bağlı olmadığı için video komutu gönderilemedi."
            respond(reply, actionBadge: "0x12")

        case .glassesGallery(let enable):
            let sent = bleManager.sendCommand(enable ? .enableWiFiGallery : .disableWiFiGallery)
            let reply = sent
                ? (enable ? "Wi-Fi galeri modu açıldı." : "Wi-Fi galeri modu kapatıldı.")
                : "Gözlük bağlı olmadığı için galeri komutu gönderilemedi."
            respond(reply, actionBadge: enable ? "0x13" : "0x14")

        case .visualAI(let prompt, let provider, let isTemp):
            if isTemp { activeTemporaryProvider = provider }
            await executeVisualAI(prompt: prompt, rawCommand: command, provider: provider, isTemporary: isTemp)

        case .appAction(let payload):
            let statusText = appBridge.execute(
                payload: payload,
                shortcutName: settings.shortcutName,
                useDirectAppBridge: settings.useDirectAppBridge
            )
            respond(statusText, actionBadge: payload.targetApp)

        case .aiChat(let prompt, let provider, let isTemp):
            if isTemp { activeTemporaryProvider = provider }
            await executeTextAI(prompt: prompt, rawCommand: command, provider: provider, isTemporary: isTemp)
        }
    }

    private func executeVisualAI(
        prompt: String,
        rawCommand: String,
        provider: AIProvider,
        isTemporary: Bool
    ) async {
        let badge = isTemporary ? "\(provider.shortBadge) (Anlık)" : provider.shortBadge
        appendEntry(role: .system, text: "Gözlükten görsel kare çekiliyor (0x10)...", providerBadge: badge, actionBadge: "0x10")

        do {
            let frame = try await bleManager.requestVisualFrame()

            if provider == .custom {
                let answer = try await customAIClient.sendChatCompletion(
                    prompt: prompt,
                    jpegData: frame.jpegData,
                    baseURL: settings.customAIBaseURL,
                    model: settings.customAIModel,
                    apiKey: settings.customAIAPIKey
                )
                respond(answer, image: frame.image, providerBadge: badge, actionBadge: "Vision")
            } else {
                let payload = AppActionPayload(
                    action: .aiVision,
                    targetApp: provider.rawValue,
                    provider: provider.rawValue,
                    query: prompt,
                    rawCommand: rawCommand,
                    hasImage: true
                )
                let summary = appBridge.execute(
                    payload: payload,
                    shortcutName: settings.shortcutName,
                    useDirectAppBridge: settings.useDirectAppBridge,
                    attachedImage: frame.image
                )
                respond(summary, image: frame.image, providerBadge: badge, actionBadge: settings.useDirectAppBridge ? "Doğrudan" : "Kestirme")
            }
        } catch {
            respond("Görsel işlem başarısız: \(error.localizedDescription)", providerBadge: badge, actionBadge: "Hata")
        }
    }

    private func executeTextAI(
        prompt: String,
        rawCommand: String,
        provider: AIProvider,
        isTemporary: Bool
    ) async {
        let badge = isTemporary ? "\(provider.shortBadge) (Anlık)" : provider.shortBadge

        if provider == .custom {
            do {
                let answer = try await customAIClient.sendChatCompletion(
                    prompt: prompt,
                    jpegData: nil,
                    baseURL: settings.customAIBaseURL,
                    model: settings.customAIModel,
                    apiKey: settings.customAIAPIKey
                )
                respond(answer, providerBadge: badge, actionBadge: "API")
            } catch {
                respond("Özel AI hatası: \(error.localizedDescription)", providerBadge: badge, actionBadge: "Hata")
            }
        } else {
            let payload = AppActionPayload(
                action: .aiQuery,
                targetApp: provider.rawValue,
                provider: provider.rawValue,
                query: prompt,
                rawCommand: rawCommand,
                hasImage: false
            )
            let summary = appBridge.execute(
                payload: payload,
                shortcutName: settings.shortcutName,
                useDirectAppBridge: settings.useDirectAppBridge
            )
            respond(summary, providerBadge: badge, actionBadge: settings.useDirectAppBridge ? "Doğrudan" : "Kestirme")
        }
    }

    private func respond(
        _ text: String,
        image: UIImage? = nil,
        providerBadge: String? = nil,
        actionBadge: String? = nil
    ) {
        appendEntry(role: .assistant, text: text, image: image, providerBadge: providerBadge, actionBadge: actionBadge)
        if settings.autoSpeakResponses {
            speechManager.speak(text)
        }
    }

    private func appendEntry(
        role: ConversationRole,
        text: String,
        image: UIImage? = nil,
        providerBadge: String? = nil,
        actionBadge: String? = nil
    ) {
        entries.insert(
            ConversationEntry(
                role: role,
                text: text,
                image: image,
                providerBadge: providerBadge,
                actionBadge: actionBadge
            ),
            at: 0
        )
        if entries.count > 80 {
            entries.removeLast(entries.count - 80)
        }
    }
}
