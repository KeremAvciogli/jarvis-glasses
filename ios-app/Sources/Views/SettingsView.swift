import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject private var coordinator: JarvisCoordinator
    @State private var copiedPayload = false
    @State private var showCustomAISection = false

    private let phoneAppProviders: [AIProvider] = [.gemini, .chatgpt, .claude]

    private let sampleShortcutJSON = """
    {
      "version": 1,
      "action": "ai_vision",
      "target_app": "gemini",
      "provider": "gemini",
      "query": "Önümdeki metni oku",
      "contact": null,
      "message": null,
      "raw_command": "Gemini ile önümdeki metni oku",
      "has_image": true,
      "timestamp": "2026-12-16T09:30:00Z"
    }
    """

    var body: some View {
        NavigationStack {
            Form {
                defaultPhoneAppSection
                shortcutAndAudioSection
                shortcutGuideSection
                permissionsSection
                optionalCustomAISection
            }
            .scrollContentBackground(.hidden)
            .background(Color.black)
            .navigationTitle("Ayarlar")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                coordinator.speechManager.refreshPermissions()
            }
        }
    }

    // MARK: - 1. Default Phone App AI (0 TL, No Paid API)

    private var defaultPhoneAppSection: some View {
        Section {
            Picker("Varsayılan AI Uygulaması", selection: $coordinator.settings.defaultAIProvider) {
                ForEach(phoneAppProviders) { provider in
                    Label(provider.displayName, systemImage: provider.systemIcon)
                        .tag(provider)
                }
                if coordinator.settings.defaultAIProvider == .custom {
                    Label(AIProvider.custom.displayName, systemImage: AIProvider.custom.systemIcon)
                        .tag(AIProvider.custom)
                }
            }

            Text("0 TL / API'siz Çalışma: Tüm AI ve uygulama komutları telefonunuzdaki yüklü uygulamalar ve `Jarvis_Router` Kestirmesi üzerinden çalışır. Komut içinde \"Claude kullanarak...\" veya \"ChatGPT'ye sor...\" derseniz yalnızca o istek o uygulamaya gider.")
                .font(.caption)
                .foregroundColor(.secondary)
        } header: {
            Text("Varsayılan Telefon Uygulaması (0 TL)")
        }
    }

    // MARK: - 2. Direct Bridge / Jarvis_Router Shortcut & Audio

    private var shortcutAndAudioSection: some View {
        Section {
            Toggle("Kestirmesiz Doğrudan Mod (Önerilen)", isOn: $coordinator.settings.useDirectAppBridge)
                .tint(.cyan)

            Text(coordinator.settings.useDirectAppBridge
                 ? "Aktif: Hiçbir iOS Kestirmesi kurmadan Gemini, ChatGPT, Claude, WhatsApp, Spotify ve Haritalar doğrudan URL Scheme ile açılır."
                 : "Kapalı: Komutlar `Jarvis_Router` iOS Kestirmesine (Alarm / Notlar / Ev Otomasyonu dahil) gönderilir.")
                .font(.caption)
                .foregroundColor(.secondary)

            Toggle("Yanıtları Kulaklığa Sesli Oku (tr-TR)", isOn: $coordinator.settings.autoSpeakResponses)

            if !coordinator.settings.useDirectAppBridge {
                TextField("Ana Kestirme Adı", text: $coordinator.settings.shortcutName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Button {
                    coordinator.testMasterShortcut()
                } label: {
                    Label("Jarvis_Router Kestirmesini Test Et", systemImage: "play.circle.fill")
                        .foregroundColor(.cyan)
                }
            }
        } header: {
            Text("Uygulama Köprüsü ve Ses")
        }
    }

    // MARK: - 3. Jarvis_Router Setup Guide

    private var shortcutGuideSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("1. iPhone Kestirmeler uygulamasında adı tam olarak `Jarvis_Router` olan yeni bir kestirme oluşturun.")
                Text("2. İlk adım olarak 'Kestirme Girişinden Sözlük Al' (Get Dictionary from Input) ekleyin.")
                Text("3. `action` alanına göre dallanın: `ai_query`, `ai_vision`, `whatsapp`, `phone_call`, `spotify`, `maps`, `alarm`, `notes`, `smart_home`.")
                Text("4. `has_image` değeri `true` ise 'Panodan Al' (Get Clipboard) ile gözlüğün çektiği kareyi alıp seçili AI (`provider`: `gemini` / `chatgpt` / `claude`) uygulamasına iletin.")
                Text("5. Detaylı adım adım kurulum için proje içindeki `JARVIS_ROUTER_REHBERI.md` belgesine bakın.")
            }
            .font(.caption)
            .foregroundColor(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Örnek JSON Payload")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Button(copiedPayload ? "Kopyalandı" : "Kopyala") {
                        UIPasteboard.general.string = sampleShortcutJSON
                        copiedPayload = true
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.cyan)
                }

                Text(sampleShortcutJSON)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundColor(.cyan)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.6)))
            }
        } header: {
            Text("Jarvis_Router Kestirme Kurulumu")
        }
    }

    // MARK: - 4. Permissions

    private var permissionsSection: some View {
        Section {
            permissionRow(
                title: "Bluetooth (Kerem_Meta_BLE)",
                granted: coordinator.bleManager.connectionState != .unauthorized,
                detail: coordinator.bleManager.isSimulationMode
                    ? "Simülasyon Modu Aktif"
                    : coordinator.bleManager.connectionState.label
            )

            permissionRow(
                title: "Mikrofon",
                granted: coordinator.speechManager.microphoneAuthorized,
                detail: coordinator.speechManager.microphoneAuthorized ? "İzin Verildi" : "İzin Gerekli"
            )

            permissionRow(
                title: "Türkçe Konuşma Tanıma",
                granted: coordinator.speechManager.speechAuthorized,
                detail: coordinator.speechManager.speechAuthorized ? "İzin Verildi" : "İzin Gerekli"
            )

            Button {
                Task { await coordinator.speechManager.requestPermissions() }
            } label: {
                Label("Mikrofon ve Konuşma İznini İste", systemImage: "checkmark.shield")
            }

            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Label("iOS Uygulama Ayarlarını Aç", systemImage: "arrow.up.forward.app")
            }
        } header: {
            Text("İzin Durumu")
        }
    }

    // MARK: - 5. Optional Custom AI (Collapsed DisclosureGroup at Bottom)

    private var optionalCustomAISection: some View {
        Section {
            DisclosureGroup(isExpanded: $showCustomAISection) {
                Toggle("Varsayılan olarak Özel AI kullan", isOn: Binding(
                    get: { coordinator.settings.defaultAIProvider == .custom },
                    set: { enabled in
                        coordinator.settings.defaultAIProvider = enabled ? .custom : .gemini
                    }
                ))

                TextField("Base URL (ör. http://192.168.1.50:11434/v1)", text: $coordinator.settings.customAIBaseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)

                TextField("Model Adı (ör. llava / gpt-4o-mini)", text: $coordinator.settings.customAIModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                SecureField("API Anahtarı (Keychain'de saklanır)", text: $coordinator.settings.customAIAPIKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                Text("İleride kendi yerel sunucunuzu (Ollama / vLLM) veya OpenAI-uyumlu uç noktanızı bağlamak isterseniz buradan etkinleştirebilirsiniz. Normal 0 TL kullanımda doldurmanız gerekmez.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            } label: {
                Label("Özel AI (Kendi Sunucun / İsteğe Bağlı)", systemImage: "cpu")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.secondary)
            }
        }
    }

    private func permissionRow(title: String, granted: Bool, detail: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(granted ? .green : .orange)
        }
    }
}
