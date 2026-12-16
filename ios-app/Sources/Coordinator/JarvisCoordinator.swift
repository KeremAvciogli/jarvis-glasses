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
    @Published var lastDiagnostic: CommandDiagnostic? = nil

    private var cancellables = Set<AnyCancellable>()
    private let maxLogEntries = 30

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
            text: "KeremMeta hazır. Komut verebilir veya yazılı test yapabilirsiniz."
        )
    }

    private func bindCallbacks() {
        // Gereksiz UI yeniden çizimlerini engellemek için nested değişiklikleri 100ms ile sınırla
        bleManager.objectWillChange
            .throttle(for: .milliseconds(100), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        speechManager.objectWillChange
            .throttle(for: .milliseconds(100), scheduler: RunLoop.main, latest: true)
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

        // Hataları asla yutma: doğrudan teşhis kutusuna ve akışa yaz
        speechManager.onError = { [weak self] message in
            guard let self = self else { return }
            self.lastDiagnostic = CommandDiagnostic(
                inputText: self.speechManager.liveTranscript.isEmpty ? "(Ses algılanamadı)" : self.speechManager.liveTranscript,
                detectedTargetApp: "speech_engine",
                detectedQuery: "-",
                openedURL: "-",
                succeeded: false,
                statusDetail: "Hata: \(message)"
            )
            self.appendEntry(role: .system, text: message, actionBadge: "Ses Hata")
        }
    }

    // MARK: - One-Tap Automatic Setup & Self-Test (Heavy work off MainActor)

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

            // Adım 2: Fiziksel gözlük bağlı değilse Sanal Gözlük Modunu aç (BLE taraması yapmadan)
            setupSteps[1].state = .running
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

            // Adım 4: JPEG paketleme + BLEImageAssembler + CRC-16 doğrulaması (arka planda Task.detached)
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
            appendEntry(role: .system, text: "Sesli dinleme başlatıldı (tr-TR). Konuşabilirsiniz.", actionBadge: "Mikrofon")
            speechManager.startListening()
        }
    }

    func finishListeningAndRun() {
        if speechManager.isListening {
            speechManager.stopListening(deliverIfNonEmpty: true)
        }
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
            isProcessingCommand = true
            defer { isProcessingCommand = false }

            let provider = settings.defaultAIProvider
            appendEntry(
                role: .system,
                text: "Sanal Görsel AI Testi (0x10): Örnek JPEG BLE paketlerinden geçiriliyor...",
                providerBadge: provider.shortBadge,
                actionBadge: "Sim 0x10"
            )

            do {
                let frame = try await bleManager.requestVisualFrame()
                let crcHex = String(format: "0x%04X", frame.crc16)
                appendEntry(
                    role: .system,
                    text: "BLE birleştirme tamamlandı: \(frame.receivedSize) B, \(frame.packetCount) paket, CRC-16 \(crcHex) OK.",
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
                    lastDiagnostic = CommandDiagnostic(
                        inputText: "Sanal Görsel AI Testi (0x10)",
                        detectedTargetApp: "custom_ai",
                        detectedQuery: testPrompt,
                        openedURL: settings.customAIBaseURL,
                        succeeded: true,
                        statusDetail: "Başarılı (Custom AI Vision)"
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
                    let result = await appBridge.execute(
                        payload: payload,
                        shortcutName: settings.shortcutName,
                        useDirectAppBridge: settings.useDirectAppBridge,
                        attachedImage: frame.image
                    )
                    lastDiagnostic = CommandDiagnostic(
                        inputText: "Sanal Görsel AI Testi (0x10)",
                        detectedTargetApp: payload.targetApp,
                        detectedQuery: payload.query,
                        openedURL: result.openedURL,
                        succeeded: result.succeeded,
                        statusDetail: result.statusDetail
                    )
                    respond(result.summary, image: frame.image, providerBadge: provider.shortBadge, actionBadge: settings.useDirectAppBridge ? "Doğrudan" : "Jarvis_Router")
                }
            } catch {
                lastDiagnostic = CommandDiagnostic(
                    inputText: "Sanal Görsel AI Testi (0x10)",
                    detectedTargetApp: provider.rawValue,
                    detectedQuery: "-",
                    openedURL: "-",
                    succeeded: false,
                    statusDetail: "Hata: \(error.localizedDescription)"
                )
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
            let reply = sent ? "Fotoğraf çekiliyor." : "Gözlük bağlı olmadığı için fotoğraf komutu gönderilemedi."
            lastDiagnostic = CommandDiagnostic(
                inputText: command,
                detectedTargetApp: "glasses_ble",
                detectedQuery: "0x11 SD Photo",
                openedURL: "BLE 0x11",
                succeeded: sent,
                statusDetail: sent ? "Başarılı" : "Hata: Gözlük bağlı değil"
            )
            respond(reply, actionBadge: "0x11")

        case .glassesVideoToggle:
            let sent = bleManager.sendCommand(.toggleSDVideo)
            let reply = sent ? "Video kayıt durumu değiştirildi." : "Gözlük bağlı olmadığı için video komutu gönderilemedi."
            lastDiagnostic = CommandDiagnostic(
                inputText: command,
                detectedTargetApp: "glasses_ble",
                detectedQuery: "0x12 SD Video Toggle",
                openedURL: "BLE 0x12",
                succeeded: sent,
                statusDetail: sent ? "Başarılı" : "Hata: Gözlük bağlı değil"
            )
            respond(reply, actionBadge: "0x12")

        case .glassesGallery(let enable):
            let sent = bleManager.sendCommand(enable ? .enableWiFiGallery : .disableWiFiGallery)
            let code = enable ? "0x13" : "0x14"
            let reply = sent
                ? (enable ? "Wi-Fi galeri modu açıldı." : "Wi-Fi galeri modu kapatıldı.")
                : "Gözlük bağlı olmadığı için galeri komutu gönderilemedi."
            lastDiagnostic = CommandDiagnostic(
                inputText: command,
                detectedTargetApp: "glasses_gallery",
                detectedQuery: enable ? "open" : "close",
                openedURL: "BLE \(code)",
                succeeded: sent,
                statusDetail: sent ? "Başarılı" : "Hata: Gözlük bağlı değil"
            )
            respond(reply, actionBadge: code)

        case .visualAI(let prompt, let provider, let isTemp):
            if isTemp { activeTemporaryProvider = provider }
            await executeVisualAI(prompt: prompt, rawCommand: command, provider: provider, isTemporary: isTemp)

        case .appAction(let payload):
            let result = await appBridge.execute(
                payload: payload,
                shortcutName: settings.shortcutName,
                useDirectAppBridge: settings.useDirectAppBridge
            )
            lastDiagnostic = CommandDiagnostic(
                inputText: command,
                detectedTargetApp: payload.targetApp,
                detectedQuery: payload.query,
                openedURL: result.openedURL,
                succeeded: result.succeeded,
                statusDetail: result.statusDetail
            )
            respond(result.summary, actionBadge: payload.targetApp)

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
                lastDiagnostic = CommandDiagnostic(
                    inputText: rawCommand,
                    detectedTargetApp: "custom_ai",
                    detectedQuery: prompt,
                    openedURL: settings.customAIBaseURL,
                    succeeded: true,
                    statusDetail: "Başarılı (Custom AI Vision)"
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
                let result = await appBridge.execute(
                    payload: payload,
                    shortcutName: settings.shortcutName,
                    useDirectAppBridge: settings.useDirectAppBridge,
                    attachedImage: frame.image
                )
                lastDiagnostic = CommandDiagnostic(
                    inputText: rawCommand,
                    detectedTargetApp: payload.targetApp,
                    detectedQuery: payload.query,
                    openedURL: result.openedURL,
                    succeeded: result.succeeded,
                    statusDetail: result.statusDetail
                )
                respond(result.summary, image: frame.image, providerBadge: badge, actionBadge: settings.useDirectAppBridge ? "Doğrudan" : "Kestirme")
            }
        } catch {
            lastDiagnostic = CommandDiagnostic(
                inputText: rawCommand,
                detectedTargetApp: provider.rawValue,
                detectedQuery: prompt,
                openedURL: "BLE 0x10",
                succeeded: false,
                statusDetail: "Hata: \(error.localizedDescription)"
            )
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
                lastDiagnostic = CommandDiagnostic(
                    inputText: rawCommand,
                    detectedTargetApp: "custom_ai",
                    detectedQuery: prompt,
                    openedURL: settings.customAIBaseURL,
                    succeeded: true,
                    statusDetail: "Başarılı (Custom AI)"
                )
                respond(answer, providerBadge: badge, actionBadge: "API")
            } catch {
                lastDiagnostic = CommandDiagnostic(
                    inputText: rawCommand,
                    detectedTargetApp: "custom_ai",
                    detectedQuery: prompt,
                    openedURL: settings.customAIBaseURL,
                    succeeded: false,
                    statusDetail: "Hata: \(error.localizedDescription)"
                )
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
            let result = await appBridge.execute(
                payload: payload,
                shortcutName: settings.shortcutName,
                useDirectAppBridge: settings.useDirectAppBridge
            )
            lastDiagnostic = CommandDiagnostic(
                inputText: rawCommand,
                detectedTargetApp: payload.targetApp,
                detectedQuery: payload.query,
                openedURL: result.openedURL,
                succeeded: result.succeeded,
                statusDetail: result.statusDetail
            )
            respond(result.summary, providerBadge: badge, actionBadge: settings.useDirectAppBridge ? "Doğrudan" : "Kestirme")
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
        if entries.count > maxLogEntries {
            entries.removeLast(entries.count - maxLogEntries)
        }
    }
}
