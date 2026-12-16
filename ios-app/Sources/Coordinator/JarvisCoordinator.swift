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
    // Alt nesneler ayrı EnvironmentObject olarak enjekte edilir (KeremMetaApp). Bilinçli olarak
    // objectWillChange aktarımı YOK: her BLE/ses değişikliğinde tüm uygulamanın yeniden çizilmesi
    // önceki sürümdeki kasmanın ana sebebiydi.
    let bleManager: BLEManager
    let speechManager: SpeechManager
    let settings: SettingsStore

    private let router = IntentRouter()
    private let appBridge = AppBridge()
    private let customAIClient = CustomAIClient()

    @Published private(set) var entries: [ConversationEntry] = []
    @Published private(set) var isProcessingCommand: Bool = false
    @Published private(set) var activeTemporaryProvider: AIProvider? = nil
    @Published private(set) var setupSteps: [SetupStepStatus] = []
    @Published private(set) var isRunningOneTapSetup: Bool = false
    @Published private(set) var oneTapSetupCompleted: Bool = false
    @Published private(set) var lastDiagnostic: CommandDiagnostic? = nil

    private let maxLogEntries = 30
    private var lastCommandText = ""
    private var lastCommandDate = Date.distantPast

    init(
        bleManager: BLEManager? = nil,
        speechManager: SpeechManager? = nil,
        settings: SettingsStore? = nil
    ) {
        self.bleManager = bleManager ?? BLEManager()
        self.speechManager = speechManager ?? SpeechManager()
        self.settings = settings ?? SettingsStore()

        bindCallbacks()
        appendEntry(role: .system, text: "KeremMeta hazır. Sesli komut verebilir veya yazılı test yapabilirsiniz.")
    }

    private func bindCallbacks() {
        // BLE 0x01 ("Hey Jarvis") -> Türkçe dinlemeyi başlat (zaten dinliyorsa tekrar başlatma)
        bleManager.onWakeWordReceived = { [weak self] in
            guard let self, !self.speechManager.isListening else { return }
            self.appendEntry(role: .system, text: "Hey Jarvis algılandı (BLE 0x01). Dinleniyor...", actionBadge: "0x01")
            self.speechManager.startListening()
        }

        bleManager.onStatusEventReceived = { [weak self] event, _ in
            guard let self else { return }
            let status = self.bleManager.deviceStatus
            self.appendEntry(
                role: .system,
                text: "\(status.statusTitle): \(status.statusDetail)",
                actionBadge: String(format: "0x%02X", event.rawValue)
            )
        }

        bleManager.onErrorMessage = { [weak self] message in
            self?.appendEntry(role: .system, text: "BLE Uyarı: \(message)", actionBadge: "BLE")
        }

        // SpeechManager oturum başına en fazla bir kez çağırır
        speechManager.onFinalTranscript = { [weak self] transcript in
            guard let self else { return }
            Task { await self.handleCommand(transcript, source: .voice) }
        }

        speechManager.onError = { [weak self] message in
            guard let self else { return }
            let heard = self.speechManager.liveTranscript
            self.lastDiagnostic = CommandDiagnostic(
                source: .voice,
                inputText: heard.isEmpty ? "(Ses algılanamadı)" : heard,
                detectedTargetApp: "speech_engine",
                detectedQuery: "-",
                openedURL: "-",
                succeeded: false,
                statusDetail: "Hata: \(message)"
            )
            self.appendEntry(role: .system, text: message, actionBadge: "Ses Hata")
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

            await speechManager.requestPermissions()
            if speechManager.microphoneAuthorized && speechManager.speechAuthorized {
                setupSteps[0].state = .success
                setupSteps[0].detail = "Mikrofon ve Türkçe konuşma tanıma hazır"
            } else {
                setupSteps[0].state = .warning
                setupSteps[0].detail = "Eksik izin var (iOS Ayarlar'dan açabilirsiniz)"
            }

            setupSteps[1].state = .running
            if bleManager.connectionState.isConnected {
                setupSteps[1].state = .success
                setupSteps[1].detail = "Fiziksel Kerem_Meta_BLE bağlı"
            } else {
                bleManager.isSimulationMode = true  // BLE taraması/yeniden bağlanma tamamen durur
                setupSteps[1].state = .success
                setupSteps[1].detail = "Fiziksel gözlük yok → Sanal Gözlük Modu açıldı"
            }

            setupSteps[2].state = .running
            settings.useDirectAppBridge = true
            setupSteps[2].state = .success
            setupSteps[2].detail = "Doğrudan URL Scheme modu aktif (kestirme gerekmez)"

            setupSteps[3].state = .running
            setupSteps[3].detail = "Arka planda CRC-16 test ediliyor..."
            let verifiedResult: AssembledImageResult? = await Task.detached(priority: .userInitiated) {
                let sampleJPEG = BLEImagePacketizer.makeSampleSimulationJPEG()
                let packets = BLEImagePacketizer.packetize(jpegData: sampleJPEG, mtu: 247)
                let verifier = BLEImageAssembler()
                var output: AssembledImageResult? = nil
                for pkt in packets {
                    if case .completed(let res) = verifier.processPacket(pkt) {
                        output = res
                    }
                }
                return output
            }.value

            if let res = verifiedResult, res.crcVerified {
                setupSteps[3].state = .success
                setupSteps[3].detail = "\(res.receivedSize) B • \(res.packetCount) paket • CRC \(String(format: "0x%04X", res.crc16)) OK"
            } else {
                setupSteps[3].state = .warning
                setupSteps[3].detail = "Protokol doğrulaması başarısız"
            }

            setupSteps[4].state = .running
            let readyMessage = "Kerem Meta hazır, komut verebilirsin"
            speechManager.speak(readyMessage)
            setupSteps[4].state = .success
            setupSteps[4].detail = "\"\(readyMessage)\" seslendirildi"

            oneTapSetupCompleted = true
            appendEntry(role: .assistant, text: "Tek tıkla kurulum tamamlandı. \(readyMessage).", actionBadge: "Hazır")
        }
    }

    // MARK: - User Actions

    /// Sesli komut düğmesi: dinlemiyorsa başlatır; dinliyorsa "Durdur ve Çalıştır".
    func toggleVoiceCommand() {
        if speechManager.isListening {
            speechManager.stopListening(deliverIfNonEmpty: true)
        } else {
            speechManager.startListening()
        }
    }

    func finishListeningAndRun() {
        speechManager.stopListening(deliverIfNonEmpty: true)
    }

    func triggerSimulatedWakeWord() {
        if speechManager.isListening {
            speechManager.stopListening(deliverIfNonEmpty: true)
        } else {
            bleManager.simulateWakeWordEvent()
        }
    }

    func runSimulatedVisualAITest() {
        Task {
            await executeVisualAI(
                prompt: "Önümdeki görüntüde ne görüyorsun? Kısaca açıkla.",
                rawCommand: "Sanal Görsel AI Testi (0x10)",
                source: .system,
                provider: settings.defaultAIProvider,
                isTemporary: false
            )
        }
    }

    func captureInstantFrame() {
        Task {
            isProcessingCommand = true
            defer { isProcessingCommand = false }

            appendEntry(role: .system, text: "Anlık kare isteniyor (BLE 0x10)...", actionBadge: "0x10")
            do {
                let result = try await bleManager.requestVisualFrame()
                appendEntry(
                    role: .assistant,
                    text: "Kare alındı (\(result.receivedSize) bayt, \(result.packetCount) paket, CRC-16 \(String(format: "0x%04X", result.crc16)) doğrulandı).",
                    image: result.image,
                    actionBadge: "JPEG"
                )
            } catch {
                appendEntry(role: .system, text: "Kare alınamadı: \(error.localizedDescription)", actionBadge: "Hata")
            }
        }
    }

    func submitManualCommand(_ text: String) {
        Task { await handleCommand(text, source: .typed) }
    }

    func toggleWiFiGallery(enable: Bool) {
        if bleManager.sendCommand(enable ? .enableWiFiGallery : .disableWiFiGallery) {
            appendEntry(
                role: .system,
                text: enable ? "Wi-Fi Galeri Modu açıldı (0x13)." : "Wi-Fi Galeri Modu kapatıldı (0x14).",
                actionBadge: enable ? "0x13" : "0x14"
            )
        }
    }

    func testMasterShortcut() {
        Task {
            let sample = AppActionPayload(
                action: .systemShortcut,
                targetApp: "jarvis_test",
                provider: settings.defaultAIProvider.rawValue,
                query: "KeremMeta Jarvis_Router bağlantı testi",
                rawCommand: "Jarvis test"
            )
            let res = await appBridge.runMasterShortcut(payload: sample, shortcutName: settings.shortcutName)
            lastDiagnostic = CommandDiagnostic(
                inputText: "Jarvis_Router Test",
                detectedTargetApp: "shortcuts",
                detectedQuery: settings.shortcutName,
                openedURL: res.url,
                succeeded: res.succeeded,
                statusDetail: res.succeeded ? "Başarılı" : "Hata: Kestirme açılamadı"
            )
            appendEntry(role: .system, text: "\(settings.shortcutName) kestirmesi test payload ile tetiklendi.", actionBadge: "Kestirme")
        }
    }

    // MARK: - Core Intent Execution Pipeline

    func handleCommand(_ rawCommand: String, source: CommandSource) async {
        let command = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }

        // Çift tetikleme koruması: aynı metin 2 sn içinde ikinci kez gelirse yok say
        let now = Date()
        if command == lastCommandText, now.timeIntervalSince(lastCommandDate) < 2 { return }
        lastCommandText = command
        lastCommandDate = now

        isProcessingCommand = true
        defer {
            isProcessingCommand = false
            activeTemporaryProvider = nil
        }

        appendEntry(role: .user, text: command, actionBadge: source.rawValue)

        switch router.route(command: command, defaultProvider: settings.defaultAIProvider) {
        case .ignored(let reason):
            diagnose(command, source, target: "-", query: "-", url: "-", ok: false, detail: reason)
            appendEntry(role: .system, text: reason, actionBadge: "Yok Sayıldı")

        case .glassesPhoto:
            runGlassesCommand(.captureSDPhoto, command: command, source: source, target: "glasses_ble",
                              query: "0x11 SD Photo", reply: "Fotoğraf çekiliyor.")

        case .glassesVideoToggle:
            runGlassesCommand(.toggleSDVideo, command: command, source: source, target: "glasses_ble",
                              query: "0x12 SD Video Toggle", reply: "Video kayıt durumu değiştirildi.")

        case .glassesGallery(let enable):
            runGlassesCommand(enable ? .enableWiFiGallery : .disableWiFiGallery, command: command, source: source,
                              target: "glasses_gallery", query: enable ? "open" : "close",
                              reply: enable ? "Wi-Fi galeri modu açıldı." : "Wi-Fi galeri modu kapatıldı.")

        case .visualAI(let prompt, let provider, let isTemp):
            if isTemp { activeTemporaryProvider = provider }
            await executeVisualAI(prompt: prompt, rawCommand: command, source: source, provider: provider, isTemporary: isTemp)

        case .appAction(let payload):
            let result = await appBridge.execute(
                payload: payload,
                shortcutName: settings.shortcutName,
                useDirectAppBridge: settings.useDirectAppBridge
            )
            diagnose(command, source, target: payload.targetApp, query: payload.query,
                     url: result.openedURL, ok: result.succeeded, detail: result.statusDetail)
            // Başarılıysa diğer uygulama öne geldi: sesli yanıt onun sesini (ör. Spotify) keser -> sus
            respond(result.summary, actionBadge: payload.targetApp, speak: !result.succeeded)

        case .aiChat(let prompt, let provider, let isTemp):
            if isTemp { activeTemporaryProvider = provider }
            await executeTextAI(prompt: prompt, rawCommand: command, source: source, provider: provider, isTemporary: isTemp)
        }
    }

    private func runGlassesCommand(
        _ code: BLECommandCode,
        command: String,
        source: CommandSource,
        target: String,
        query: String,
        reply: String
    ) {
        let sent = bleManager.sendCommand(code)
        let hex = String(format: "0x%02X", code.rawValue)
        diagnose(command, source, target: target, query: query, url: "BLE \(hex)", ok: sent,
                 detail: sent ? "Başarılı" : "Hata: Gözlük bağlı değil")
        respond(sent ? reply : "Gözlük bağlı olmadığı için komut gönderilemedi.", actionBadge: hex)
    }

    private func executeVisualAI(
        prompt: String,
        rawCommand: String,
        source: CommandSource,
        provider: AIProvider,
        isTemporary: Bool
    ) async {
        isProcessingCommand = true
        defer { isProcessingCommand = false }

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
                diagnose(rawCommand, source, target: "custom_ai", query: prompt, url: settings.customAIBaseURL,
                         ok: true, detail: "Başarılı (Custom AI Vision)")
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
                let result = await appBridge.execute(
                    payload: payload,
                    shortcutName: settings.shortcutName,
                    useDirectAppBridge: settings.useDirectAppBridge,
                    attachedImage: frame.image
                )
                diagnose(rawCommand, source, target: payload.targetApp, query: payload.query,
                         url: result.openedURL, ok: result.succeeded, detail: result.statusDetail)
                respond(result.summary, image: frame.image, providerBadge: badge,
                        actionBadge: settings.useDirectAppBridge ? "Doğrudan" : "Kestirme", speak: !result.succeeded)
            }
        } catch {
            diagnose(rawCommand, source, target: provider.rawValue, query: prompt, url: "BLE 0x10",
                     ok: false, detail: "Hata: \(error.localizedDescription)")
            respond("Görsel işlem başarısız: \(error.localizedDescription)", providerBadge: badge, actionBadge: "Hata")
        }
    }

    private func executeTextAI(
        prompt: String,
        rawCommand: String,
        source: CommandSource,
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
                diagnose(rawCommand, source, target: "custom_ai", query: prompt, url: settings.customAIBaseURL,
                         ok: true, detail: "Başarılı (Custom AI)")
                respond(answer, providerBadge: badge, actionBadge: "API")
            } catch {
                diagnose(rawCommand, source, target: "custom_ai", query: prompt, url: settings.customAIBaseURL,
                         ok: false, detail: "Hata: \(error.localizedDescription)")
                respond("Özel AI hatası: \(error.localizedDescription)", providerBadge: badge, actionBadge: "Hata")
            }
            return
        }

        let payload = AppActionPayload(
            action: .aiQuery,
            targetApp: provider.rawValue,
            provider: provider.rawValue,
            query: prompt,
            rawCommand: rawCommand,
            hasImage: false
        )
        let result = await appBridge.execute(
            payload: payload,
            shortcutName: settings.shortcutName,
            useDirectAppBridge: settings.useDirectAppBridge
        )
        diagnose(rawCommand, source, target: payload.targetApp, query: payload.query,
                 url: result.openedURL, ok: result.succeeded, detail: result.statusDetail)
        respond(result.summary, providerBadge: badge,
                actionBadge: settings.useDirectAppBridge ? "Doğrudan" : "Kestirme", speak: !result.succeeded)
    }

    // MARK: - Helpers

    private func diagnose(
        _ input: String,
        _ source: CommandSource,
        target: String,
        query: String,
        url: String,
        ok: Bool,
        detail: String
    ) {
        lastDiagnostic = CommandDiagnostic(
            source: source,
            inputText: input,
            detectedTargetApp: target,
            detectedQuery: query.isEmpty ? "(boş)" : query,
            openedURL: url,
            succeeded: ok,
            statusDetail: detail
        )
    }

    private func respond(
        _ text: String,
        image: UIImage? = nil,
        providerBadge: String? = nil,
        actionBadge: String? = nil,
        speak: Bool = true
    ) {
        appendEntry(role: .assistant, text: text, image: image, providerBadge: providerBadge, actionBadge: actionBadge)
        if speak && settings.autoSpeakResponses {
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
        var updated = entries
        updated.insert(
            ConversationEntry(role: role, text: text, image: image, providerBadge: providerBadge, actionBadge: actionBadge),
            at: 0
        )
        if updated.count > maxLogEntries {
            updated.removeLast(updated.count - maxLogEntries)
        }
        entries = updated  // tek yayın (insert + removeLast iki ayrı objectWillChange üretiyordu)
    }
}
