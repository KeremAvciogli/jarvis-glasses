import AVFoundation
import Combine
import Foundation
import Speech

@MainActor
final class SpeechManager: NSObject, ObservableObject {
    @Published private(set) var isListening: Bool = false
    @Published private(set) var isSpeaking: Bool = false
    @Published private(set) var liveTranscript: String = ""
    @Published private(set) var activeAudioRoute: String = "Varsayılan"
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
    private var hasDeliveredTranscript = false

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

    // MARK: - Audio Session Routing (Prioritize Kerem_Meta Headset/Mic)

    func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
        )
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        // Prioritize Kerem_Meta Bluetooth HFP input if connected, else any Bluetooth HFP input
        if let inputs = session.availableInputs {
            if let keremInput = inputs.first(where: {
                $0.portType == .bluetoothHFP && $0.portName.localizedCaseInsensitiveContains(preferredBluetoothName)
            }) {
                try? session.setPreferredInput(keremInput)
            } else if let anyBT = inputs.first(where: { $0.portType == .bluetoothHFP }) {
                try? session.setPreferredInput(anyBT)
            }
        }

        let currentInputs = session.currentRoute.inputs.map(\.portName).joined(separator: ", ")
        let currentOutputs = session.currentRoute.outputs.map(\.portName).joined(separator: ", ")
        activeAudioRoute = currentInputs.isEmpty ? currentOutputs : "\(currentInputs) / \(currentOutputs)"
    }

    // MARK: - Speech Recognition (tr-TR)

    func startListening() {
        refreshPermissions()
        guard microphoneAuthorized && speechAuthorized else {
            Task {
                await requestPermissions()
                if microphoneAuthorized && speechAuthorized {
                    self.beginRecognitionSession()
                } else {
                    self.onError?("Mikrofon veya Türkçe konuşma tanıma izni verilmedi.")
                }
            }
            return
        }
        beginRecognitionSession()
    }

    private func beginRecognitionSession() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        stopListening(deliverIfNonEmpty: false)

        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            onError?("Türkçe konuşma tanıma servisi şu anda kullanılamıyor.")
            return
        }

        do {
            try configureAudioSession()
        } catch {
            onError?("Ses oturumu başlatılamadı: \(error.localizedDescription)")
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = false
        }
        self.recognitionRequest = request
        self.liveTranscript = ""
        self.hasDeliveredTranscript = false

        let inputNode = audioEngine.inputNode
        let recordingFormat = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak request] buffer, _ in
            request?.append(buffer)
        }

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            onError?("Mikrofon akışı başlatılamadı: \(error.localizedDescription)")
            stopListening(deliverIfNonEmpty: false)
            return
        }

        isListening = true
        scheduleSilenceTimeout(seconds: 6.0)

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self = self else { return }

                if let result = result {
                    let transcript = result.bestTranscription.formattedString
                    self.liveTranscript = transcript

                    if result.isFinal {
                        self.finishListeningAndDeliver(transcript)
                        return
                    } else if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        // Once user starts speaking, auto-finalize after 2.0s of silence
                        self.scheduleSilenceTimeout(seconds: 2.0)
                    }
                }

                if let error = error {
                    // Ignore normal cancellation errors when we already finalized
                    if !self.hasDeliveredTranscript {
                        let current = self.liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !current.isEmpty {
                            self.finishListeningAndDeliver(current)
                        } else if self.isListening {
                            self.stopListening(deliverIfNonEmpty: false)
                            self.onError?("Ses algılama sonlandı: \(error.localizedDescription)")
                        }
                    }
                }
            }
        }
    }

    func stopListening(deliverIfNonEmpty: Bool = true) {
        silenceTimer?.cancel()
        silenceTimer = nil

        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }

        recognitionRequest?.endAudio()
        recognitionRequest = nil

        recognitionTask?.cancel()
        recognitionTask = nil

        let captured = liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        isListening = false

        if deliverIfNonEmpty && !captured.isEmpty && !hasDeliveredTranscript {
            hasDeliveredTranscript = true
            onFinalTranscript?(captured)
        }
    }

    private func finishListeningAndDeliver(_ text: String) {
        guard !hasDeliveredTranscript else { return }
        hasDeliveredTranscript = true
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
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

        try? configureAudioSession()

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
