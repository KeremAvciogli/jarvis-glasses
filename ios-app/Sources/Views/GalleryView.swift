import SwiftUI

struct GalleryView: View {
    @EnvironmentObject private var coordinator: JarvisCoordinator
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var ble: BLEManager

    @State private var mediaItems: [GalleryMediaItem] = []
    @State private var isLoading: Bool = false
    @State private var statusMessage: String = "Gözlükte Wi-Fi Galeri Modu'nu (0x13) açıp '\(BLEConstants.galleryAPSSID)' ağına bağlanın."
    @State private var selectedItem: GalleryMediaItem? = nil

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    wifiModeControlCard
                    httpConnectionCard
                    mediaGridSection
                }
                .padding(16)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Wi-Fi Galeri")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(item: $selectedItem) { item in
                MediaPreviewSheet(item: item)
            }
        }
    }

    // MARK: - BLE 0x13 / 0x14 Controls

    private var wifiModeControlCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: ble.deviceStatus.isWiFiGalleryActive ? "wifi" : "wifi.slash")
                    .foregroundColor(ble.deviceStatus.isWiFiGalleryActive ? .green : .secondary)
                    .font(.title3)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Gözlük Wi-Fi Galeri Modu")
                        .font(.subheadline.weight(.semibold))
                    Text("SoftAP: \(BLEConstants.galleryAPSSID) • \(BLEConstants.galleryDefaultBaseURL)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            HStack(spacing: 10) {
                Button {
                    coordinator.toggleWiFiGallery(enable: true)
                    statusMessage = "BLE 0x13 gönderildi. iPhone Wi-Fi'dan '\(BLEConstants.galleryAPSSID)' ağına bağlanıp 'Bağlan'a basın."
                } label: {
                    Label("Galeriyi Aç (0x13)", systemImage: "wifi")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.cyan))
                        .foregroundColor(.black)
                }

                Button {
                    coordinator.toggleWiFiGallery(enable: false)
                    statusMessage = "BLE 0x14 gönderildi. Gözlük Wi-Fi radyosu kapatıldı."
                } label: {
                    Label("Kapat (0x14)", systemImage: "xmark.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.12)))
                        .foregroundColor(.white)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.11)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    // MARK: - Local HTTP Server Connection (firmware/src/gallery.cpp: /list & /file?name=...)

    private var httpConnectionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Yerel HTTP Sunucu Adresi (/list & /file)")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)

            HStack(spacing: 8) {
                TextField(BLEConstants.galleryDefaultBaseURL, text: $settings.galleryBaseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.subheadline.monospaced())
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.5)))

                Button {
                    Task { await fetchGalleryList() }
                } label: {
                    if isLoading {
                        ProgressView()
                            .frame(width: 84, height: 38)
                    } else {
                        Text("Bağlan")
                            .font(.subheadline.weight(.semibold))
                            .frame(width: 84, height: 38)
                    }
                }
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.cyan.opacity(0.25)))
                .foregroundColor(.cyan)
                .disabled(isLoading)
            }

            Text(statusMessage)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.11)))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }

    // MARK: - Media Grid

    private var mediaGridSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Gözlük Medyaları (\(mediaItems.count))")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                Spacer()
            }

            if mediaItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.stack")
                        .font(.largeTitle)
                        .foregroundColor(.secondary)
                    Text("Henüz medya listelenmedi")
                        .font(.subheadline.weight(.medium))
                    Text("1. 'Galeriyi Aç (0x13)' butonuna basın.\n2. iPhone Wi-Fi'dan '\(BLEConstants.galleryAPSSID)' ağına bağlanın.\n3. 'Bağlan' ile http://192.168.4.1/list dosyasını çekin.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.08)))
            } else {
                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(mediaItems) { item in
                        Button {
                            selectedItem = item
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(Color.white.opacity(0.06))
                                        .frame(height: 120)

                                    if !item.isVideo && !item.name.lowercased().hasSuffix(".csv"),
                                       let url = URL(string: item.urlString) {
                                        AsyncImage(url: url) { phase in
                                            switch phase {
                                            case .success(let image):
                                                image
                                                    .resizable()
                                                    .scaledToFill()
                                                    .frame(height: 120)
                                                    .clipped()
                                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                            default:
                                                Image(systemName: "photo")
                                                    .font(.title2)
                                                    .foregroundColor(.secondary)
                                            }
                                        }
                                    } else {
                                        Image(systemName: item.isVideo ? "video.fill" : "doc.text.fill")
                                            .font(.title2)
                                            .foregroundColor(.cyan)
                                    }
                                }

                                Text(item.name)
                                    .font(.caption.weight(.medium))
                                    .foregroundColor(.white)
                                    .lineLimit(1)

                                if let sizeBytes = item.sizeBytes {
                                    Text(formatBytes(sizeBytes))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color(white: 0.11)))
                        }
                    }
                }
            }
        }
    }

    // MARK: - Firmware HTTP Client (`GET /list` -> `[{"name":..., "size":...}]`, `GET /file?name=...`)

    private struct FirmwareFileEntry: Decodable {
        let name: String
        let size: Int
    }

    private func fetchGalleryList() async {
        isLoading = true
        defer { isLoading = false }

        let base = settings.galleryBaseURL
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        guard let listURL = URL(string: "\(base)/list") else {
            statusMessage = "Geçersiz yerel sunucu URL'si."
            return
        }

        do {
            var request = URLRequest(url: listURL)
            request.timeoutInterval = 8
            let (data, response) = try await URLSession.shared.data(for: request)

            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                statusMessage = "Galeri sunucusu yanıt vermedi (SD kart hazır olmayabilir)."
                return
            }

            let decoded = try JSONDecoder().decode([FirmwareFileEntry].self, from: data)
            mediaItems = decoded.map { entry in
                let lower = entry.name.lowercased()
                let isVideo = lower.hasSuffix(".avi") || lower.hasSuffix(".mp4") || lower.hasSuffix(".mov")
                let encodedName = entry.name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? entry.name
                let fileURL = "\(base)/file?name=\(encodedName)"
                return GalleryMediaItem(
                    name: entry.name,
                    urlString: fileURL,
                    isVideo: isVideo,
                    sizeBytes: entry.size
                )
            }
            statusMessage = mediaItems.isEmpty
                ? "Bağlanıldı ancak /DCIM klasöründe dosya yok."
                : "\(mediaItems.count) dosya listelendi (/list)."
        } catch {
            statusMessage = "Yerel galeriye ulaşılamadı (\(BLEConstants.galleryAPSSID) ağına bağlı olduğunuzdan emin olun): \(error.localizedDescription)"
        }
    }

    private func formatBytes(_ bytes: Int) -> String {
        if bytes >= 1_048_576 {
            return String(format: "%.1f MB", Double(bytes) / 1_048_576.0)
        }
        return "\(max(1, bytes / 1024)) KB"
    }
}

private struct MediaPreviewSheet: View {
    let item: GalleryMediaItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                if !item.isVideo && !item.name.lowercased().hasSuffix(".csv"),
                   let url = URL(string: item.urlString) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let img):
                            img.resizable().scaledToFit()
                        default:
                            ProgressView()
                        }
                    }
                } else {
                    Image(systemName: item.isVideo ? "video.circle.fill" : "doc.text.fill")
                        .font(.system(size: 64))
                        .foregroundColor(.cyan)
                    Text(item.isVideo ? "MJPEG AVI video dosyasını Safari ile indirebilirsiniz." : "IMU CSV verisini Safari ile indirebilirsiniz.")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                }

                if let url = URL(string: item.urlString) {
                    Link("Tarayıcıda Aç / İndir", destination: url)
                        .buttonStyle(.borderedProminent)
                        .tint(.cyan)
                }
            }
            .padding()
            .navigationTitle(item.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kapat") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
