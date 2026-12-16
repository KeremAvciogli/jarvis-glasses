import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var coordinator: JarvisCoordinator
    @State private var manualCommandText: String = ""

    private let cardBackground = Color(white: 0.11)
    private let borderColor = Color.white.opacity(0.08)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    oneTapSetupCard
                    connectionAndStatusCards
                    simulationModeCard
                    actionButtonsSection
                    liveActivityBanner
                    writtenCommandTestCard
                    lastDiagnosticCard
                    conversationFeedSection
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("KeremMeta Jarvis")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    activeAIBadge
                }
            }
        }
    }

    // MARK: - Header Badge

    private var activeAIBadge: some View {
        let provider = coordinator.activeTemporaryProvider ?? coordinator.settings.defaultAIProvider
        return HStack(spacing: 5) {
            Image(systemName: provider.systemIcon)
                .font(.caption2)
            Text(provider.shortBadge)
                .font(.caption.weight(.semibold))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(coordinator.activeTemporaryProvider != nil ? Color.orange.opacity(0.25) : Color.cyan.opacity(0.2))
        )
        .foregroundColor(coordinator.activeTemporaryProvider != nil ? .orange : .cyan)
    }

    // MARK: - One-Tap Automatic Setup Card

    private var oneTapSetupCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                coordinator.runOneTapSetup()
            } label: {
                HStack(spacing: 10) {
                    if coordinator.isRunningOneTapSetup {
                        ProgressView()
                            .tint(.black)
                    } else {
                        Image(systemName: coordinator.oneTapSetupCompleted ? "checkmark.seal.fill" : "wand.and.stars")
                            .font(.headline)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tek Tıkla Her Şeyi Kur & Hazırla")
                            .font(.subheadline.bold())
                        Text("İzinler • Sanal Gözlük • Doğrudan Köprü • CRC-16 Testi")
                            .font(.caption2)
                            .opacity(0.85)
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .frame(maxWidth: .infinity)
                .background(
                    LinearGradient(
                        colors: coordinator.oneTapSetupCompleted
                            ? [Color.green, Color.cyan]
                            : [Color.cyan, Color(red: 0.15, green: 0.55, blue: 0.95)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .foregroundColor(.black)
                .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            .disabled(coordinator.isRunningOneTapSetup)

            if !coordinator.setupSteps.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(coordinator.setupSteps) { step in
                        HStack(alignment: .top, spacing: 8) {
                            stepIcon(for: step.state)
                                .frame(width: 18, height: 18)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(step.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.white)
                                Text(step.detail)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(cardBackground))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(borderColor, lineWidth: 1))
            }
        }
    }

    @ViewBuilder
    private func stepIcon(for state: SetupStepState) -> some View {
        switch state {
        case .pending:
            Image(systemName: "circle")
                .font(.caption)
                .foregroundColor(.secondary)
        case .running:
            ProgressView()
                .scaleEffect(0.7)
        case .success:
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundColor(.green)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundColor(.orange)
        }
    }

    // MARK: - BLE & Glasses Status Cards

    private var connectionAndStatusCards: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Circle()
                    .fill(bleIndicatorColor)
                    .frame(width: 12, height: 12)

                VStack(alignment: .leading, spacing: 3) {
                    Text(connectionHeadline)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                    Text("Ses Yolu: \(coordinator.speechManager.activeAudioRoute)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    coordinator.bleManager.reconnect()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .padding(8)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .foregroundColor(.cyan)
                .accessibilityLabel("Yeniden Bağlan")
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16).fill(cardBackground))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(borderColor, lineWidth: 1))

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(coordinator.bleManager.deviceStatus.statusTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)

                        if coordinator.bleManager.deviceStatus.isRecordingVideo {
                            Text("REC")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.red))
                                .foregroundColor(.white)
                        }
                    }

                    Text(coordinator.bleManager.deviceStatus.statusDetail)
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                if let code = coordinator.bleManager.deviceStatus.lastEventCode {
                    Text(String(format: "0x%02X", code))
                        .font(.caption.monospaced().weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
                        .foregroundColor(.cyan)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16).fill(cardBackground))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(borderColor, lineWidth: 1))
        }
    }

    // MARK: - Virtual Glasses Simulation Mode

    private var simulationModeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { coordinator.bleManager.isSimulationMode },
                set: { coordinator.bleManager.isSimulationMode = $0 }
            )) {
                HStack(spacing: 8) {
                    Image(systemName: "eyeglasses")
                        .foregroundColor(.purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sanal Gözlük Modu (Simülasyon)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Text("Açıkken BLE taraması durur; ESP32 olmadan test edilir")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .tint(.purple)

            if coordinator.bleManager.isSimulationMode {
                HStack(spacing: 10) {
                    Button {
                        coordinator.triggerSimulatedWakeWord()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: coordinator.speechManager.isListening ? "stop.fill" : "waveform.circle.fill")
                            Text(coordinator.speechManager.isListening ? "Bitir & Çalıştır" : "Sanal Hey Jarvis (0x01)")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.purple.opacity(0.28)))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.purple.opacity(0.6), lineWidth: 1))
                        .foregroundColor(.white)
                    }

                    Button {
                        coordinator.runSimulatedVisualAITest()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "eye.circle.fill")
                            Text("Sanal Görsel AI (0x10)")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.24)))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.orange.opacity(0.6), lineWidth: 1))
                        .foregroundColor(.white)
                    }
                    .disabled(coordinator.isProcessingCommand)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(cardBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(coordinator.bleManager.isSimulationMode ? Color.purple.opacity(0.5) : borderColor, lineWidth: 1)
        )
    }

    // MARK: - Primary Action Buttons

    private var actionButtonsSection: some View {
        HStack(spacing: 12) {
            Button {
                coordinator.triggerHeyJarvisTest()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: coordinator.speechManager.isListening ? "stop.circle.fill" : "mic.fill")
                        .font(.headline)
                    Text(coordinator.speechManager.isListening ? "Dinlemeyi Bitir ve Çalıştır" : "Hey Jarvis Test")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(coordinator.speechManager.isListening ? Color.red.opacity(0.9) : Color.cyan)
                )
                .foregroundColor(coordinator.speechManager.isListening ? .white : .black)
            }

            Button {
                coordinator.captureInstantFrame()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "camera.viewfinder")
                        .font(.headline)
                    Text("Anlık Kare Çek")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.12)))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.cyan.opacity(0.45), lineWidth: 1))
                .foregroundColor(.white)
            }
            .disabled(coordinator.isProcessingCommand)
        }
    }

    // MARK: - Live Speech & BLE Image Stream Banner

    @ViewBuilder
    private var liveActivityBanner: some View {
        if coordinator.speechManager.isListening {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "waveform")
                        .foregroundColor(.cyan)
                    Text("Türkçe Komut Dinleniyor (1.5sn sessizlik / 8sn max)...")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.cyan)
                    Spacer()
                }

                Text(coordinator.speechManager.liveTranscript.isEmpty ? "Konuşmanız bekleniyor..." : coordinator.speechManager.liveTranscript)
                    .font(.body)
                    .foregroundColor(.white)

                Button {
                    coordinator.finishListeningAndRun()
                } label: {
                    Label("Dinlemeyi Bitir ve Çalıştır", systemImage: "play.fill")
                        .font(.caption.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.red.opacity(0.85)))
                        .foregroundColor(.white)
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.cyan.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.cyan.opacity(0.35), lineWidth: 1))
        }

        if let progress = coordinator.bleManager.imageTransferProgress {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("BLE Görüntü Akışı Alınıyor...")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.orange)
                    Spacer()
                    Text("\(Int(progress * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundColor(.orange)
                }
                ProgressView(value: progress)
                    .tint(.orange)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.orange.opacity(0.12)))
        }
    }

    // MARK: - Written Command Test Row

    private var writtenCommandTestCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Yazılı Komut Testi")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .textCase(.uppercase)

            HStack(spacing: 8) {
                TextField("ör. spotifyda tarkan aç", text: $manualCommandText)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.5)))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(borderColor, lineWidth: 1))
                    .onSubmit { sendManualCommand() }

                Button(action: sendManualCommand) {
                    Text("Gönder")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(manualCommandText.trimmingCharacters(in: .whitespaces).isEmpty ? Color.white.opacity(0.08) : Color.cyan)
                        )
                        .foregroundColor(manualCommandText.trimmingCharacters(in: .whitespaces).isEmpty ? .gray : .black)
                }
                .disabled(manualCommandText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(borderColor, lineWidth: 1))
    }

    // MARK: - Last Operation Diagnostic Card

    @ViewBuilder
    private var lastDiagnosticCard: some View {
        if let diag = coordinator.lastDiagnostic {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: diag.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(diag.succeeded ? .green : .orange)
                    Text("Son İşlem Teşhisi")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white)
                    Spacer()
                    Text(diag.succeeded ? "Başarılı" : "Hata")
                        .font(.caption2.bold())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(diag.succeeded ? Color.green.opacity(0.22) : Color.orange.opacity(0.22)))
                        .foregroundColor(diag.succeeded ? .green : .orange)
                }

                diagnosticRow(label: "Metin", value: diag.inputText)
                diagnosticRow(label: "Hedef / Query", value: "\(diag.detectedTargetApp) • \(diag.detectedQuery)")
                diagnosticRow(label: "URL", value: diag.openedURL)
                diagnosticRow(label: "Sonuç", value: diag.statusDetail)
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.09)))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .stroke(diag.succeeded ? Color.green.opacity(0.35) : Color.orange.opacity(0.45), lineWidth: 1)
            )
        }
    }

    private func diagnosticRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("\(label):")
                .font(.caption2.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: 78, alignment: .leading)
            Text(value)
                .font(.caption2.monospaced())
                .foregroundColor(.white)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
    }

    // MARK: - Live Command / Response Feed (Max 30 entries)

    private var conversationFeedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Canlı Akış (Son \(coordinator.entries.count)/30)")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                Spacer()
                if coordinator.speechManager.isSpeaking {
                    Button("Sesi Sustur") {
                        coordinator.speechManager.stopSpeaking()
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.orange)
                }
            }

            LazyVStack(spacing: 10) {
                ForEach(coordinator.entries) { entry in
                    ConversationRow(entry: entry)
                }
            }
        }
    }

    // MARK: - Helpers

    private func sendManualCommand() {
        let text = manualCommandText
        manualCommandText = ""
        coordinator.submitManualCommand(text)
    }

    private var connectionHeadline: String {
        if coordinator.bleManager.connectionState.isConnected {
            return coordinator.bleManager.connectionState.label
        }
        if coordinator.bleManager.isSimulationMode {
            return "Sanal Gözlük Bağlı (Simülasyon)"
        }
        return coordinator.bleManager.connectionState.label
    }

    private var bleIndicatorColor: Color {
        if coordinator.bleManager.connectionState.isConnected {
            return .green
        }
        if coordinator.bleManager.isSimulationMode {
            return .purple
        }
        switch coordinator.bleManager.connectionState {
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(roleLabel)
                    .font(.caption2.bold())
                    .foregroundColor(roleColor)

                if let provider = entry.providerBadge {
                    badge(provider, color: .cyan)
                }

                if let action = entry.actionBadge {
                    badge(action, color: .purple)
                }

                Spacer()

                Text(entry.timestamp, style: .time)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            Text(entry.text)
                .font(.subheadline)
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)

            if let image = entry.image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(backgroundColor))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.06), lineWidth: 1))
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

    private var backgroundColor: Color {
        switch entry.role {
        case .user: return Color.cyan.opacity(0.10)
        case .assistant: return Color(white: 0.13)
        case .system: return Color(white: 0.08)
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
