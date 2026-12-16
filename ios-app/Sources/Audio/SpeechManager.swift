import AVFoundation
import Combine
import Foundation
import Speech

/// Türkçe (tr-TR) dinleme + seslendirme motoru.
///
/// Donma/sapıtma önlemleri:
/// - Her dinleme/konuşma isteği yeni bir `sessionID` alır; eski SFSpeechRecognitionTask callback'leri ve
///   bekleyen zamanlayıcılar kimlik uyuşmazsa yok sayılır (iptal edilen oturum komut çalıştıramaz).
/// - `onFinalTranscript` oturum başına en fazla BİR kez çağrılır (`deliveredForSession`).
/// - Tap her durdurmada kaldırılır (motor çalışmasa bile), tanıma görevi iptal edilir.
/// - AVAudioSession çağrıları seri bir kuyrukta sırayla ve ana iş parçacığı dışında yapılır;
///   iş bitince oturum `.notifyOthersOnDeactivation` ile kapatılır (Spotify vb. sesi geri gelir).
@MainActor
final class SpeechManager: NSObject, ObservableObject {
    /// Dinleme oturumu aktif (başlatılıyor veya dinliyor)
    @Published private(set) var isListening: Bool = false
    @Published private(set) var isSpeaking: Bool = false
    @Published private(set) var liveTranscript: String = ""
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var activeAudioRoute: String = "iPhone Mikrofon"
    @Published private(set) var microphoneAuthorized: Bool = false
    @Published private(set) var speechAuthorized: Bool = false

    var onFinalTranscript: ((String) -> Void)?
    var onError: ((String) -> Void)?

    static let silenceTimeout: TimeInterval = 1.5
    static let maxListenDuration: TimeInterval = 8

    /// Uygulama/kişi adlarını Türkçe tanıyıcıya ipucu olarak ver ("Spotify" -> "spot ifay" hatasını azaltır)
    private static let contextualStrings = [
        "Spotify", "Tarkan", "Gemini", "ChatGPT", "Claude", "WhatsApp",
        "Google Haritalar", "Jarvis", "Kerem Meta", "Wi-Fi galeri"
    ]

    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "tr-TR"))
    private let audioEngine = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()
    private let audioQueue = DispatchQueue(label: "com.keremmeta.jarvis.audiosession", qos: .userInitiated)
    private let preferredBluetoothName = "Kerem_Meta"

    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var silenceTimer: Task<Void, Never>?
    private var hardTimeoutTimer: Task<Void, Never>?
    private var tapInstalled = false
    private var pendingActivations = 0
    private var sessionID = 0
    private var deliveredForSession = true
    private var latestTranscript = ""
    private var lastTranscriptUIUpdate: Date = .distantPast
    private var cancellables = Set<AnyCancellable>()

    override init() {
        super.init()
        synthesizer.delegate = self
        refreshPermissions()
        observeAudioSession()
    }

    // MARK: - Permissions

    func refreshPermissions() {
        microphoneAuthorized = AVAudioSession.sharedInstance().recordPermission == .granted
        speechAuthorized = SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    func requestPermissions() async {
        let micGranted = await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
        microphoneAuthorized = micGranted

        let speechStatus = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
        speechAuthorized = (speechStatus == .authorized)
    }

    // MARK: - Audio Session (seri kuyruk, ana iş parçacığı dışında)

    /// `.playAndRecord` + `[.defaultToSpeaker, .allowBluetooth]`: Bluetooth kulaklık yoksa iPhone dahili
    /// mikrofonu ve hoparlörü kullanılır. Mod `.default` (`.measurement` TTS sesini çok kısıyordu).
    private func activateSession() async throws -> String {
        pendingActivations += 1
        defer { pendingActivations -= 1 }
        let preferredName = preferredBluetoothName
        return try await withCheckedThrowingContinuation { continuation in
            audioQueue.async {
                do {
                    continuation.resume(returning: try Self.configureAndActivate(preferredName: preferredName))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Kuyruğa sırayla eklenir: önceki aktivasyon/deaktivasyon ile yarışmaz.
    private func deactivateSessionIfIdle() {
        // Bekleyen bir aktivasyon varsa kapatma: yeni konuşma/dinleme oturumunu keserdi
        guard !isListening, !isSpeaking, pendingActivations == 0 else { return }
        audioQueue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    nonisolated private static func configureAndActivate(preferredName: String) throws -> String {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
        try session.setActive(true)

        if let inputs = session.availableInputs {
            let bluetooth = inputs.first {
                $0.portType == .bluetoothHFP && $0.portName.localizedCaseInsensitiveContains(preferredName)
            } ?? inputs.first { $0.portType == .bluetoothHFP }
            // Bluetooth kulaklık yoksa açıkça iPhone dahili mikrofonunu seç
            let preferred = bluetooth ?? inputs.first { $0.portType == .builtInMic }
            try? session.setPreferredInput(preferred)
        }

        let inPorts = session.currentRoute.inputs.map(\.portName).joined(separator: ", ")
        let outPorts = session.currentRoute.outputs.map(\.portName).joined(separator: ", ")
        if inPorts.isEmpty && outPorts.isEmpty { return "iPhone Mikrofon" }
        return inPorts.isEmpty ? outPorts : "\(inPorts) / \(outPorts)"
    }

    private func observeAudioSession() {
        // Telefon araması / Siri gibi kesintide dinlemeyi ve konuşmayı bırak
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
                Task { @MainActor in
                    self?.stopListening(deliverIfNonEmpty: false)
                    self?.stopSpeaking()
                }
            }
            .store(in: &cancellables)

        // Kulaklık takıldı/çıkarıldı -> motor durur; o ana kadar duyulanı çalıştır
        NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange, object: audioEngine)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.isListening else { return }
                    self.stopListening(deliverIfNonEmpty: true)
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Speech Recognition (tr-TR, 1.5 sn sessizlik + 8 sn üst sınır)

    func startListening() {
        guard !isListening else { return }  // çift başlatmayı engelle (iki tap = çökme/sapıtma)
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false

        sessionID &+= 1
        let id = sessionID
        isListening = true
        deliveredForSession = false
        latestTranscript = ""
        liveTranscript = ""
        audioLevel = 0
        lastTranscriptUIUpdate = .distantPast

        Task {
            refreshPermissions()
            if !microphoneAuthorized || !speechAuthorized {
                await requestPermissions()
            }
            guard id == sessionID else { return }
            guard microphoneAuthorized && speechAuthorized else {
                failSession(id, "Mikrofon veya Türkçe Konuşma Tanıma izni verilmedi. Lütfen iOS Ayarlar'dan izin verin.")
                return
            }
            await beginRecognition(id: id)
        }
    }

    private func beginRecognition(id: Int) async {
        guard let recognizer = speechRecognizer else {
            failSession(id, "Türkçe (tr-TR) konuşma tanıyıcı oluşturulamadı.")
            return
        }
        guard recognizer.isAvailable else {
            failSession(id, "Türkçe konuşma tanıma şu anda kullanılamıyor (internet veya Siri/Dikte ayarını kontrol edin).")
            return
        }

        do {
            activeAudioRoute = try await activateSession()
        } catch {
            failSession(id, "AVAudioSession başlatılamadı: \(error.localizedDescription)")
            return
        }
        guard id == sessionID else {  // aktivasyon sırasında durduruldu: açık kalan oturumu kapat
            deactivateSessionIfIdle()
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = false
        request.taskHint = .dictation
        request.contextualStrings = Self.contextualStrings
        request.addsPunctuation = false

        let inputNode = audioEngine.inputNode
        if tapInstalled {
            inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0 && format.channelCount > 0 else {
            failSession(id, "Geçersiz mikrofon ses formatı (sampleRate=0). Ses oturumu hazır değil.")
            return
        }
        inputNode.installTap(
            onBus: 0,
            bufferSize: 1024,
            format: format,
            block: Self.makeTapBlock(request) { [weak self] level in
                Task { @MainActor in
                    guard let self, self.sessionID == id, self.isListening else { return }
                    self.audioLevel = level
                }
            }
        )
        tapInstalled = true
        recognitionRequest = request

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            failSession(id, "AVAudioEngine başlatılamadı: \(error.localizedDescription)")
            return
        }

        hardTimeoutTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.maxListenDuration * 1_000_000_000))
            guard !Task.isCancelled, let self, self.sessionID == id else { return }
            self.stopListening(deliverIfNonEmpty: true)
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errorText = error?.localizedDescription
            Task { @MainActor in
                self?.handleRecognition(id: id, text: text, isFinal: isFinal, errorText: errorText)
            }
        }
    }

    /// Tap bloğu ses iş parçacığında çağrılır: MainActor'a bağlı olmayan bağlamda oluşturulur.
    /// RMS ses seviyesini (0.0...1.0) en fazla ~10 Hz (100 ms) sıklıkla bildirir.
    nonisolated private static func makeTapBlock(
        _ request: SFSpeechAudioBufferRecognitionRequest,
        onLevel: @escaping @Sendable (Float) -> Void
    ) -> AVAudioNodeTapBlock {
        var lastEmit: CFAbsoluteTime = 0
        return { buffer, _ in
            request.append(buffer)

            let now = CFAbsoluteTimeGetCurrent()
            guard now - lastEmit >= 0.1 else { return }
            lastEmit = now

            let frameLength = Int(buffer.frameLength)
            guard frameLength > 0, let channelData = buffer.floatChannelData?[0] else { return }
            var sumSq: Float = 0
            for i in 0..<frameLength {
                let sample = channelData[i]
                sumSq += sample * sample
            }
            let rms = sqrtf(sumSq / Float(frameLength))
            // -50 dB .. 0 dB aralığını 0.0 .. 1.0 normalize et
            let db = 20.0 * log10f(max(rms, 1e-6))
            let normalized = min(1.0, max(0.0, (db + 50.0) / 50.0))
            onLevel(normalized)
        }
    }

    private func handleRecognition(id: Int, text: String?, isFinal: Bool, errorText: String?) {
        guard id == sessionID, isListening else { return }  // eski/iptal edilmiş oturumun callback'i

        if let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            latestTranscript = trimmed
            let now = Date()
            if isFinal || now.timeIntervalSince(lastTranscriptUIUpdate) >= 0.12 {  // UI'ı ~8 Hz ile sınırla
                liveTranscript = trimmed
                lastTranscriptUIUpdate = now
            }
            if isFinal {
                stopListening(deliverIfNonEmpty: true)
                return
            }
            scheduleSilenceTimeout(id: id)
        }

        if let errorText {
            if latestTranscript.isEmpty {
                failSession(id, "Konuşma tanıma hatası: \(errorText)")
            } else {
                stopListening(deliverIfNonEmpty: true)
            }
        }
    }

    private func scheduleSilenceTimeout(id: Int) {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.silenceTimeout * 1_000_000_000))
            guard !Task.isCancelled, let self, self.sessionID == id, self.isListening else { return }
            self.stopListening(deliverIfNonEmpty: true)
        }
    }

    /// "Durdur ve Çalıştır" (deliverIfNonEmpty: true) veya iptal (false). Aktif oturum yoksa hiçbir şey yapmaz.
    func stopListening(deliverIfNonEmpty: Bool = true) {
        guard isListening else { return }
        sessionID &+= 1  // bu oturumun geç gelen callback/zamanlayıcıları artık geçersiz
        teardownRecognition()

        let captured = latestTranscript
        if !captured.isEmpty { liveTranscript = captured }
        audioLevel = 0
        isListening = false
        deactivateSessionIfIdle()

        if deliverIfNonEmpty {
            deliver(captured)
        } else {
            deliveredForSession = true
        }
    }

    private func failSession(_ id: Int, _ message: String) {
        guard id == sessionID, isListening else { return }
        stopListening(deliverIfNonEmpty: false)
        onError?(message)
    }

    private func deliver(_ text: String) {
        guard !deliveredForSession else { return }
        deliveredForSession = true
        if text.isEmpty {
            onError?("Ses algılanamadı (boş metin). Mikrofona yakın konuşup tekrar deneyin.")
        } else {
            onFinalTranscript?(text)
        }
    }

    private func teardownRecognition() {
        silenceTimer?.cancel()
        silenceTimer = nil
        hardTimeoutTimer?.cancel()
        hardTimeoutTimer = nil

        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if tapInstalled {  // motor başlatılamamış olsa bile tap'i kaldır (sonraki installTap çökmesin)
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
    }

    // MARK: - Text-to-Speech (tr-TR)

    func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        stopListening(deliverIfNonEmpty: false)  // mikrofon TTS'i duyup komut sanmasın
        sessionID &+= 1
        let id = sessionID

        Task {
            if let route = try? await activateSession() {
                activeAudioRoute = route
            }
            guard id == sessionID else {  // bu arada dinleme başladı: konuşma iptal
                deactivateSessionIfIdle()
                return
            }
            if synthesizer.isSpeaking {
                synthesizer.stopSpeaking(at: .immediate)
            }
            let utterance = AVSpeechUtterance(string: trimmed)
            utterance.voice = AVSpeechSynthesisVoice(language: "tr-TR")
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate
            utterance.pitchMultiplier = 1.0
            utterance.volume = 1.0
            isSpeaking = true
            synthesizer.speak(utterance)
        }
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
        deactivateSessionIfIdle()
    }

    fileprivate func synthesizerDidStop() {
        guard !synthesizer.isSpeaking else { return }  // sıradaki konuşma başladıysa dokunma
        isSpeaking = false
        deactivateSessionIfIdle()
    }
}

extension SpeechManager: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.synthesizerDidStop() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.synthesizerDidStop() }
    }
}
