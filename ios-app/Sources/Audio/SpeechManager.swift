import AVFoundation
import Combine
import Foundation
import Speech

@MainActor
final class SpeechManager: NSObject, ObservableObject {
    @Published private(set) var isListening: Bool = false
    @Published private(set) var isSpeaking: Bool = false
    @Published private(set) var liveTranscript: String = ""
    @Published private(set) var activeAudioRoute: String = "iPhone Mikrofon"
    @Published private(set) var microphoneAuthorized: Bool = false
    @Published private(set) var speechAuthorized: Bool = false

    var onFinalTranscript: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "tr-TR"))
    private let audioEngine = AVAudioEngine()
    private let synthesizer = AVSpeechSynthesizer()

    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var silenceTimer: Task<Void, Never>?
    private var hardTimeoutTimer: Task<Void, Never>?
    private var hasDeliveredTranscript = false
    private var latestRawTranscript: String = ""
    private var lastTranscriptUIUpdate: Date = .distantPast

    private let preferredBluetoothName = "Kerem_Meta"

    override init() {
        super.init()
        synthesizer.delegate = self
        refreshPermissions()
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

    // MARK: - Audio Session Configuration (Off Main Thread)

    private func configureAudioSessionAsync() async throws -> String {
        let preferredName = preferredBluetoothName
        return try await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.defaultToSpeaker, .allowBluetooth]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)

            // Bluetooth kulaklık varsa öncelik ver; yoksa iPhone'un kendi mikrofonuyla devam et
            if let inputs = session.availableInputs {
                if let keremInput = inputs.first(where: {
                    $0.portType == .bluetoothHFP && $0.portName.localizedCaseInsensitiveContains(preferredName)
                }) {
                    try? session.setPreferredInput(keremInput)
                } else if let anyBT = inputs.first(where: { $0.portType == .bluetoothHFP }) {
                    try? session.setPreferredInput(anyBT)
                } else {
                    try? session.setPreferredInput(nil)
                }
            }

            let inPorts = session.currentRoute.inputs.map(\.portName).joined(separator: ", ")
            let outPorts = session.currentRoute.outputs.map(\.portName).joined(separator: ", ")
            if inPorts.isEmpty && outPorts.isEmpty {
                return "iPhone Mikrofon"
            }
            return inPorts.isEmpty ? outPorts : "\(inPorts) / \(outPorts)"
        }.value
    }

    // MARK: - Speech Recognition (tr-TR, 1.5s silence + 8s hard timeout)

    func startListening() {
        // Aktif TTS konuşması varsa ses oturumu çakışmaması için anında durdur
        let wasSpeaking = synthesizer.isSpeaking
        if wasSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            isSpeaking = false
        }

        Task {
            refreshPermissions()
            if !microphoneAuthorized || !speechAuthorized {
                await requestPermissions()
            }
            guard microphoneAuthorized && speechAuthorized else {
                onError?("Mikrofon veya Türkçe Konuşma Tanıma izni verilmedi. Lütfen Ayarlar'dan izin verin.")
                return
            }

            if wasSpeaking {
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            await beginRecognitionSession()
        }
    }

    private func beginRecognitionSession() async {
        stopListening(deliverIfNonEmpty: false)

        guard let recognizer = speechRecognizer else {
            onError?("Türkçe (tr-TR) konuşma tanıyıcı oluşturulamadı.")
            return
        }
        guard recognizer.isAvailable else {
            onError?("Türkçe konuşma tanıma servisi şu anda kullanılamıyor (internet veya Siri/Dikte kontrol edin).")
            return
        }

        do {
            let route = try await configureAudioSessionAsync()
            activeAudioRoute = route
        } catch {
            onError?("AVAudioSession başlatılamadı: \(error.localizedDescription)")
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        self.recognitionRequest = request
        self.liveTranscript = ""
        self.latestRawTranscript = ""
        self.hasDeliveredTranscript = false
        self.lastTranscriptUIUpdate = .distantPast

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        guard recordingFormat.sampleRate > 0 && recordingFormat.channelCount > 0 else {
            onError?("Geçersiz mikrofon ses formatı (sampleRate=0). Ses oturumu hazır değil.")
            stopListening(deliverIfNonEmpty: false)
            return
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak request] buffer, _ in
            request?.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            onError?("AVAudioEngine başlatılamadı: \(error.localizedDescription)")
            stopListening(deliverIfNonEmpty: false)
            return
        }

        isListening = true

        // Maksimum 8 saniyelik hard timeout (ne olursa olsun sonlanıp komutu çalıştırsın)
        hardTimeoutTimer?.cancel()
        hardTimeoutTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self = self, self.isListening else { return }
            self.stopListening(deliverIfNonEmpty: true)
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self = self else { return }

                if let result = result {
                    let transcript = result.bestTranscription.formattedString
                    let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)

                    if !trimmed.isEmpty {
                        self.latestRawTranscript = trimmed

                        // UI kasmaması için kısmi metin güncellemelerini ~120ms aralığa sınırla
                        let now = Date()
                        if result.isFinal || now.timeIntervalSince(self.lastTranscriptUIUpdate) >= 0.12 {
                            self.liveTranscript = trimmed
                            self.lastTranscriptUIUpdate = now
                        }

                        if result.isFinal {
                            self.finishListeningAndDeliver(trimmed)
                            return
                        } else {
                            // Konuşma algılandı: 1.5 saniye sessizlik olursa otomatik bitirip çalıştır
                            self.scheduleSilenceTimeout(seconds: 1.5)
                        }
                    }
                }

                if let error = error {
                    guard !self.hasDeliveredTranscript else { return }
                    let captured = self.latestRawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !captured.isEmpty {
                        self.finishListeningAndDeliver(captured)
                    } else if self.isListening {
                        self.stopListening(deliverIfNonEmpty: false)
                        self.onError?("Konuşma tanıma hatası: \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    func stopListening(deliverIfNonEmpty: Bool = true) {
        silenceTimer?.cancel()
        silenceTimer = nil
        hardTimeoutTimer?.cancel()
        hardTimeoutTimer = nil

        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }

        recognitionRequest?.endAudio()
        recognitionRequest = nil

        recognitionTask?.cancel()
        recognitionTask = nil

        let captured = (latestRawTranscript.isEmpty ? liveTranscript : latestRawTranscript)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !captured.isEmpty {
            liveTranscript = captured
        }
        isListening = false

        if deliverIfNonEmpty && !hasDeliveredTranscript {
            if !captured.isEmpty {
                hasDeliveredTranscript = true
                onFinalTranscript?(captured)
            } else {
                onError?("Ses algılanamadı (boş metin). Mikrofona yakın konuşup tekrar deneyin.")
            }
        }
    }

    private func finishListeningAndDeliver(_ text: String) {
        guard !hasDeliveredTranscript else { return }
        hasDeliveredTranscript = true
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        liveTranscript = cleaned
        stopListening(deliverIfNonEmpty: false)
        if !cleaned.isEmpty {
            onFinalTranscript?(cleaned)
        }
    }

    private func scheduleSilenceTimeout(seconds: TimeInterval) {
        silenceTimer?.cancel()
        silenceTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self = self, self.isListening else { return }
            self.stopListening(deliverIfNonEmpty: true)
        }
    }

    // MARK: - Text-to-Speech (tr-TR)

    func speak(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if isListening {
            stopListening(deliverIfNonEmpty: false)
        }

        Task {
            if let route = try? await configureAudioSessionAsync() {
                activeAudioRoute = route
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
    }
}

extension SpeechManager: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
        }
    }
}
