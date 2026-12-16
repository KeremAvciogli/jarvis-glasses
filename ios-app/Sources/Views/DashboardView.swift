import SwiftUI

/// Ana ekran: 4 sade blok. Her blok yalnızca kendi okuduğu nesneyi gözler; ör. canlı transkript
/// değişince sadece komut bloğu yeniden çizilir (DashboardView'ın kendisi hiçbir nesneyi gözlemez).
struct DashboardView: View {
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    SetupBlock()        // (a) Tek Tıkla Hazırla
                    CommandBlock()      // (b) Sesli + Yazılı Komut
                    DiagnosticBlock()   // (c) Son İşlem Teşhisi
                    GlassesBlock()      // (d) Sanal Gözlük / BLE
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("KeremMeta Jarvis")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { ActiveAIBadge() }
            }
        }
    }
}

// MARK: - Shared Styling

private extension View {
    func card(border: Color = Color.white.opacity(0.08)) -> some View {
        padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.11)))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(border, lineWidth: 1))
    }
}

private struct BlockTitle: View {
    let text: String
    let icon: String

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundColor(.secondary)
            .textCase(.uppercase)
    }
}

private struct ActiveAIBadge: View {
    @EnvironmentObject private var coordinator: JarvisCoordinator
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        let temporary = coordinator.activeTemporaryProvider
        let provider = temporary ?? settings.defaultAIProvider
        HStack(spacing: 5) {
            Image(systemName: provider.systemIcon).font(.caption2)
            Text(provider.shortBadge).font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(temporary != nil ? Color.orange.opacity(0.25) : Color.cyan.opacity(0.2)))
        .foregroundColor(temporary != nil ? .orange : .cyan)
    }
}

// MARK: - (a) Tek Tıkla Hazırla

private struct SetupBlock: View {
    @EnvironmentObject private var coordinator: JarvisCoordinator

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                coordinator.runOneTapSetup()
            } label: {
                HStack(spacing: 10) {
                    if coordinator.isRunningOneTapSetup {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: coordinator.oneTapSetupCompleted ? "checkmark.seal.fill" : "wand.and.stars")
                            .font(.headline)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tek Tıkla Hazırla").font(.subheadline.bold())
                        Text("İzinler • Sanal Gözlük • Doğrudan Köprü • CRC-16").font(.caption2).opacity(0.85)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 14).fill(coordinator.oneTapSetupCompleted ? Color.green : Color.cyan))
                .foregroundColor(.black)
            }
            .disabled(coordinator.isRunningOneTapSetup)

            ForEach(coordinator.setupSteps) { step in
                HStack(alignment: .top, spacing: 8) {
                    StepIcon(state: step.state).frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(step.title).font(.caption.weight(.semibold)).foregroundColor(.white)
                        Text(step.detail).font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
        }
    }
}

private struct StepIcon: View {
    let state: SetupStepState

    var body: some View {
        switch state {
        case .pending: Image(systemName: "circle").font(.caption).foregroundColor(.secondary)
        case .running: ProgressView().scaleEffect(0.7)
        case .success: Image(systemName: "checkmark.circle.fill").font(.caption).foregroundColor(.green)
        case .warning: Image(systemName: "exclamationmark.triangle.fill").font(.caption).foregroundColor(.orange)
        }
    }
}

// MARK: - (b) Sesli + Yazılı Komut

private struct CommandBlock: View {
    @EnvironmentObject private var coordinator: JarvisCoordinator
    @EnvironmentObject private var speech: SpeechManager
    @State private var text = ""
    @FocusState private var fieldFocused: Bool

    private let samples = [
        "spotifyda tarkan aç",
        "Gemini'ye bugün hava nasıl sor",
        "ChatGPT'ye kuantum nedir sor",
        "Claude'a kısa bir şiir yaz",
        "WhatsApp'tan anneme geliyorum diye mesaj at"
    ]

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                BlockTitle(text: "Komut", icon: "mic")
                Spacer()
                if coordinator.isProcessingCommand { ProgressView().scaleEffect(0.8) }
                if speech.isSpeaking {
                    Button("Sesi Sustur") { speech.stopSpeaking() }
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.orange)
                }
            }

            Button {
                fieldFocused = false
                coordinator.toggleVoiceCommand()
            } label: {
                Label(
                    speech.isListening ? "Durdur ve Çalıştır" : "Sesli Komut (tr-TR)",
                    systemImage: speech.isListening ? "stop.circle.fill" : "mic.fill"
                )
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 14).fill(speech.isListening ? Color.red.opacity(0.9) : Color.cyan))
                .foregroundColor(speech.isListening ? .white : .black)
            }

            if speech.isListening {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Dinleniyor • \(String(format: "%.1f", SpeechManager.silenceTimeout)) sn sessizlik veya \(Int(SpeechManager.maxListenDuration)) sn sonra çalışır")
                        .font(.caption2)
                        .foregroundColor(.cyan)

                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.12))
                            Capsule()
                                .fill(Color.cyan)
                                .frame(width: max(6, geo.size.width * CGFloat(speech.audioLevel)))
                                .animation(.linear(duration: 0.1), value: speech.audioLevel)
                        }
                    }
                    .frame(height: 5)

                    Text(speech.liveTranscript.isEmpty ? "Konuşmanız bekleniyor..." : speech.liveTranscript)
                        .font(.body)
                        .foregroundColor(.white)
                }
            }

            HStack(spacing: 8) {
                TextField("ör. spotifyda tarkan aç", text: $text)
                    .focused($fieldFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .onSubmit(send)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.5)))

                Button(action: send) {
                    Text("Gönder")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(trimmed.isEmpty ? Color.white.opacity(0.08) : Color.cyan))
                        .foregroundColor(trimmed.isEmpty ? .gray : .black)
                }
                .disabled(trimmed.isEmpty)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(samples, id: \.self) { sample in
                        Button(sample) { text = sample }
                            .font(.caption2)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                            .foregroundColor(.cyan)
                    }
                }
            }

            Text("Ses yolu: \(speech.activeAudioRoute)")
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .card(border: speech.isListening ? Color.cyan.opacity(0.5) : Color.white.opacity(0.08))
    }

    private func send() {
        guard !trimmed.isEmpty else { return }
        let command = trimmed
        text = ""
        fieldFocused = false
        coordinator.submitManualCommand(command)
    }
}

// MARK: - (c) Son İşlem Teşhisi

private struct DiagnosticBlock: View {
    @EnvironmentObject private var coordinator: JarvisCoordinator
    @State private var showFeed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                BlockTitle(text: "Son İşlem Teşhisi", icon: "stethoscope")
                Spacer()
                if let diag = coordinator.lastDiagnostic {
                    Text(diag.succeeded ? "Başarılı" : "Hata")
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill((diag.succeeded ? Color.green : Color.orange).opacity(0.22)))
                        .foregroundColor(diag.succeeded ? .green : .orange)
                }
            }

            if let diag = coordinator.lastDiagnostic {
                DiagnosticRow(label: diag.source.rawValue, value: diag.inputText)
                DiagnosticRow(label: "target_app", value: diag.detectedTargetApp)
                DiagnosticRow(label: "query", value: diag.detectedQuery)
                DiagnosticRow(label: "URL", value: diag.openedURL)
                DiagnosticRow(label: "Sonuç", value: diag.statusDetail)
            } else {
                Text("Henüz komut yok. Sesli komut verin veya yukarıya \"spotifyda tarkan aç\" yazıp Gönder'e basın.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            if let reply = coordinator.entries.first(where: { $0.role == .assistant }) {
                Divider().overlay(Color.white.opacity(0.08))
                Text(reply.text).font(.subheadline).foregroundColor(.white)
                if let image = reply.image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }

            DisclosureGroup(isExpanded: $showFeed) {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(coordinator.entries) { ConversationRow(entry: $0) }
                }
                .padding(.top, 6)
            } label: {
                Text("Akış (son \(coordinator.entries.count))")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
            }
            .tint(.secondary)
        }
        .card(border: borderColor)
    }

    private var borderColor: Color {
        guard let diag = coordinator.lastDiagnostic else { return Color.white.opacity(0.08) }
        return diag.succeeded ? Color.green.opacity(0.35) : Color.orange.opacity(0.45)
    }
}

private struct DiagnosticRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: 74, alignment: .leading)
            Text(value)
                .font(.caption2.monospaced())
                .foregroundColor(.white)
                .lineLimit(3)
                .textSelection(.enabled)
        }
    }
}

// MARK: - (d) Sanal Gözlük / BLE

private struct GlassesBlock: View {
    @EnvironmentObject private var coordinator: JarvisCoordinator
    @EnvironmentObject private var ble: BLEManager
    @EnvironmentObject private var speech: SpeechManager

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle().fill(indicatorColor).frame(width: 12, height: 12)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                    Text("\(ble.deviceStatus.statusTitle) • \(ble.deviceStatus.statusDetail)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                if ble.deviceStatus.isRecordingVideo {
                    Text("REC").font(.caption2.bold())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.red)).foregroundColor(.white)
                }
                if let code = ble.deviceStatus.lastEventCode {
                    Text(String(format: "0x%02X", code)).font(.caption.monospaced()).foregroundColor(.cyan)
                }
                if !ble.isSimulationMode {
                    Button { ble.reconnect() } label: { Image(systemName: "arrow.clockwise") }
                        .foregroundColor(.cyan)
                        .accessibilityLabel("Yeniden Bağlan")
                }
            }

            Toggle(isOn: $ble.isSimulationMode) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sanal Gözlük Modu").font(.subheadline.weight(.semibold)).foregroundColor(.white)
                    Text("Açıkken Bluetooth taraması ve yeniden bağlanma tamamen durur").font(.caption2).foregroundColor(.secondary)
                }
            }
            .tint(.purple)

            HStack(spacing: 10) {
                if ble.isSimulationMode {
                    actionButton(speech.isListening ? "Durdur ve Çalıştır" : "Sanal Hey Jarvis (0x01)",
                                 icon: speech.isListening ? "stop.fill" : "waveform", color: .purple) {
                        coordinator.triggerSimulatedWakeWord()
                    }
                    actionButton("Sanal Görsel AI (0x10)", icon: "eye", color: .orange) {
                        coordinator.runSimulatedVisualAITest()
                    }
                    .disabled(coordinator.isProcessingCommand)
                } else {
                    actionButton("Anlık Kare (0x10)", icon: "camera.viewfinder", color: .cyan) {
                        coordinator.captureInstantFrame()
                    }
                    .disabled(coordinator.isProcessingCommand || !ble.connectionState.isConnected)
                }
            }

            if let progress = ble.imageTransferProgress {
                ProgressView(value: progress) {
                    Text("BLE görüntü akışı %\(Int(progress * 100))").font(.caption2).foregroundColor(.orange)
                }
                .tint(.orange)
            }
        }
        .card(border: ble.isSimulationMode ? Color.purple.opacity(0.5) : Color.white.opacity(0.08))
    }

    private func actionButton(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 10).fill(color.opacity(0.25)))
                .foregroundColor(.white)
        }
    }

    private var headline: String {
        if ble.isSimulationMode { return "Sanal Gözlük Bağlı (Simülasyon)" }
        return ble.connectionState.label
    }

    private var indicatorColor: Color {
        if ble.isSimulationMode { return .purple }
        switch ble.connectionState {
        case .connected: return .green
        case .scanning, .connecting, .reconnecting: return .orange
        case .poweredOff, .unauthorized, .disconnected: return .red
        }
    }
}

// MARK: - Feed Row

private struct ConversationRow: View {
    let entry: ConversationEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(roleLabel).font(.caption2.bold()).foregroundColor(roleColor)
                if let provider = entry.providerBadge { badge(provider, color: .cyan) }
                if let action = entry.actionBadge { badge(action, color: .purple) }
                Spacer()
                Text(entry.timestamp, style: .time).font(.caption2).foregroundColor(.secondary)
            }
            Text(entry.text)
                .font(.caption)
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
            if let image = entry.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 140)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.08)))
    }

    private var roleLabel: String {
        switch entry.role {
        case .user: return "SİZ"
        case .assistant: return "JARVIS"
        case .system: return "SİSTEM"
        }
    }

    private var roleColor: Color {
        switch entry.role {
        case .user: return .cyan
        case .assistant: return .green
        case .system: return .secondary
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.22)))
            .foregroundColor(color)
    }
}
