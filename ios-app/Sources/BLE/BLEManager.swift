import Combine
import CoreBluetooth
import Foundation
import UIKit

enum BLEManagerError: LocalizedError {
    case notConnected
    case characteristicUnavailable
    case imageTransferTimeout
    case transferFailed(String)

    var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Kerem_Meta_BLE gözlüğüne bağlı değil."
        case .characteristicUnavailable:
            return "BLE komut karakteristiği henüz hazır değil."
        case .imageTransferTimeout:
            return "Gözlükten görüntü akışı zaman aşımına uğradı."
        case .transferFailed(let reason):
            return reason
        }
    }
}

@MainActor
final class BLEManager: NSObject, ObservableObject {
    @Published private(set) var connectionState: BLEConnectionState = .disconnected
    @Published private(set) var deviceStatus = DeviceStatus()
    @Published private(set) var imageTransferProgress: Double? = nil

    /// Sanal Gözlük Modu: ESP32 olmadan 0x01 / 0x10-0x14 akışını test eder.
    /// Açıkken CoreBluetooth tamamen boşta kalır: tarama yok, bekleyen bağlantı yok, yeniden bağlanma yok.
    @Published var isSimulationMode: Bool = false {
        didSet {
            guard oldValue != isSimulationMode else { return }
            UserDefaults.standard.set(isSimulationMode, forKey: Self.simulationModeKey)
            if isSimulationMode {
                shutdownPhysicalBLE()
                deviceStatus.statusTitle = "Sanal Gözlük Aktif"
                deviceStatus.statusDetail = "Simülasyon modu açık (BLE taraması ve yeniden bağlanma durduruldu)"
            } else {
                deviceStatus.statusTitle = "Bağlantı Bekleniyor"
                deviceStatus.statusDetail = "Kerem_Meta_BLE aranıyor"
                ensureCentralManager()
                startAutoConnect()
            }
        }
    }

    // Event hooks for JarvisCoordinator
    var onWakeWordReceived: (() -> Void)?
    var onStatusEventReceived: ((BLEEventCode, Data) -> Void)?
    var onErrorMessage: ((String) -> Void)?

    /// Yalnızca fiziksel mod gerektiğinde oluşturulur (sanal modda Bluetooth izni / güç uyarısı tetiklenmez).
    private var centralManager: CBCentralManager?
    private var connectedPeripheral: CBPeripheral?
    private var eventNotifyChar: CBCharacteristic?
    private var commandWriteChar: CBCharacteristic?
    private var imageStreamChar: CBCharacteristic?

    private let imageAssembler = BLEImageAssembler()
    private var pendingImageContinuation: CheckedContinuation<AssembledImageResult, Error>?
    private var imageTimeoutTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?

    private static let lastPeripheralKey = "keremmeta.ble.lastPeripheralUUID"
    private static let simulationModeKey = "keremmeta.ble.simulationMode"
    private static let retryDelayNanos: UInt64 = 3_000_000_000
    private static let connectOptions: [String: Any] = [
        CBConnectPeripheralOptionNotifyOnConnectionKey: true,
        CBConnectPeripheralOptionNotifyOnDisconnectionKey: true
    ]

    override init() {
        super.init()
        // init içinde didSet çalışmaz: durum burada elle kurulur
        isSimulationMode = UserDefaults.standard.bool(forKey: Self.simulationModeKey)
        if isSimulationMode {
            deviceStatus.statusTitle = "Sanal Gözlük Aktif"
            deviceStatus.statusDetail = "Simülasyon modu açık (donanım gerekmez)"
        } else {
            ensureCentralManager()
        }
    }

    // MARK: - Public Controls

    func startAutoConnect() {
        guard !isSimulationMode, let central = centralManager, central.state == .poweredOn else { return }
        if let p = connectedPeripheral, p.state == .connected || p.state == .connecting { return }

        let known = central.retrieveConnectedPeripherals(withServices: [BLEConstants.serviceUUID]).first
            ?? UserDefaults.standard.string(forKey: Self.lastPeripheralKey)
                .flatMap(UUID.init(uuidString:))
                .flatMap { central.retrievePeripherals(withIdentifiers: [$0]).first }
        if let known {
            connect(to: known)  // bekleyen bağlantı: cihaz menzile girince iOS tamamlar
        }
        if !central.isScanning {
            central.scanForPeripherals(
                withServices: [BLEConstants.serviceUUID],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )
        }
        if connectionState != .connecting {
            connectionState = .scanning
        }
    }

    func reconnect() {
        if isSimulationMode {
            deviceStatus.statusTitle = "Sanal Gözlük Aktif"
            deviceStatus.statusDetail = "Simülasyon bağlantısı yenilendi"
            return
        }
        retryTask?.cancel()
        if let central = centralManager, let p = connectedPeripheral {
            connectedPeripheral = nil  // didDisconnect bu cihazı otomatik yeniden bağlamasın
            central.cancelPeripheralConnection(p)
        }
        clearCharacteristics()
        connectionState = .disconnected
        startAutoConnect()
    }

    // MARK: - Simulation Triggers (Donanım Olmadan Test)

    /// Gerçek ESP32 `0x01` uyandırma paketini birebir simüle eder.
    func simulateWakeWordEvent() {
        handleEventNotification(Data([BLEEventCode.wakeWordHeyJarvis.rawValue]))
    }

    /// Örnek JPEG'i arka planda gerçek BLE START/DATA/END paketlerine bölüp `BLEImageAssembler` + CRC-16'dan geçirir.
    func simulateImageStreamTransfer() async {
        let packets = await Task.detached(priority: .userInitiated) {
            let sampleJPEG = BLEImagePacketizer.makeSampleSimulationJPEG()
            return BLEImagePacketizer.packetize(jpegData: sampleJPEG, mtu: 247)
        }.value

        for packet in packets {
            handleImageStreamPacket(packet)
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
    }

    @discardableResult
    func sendCommand(_ command: BLECommandCode, extraPayload: Data = Data()) -> Bool {
        if isSimulationMode {
            handleSimulatedCommand(command)
            return true
        }

        guard let peripheral = connectedPeripheral,
              peripheral.state == .connected,
              let characteristic = commandWriteChar else {
            onErrorMessage?(BLEManagerError.notConnected.localizedDescription)
            return false
        }

        var payload = Data([command.rawValue])
        payload.append(extraPayload)

        let writeType: CBCharacteristicWriteType = characteristic.properties.contains(.write)
            ? .withResponse
            : .withoutResponse
        peripheral.writeValue(payload, for: characteristic, type: writeType)

        if command == .enableWiFiGallery {
            deviceStatus.isWiFiGalleryActive = true
            deviceStatus.statusTitle = "Wi-Fi Galeri Açık"
            deviceStatus.statusDetail = "\(BLEConstants.galleryAPSSID) (\(BLEConstants.galleryDefaultBaseURL))"
        } else if command == .disableWiFiGallery {
            deviceStatus.isWiFiGalleryActive = false
            deviceStatus.statusTitle = "Wi-Fi Galeri Kapalı"
            deviceStatus.statusDetail = "Normal BLE moduna dönüldü"
        }

        return true
    }

    /// Sends 0x10 and awaits reassembled JPEG frame from CHAR_IMAGE_STREAM (...def3).
    func requestVisualFrame(timeoutSeconds: TimeInterval = 18.0) async throws -> AssembledImageResult {
        let canUsePhysical = connectedPeripheral?.state == .connected && commandWriteChar != nil
        guard isSimulationMode || canUsePhysical else {
            throw BLEManagerError.notConnected
        }

        failPendingImageTransfer(with: BLEManagerError.transferFailed("Yeni kare isteği başlatıldı."))

        imageAssembler.reset()
        imageTransferProgress = 0.0

        return try await withCheckedThrowingContinuation { continuation in
            self.pendingImageContinuation = continuation

            if !self.sendCommand(.requestVisualAIFrame) {
                self.failPendingImageTransfer(with: BLEManagerError.characteristicUnavailable)
                return
            }

            self.imageTimeoutTask?.cancel()
            self.imageTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.failPendingImageTransfer(with: BLEManagerError.imageTransferTimeout)
            }
        }
    }

    // MARK: - Internal Helpers

    private func ensureCentralManager() {
        guard centralManager == nil else { return }
        centralManager = CBCentralManager(
            delegate: self,
            queue: nil,
            options: [
                CBCentralManagerOptionShowPowerAlertKey: true,
                CBCentralManagerOptionRestoreIdentifierKey: BLEConstants.restoreIdentifier
            ]
        )
    }

    /// Sanal moda geçerken: taramayı durdur, bekleyen/aktif bağlantıyı iptal et, yeniden deneme zamanlayıcısını kapat.
    private func shutdownPhysicalBLE() {
        retryTask?.cancel()
        retryTask = nil
        if let central = centralManager, central.state == .poweredOn {
            if central.isScanning { central.stopScan() }
            if let p = connectedPeripheral { central.cancelPeripheralConnection(p) }
        }
        connectedPeripheral = nil
        clearCharacteristics()
        failPendingImageTransfer(with: BLEManagerError.notConnected)
        connectionState = .disconnected
    }

    private func clearCharacteristics() {
        eventNotifyChar = nil
        commandWriteChar = nil
        imageStreamChar = nil
    }

    private func scheduleRetry() {
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.retryDelayNanos)
            guard !Task.isCancelled, let self, !self.isSimulationMode else { return }
            self.startAutoConnect()
        }
    }

    private func connect(to peripheral: CBPeripheral) {
        guard let central = centralManager else { return }
        connectedPeripheral = peripheral
        peripheral.delegate = self
        connectionState = .connecting
        central.connect(peripheral, options: Self.connectOptions)
    }

    private func handleSimulatedCommand(_ command: BLECommandCode) {
        switch command {
        case .captureSDPhoto:
            Task {
                try? await Task.sleep(nanoseconds: 250_000_000)
                self.handleEventNotification(Data([BLEEventCode.photoSaved.rawValue]))
            }
        case .toggleSDVideo:
            let nextEvent: BLEEventCode = deviceStatus.isRecordingVideo ? .videoStopped : .videoStarted
            Task {
                try? await Task.sleep(nanoseconds: 200_000_000)
                self.handleEventNotification(Data([nextEvent.rawValue]))
            }
        case .enableWiFiGallery:
            deviceStatus.isWiFiGalleryActive = true
            deviceStatus.statusTitle = "Wi-Fi Galeri Açık (Simülasyon)"
            deviceStatus.statusDetail = "\(BLEConstants.galleryAPSSID) • \(BLEConstants.galleryDefaultBaseURL)"
        case .disableWiFiGallery:
            deviceStatus.isWiFiGalleryActive = false
            deviceStatus.statusTitle = "Wi-Fi Galeri Kapalı (Simülasyon)"
            deviceStatus.statusDetail = "Sanal gözlük normal modda"
        case .requestVisualAIFrame:
            Task {
                await self.simulateImageStreamTransfer()
            }
        }
    }

    private func failPendingImageTransfer(with error: Error) {
        imageTimeoutTask?.cancel()
        imageTimeoutTask = nil
        imageTransferProgress = nil
        if let continuation = pendingImageContinuation {
            pendingImageContinuation = nil
            continuation.resume(throwing: error)
        }
    }

    private func handleEventNotification(_ data: Data) {
        guard let rawCode = data.first, let event = BLEEventCode(rawValue: rawCode) else {
            return
        }

        var status = deviceStatus  // tek yayın: alanlar tek tek değişince 4 ayrı objectWillChange oluyordu
        status.lastEventCode = rawCode
        status.lastEventDate = Date()

        switch event {
        case .wakeWordHeyJarvis:
            status.statusTitle = "Hey Jarvis Algılandı"
            status.statusDetail = "Türkçe sesli komut dinleniyor (0x01)"
        case .photoSaved:
            status.statusTitle = "Fotoğraf Kaydedildi"
            status.statusDetail = "SD karta yeni fotoğraf yazıldı (0x02)"
        case .videoStarted:
            status.isRecordingVideo = true
            status.statusTitle = "Video Kaydı Başladı"
            status.statusDetail = "SD karta MJPEG AVI + IMU kaydediliyor (0x03)"
        case .videoStopped:
            status.isRecordingVideo = false
            status.statusTitle = "Video Kaydı Durduruldu"
            status.statusDetail = "Video kaydı sonlandırıldı (0x04)"
        }
        deviceStatus = status

        if event == .wakeWordHeyJarvis {
            onWakeWordReceived?()
        } else {
            onStatusEventReceived?(event, data)
        }
    }

    private func handleImageStreamPacket(_ data: Data) {
        guard let outcome = imageAssembler.processPacket(data) else { return }

        switch outcome {
        case .started:
            imageTransferProgress = 0.01

        case .progress(let fraction, _, _):
            // UI kasmaması için ilerlemeyi yalnızca >= %5 değişimde yayınla
            if let current = imageTransferProgress {
                if fraction - current >= 0.05 || fraction >= 0.99 {
                    imageTransferProgress = fraction
                }
            } else {
                imageTransferProgress = fraction
            }

        case .completed(let result):
            imageTimeoutTask?.cancel()
            imageTimeoutTask = nil
            imageTransferProgress = nil
            if let continuation = pendingImageContinuation {
                pendingImageContinuation = nil
                continuation.resume(returning: result)
            }

        case .failed(let error):
            failPendingImageTransfer(with: error)
            onErrorMessage?(error.localizedDescription)
        }
    }
}

// MARK: - CBCentralManagerDelegate
// queue: nil -> tüm callback'ler ana kuyrukta gelir. Sanal moddayken hiçbiri bağlantı başlatmaz.

extension BLEManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            guard !self.isSimulationMode else { return }
            switch central.state {
            case .poweredOn:
                self.startAutoConnect()
            case .poweredOff:
                self.connectionState = .poweredOff
            case .unauthorized:
                self.connectionState = .unauthorized
            default:
                self.connectionState = .disconnected
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral],
              let restored = peripherals.first else {
            return
        }
        Task { @MainActor in
            guard !self.isSimulationMode else { return }
            self.connectedPeripheral = restored
            restored.delegate = self
            if restored.state == .connected {
                self.connectionState = .connected
                restored.discoverServices([BLEConstants.serviceUUID])
            } else {
                self.connectionState = .reconnecting
                self.connect(to: restored)
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let advertisedName = localName ?? peripheral.name ?? ""
        let advertisedServices = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []

        guard advertisedName == BLEConstants.targetDeviceName || advertisedServices.contains(BLEConstants.serviceUUID) else {
            return
        }

        Task { @MainActor in
            guard !self.isSimulationMode else { return }
            central.stopScan()
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.lastPeripheralKey)
            if let current = self.connectedPeripheral {
                if current.identifier == peripheral.identifier, current.state != .disconnected { return }
                central.cancelPeripheralConnection(current)  // eski (bayat) bekleyen bağlantıyı bırak
            }
            self.connect(to: peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            guard !self.isSimulationMode else {
                central.cancelPeripheralConnection(peripheral)
                return
            }
            self.retryTask?.cancel()
            if central.isScanning { central.stopScan() }
            self.connectionState = .connected
            self.deviceStatus.statusTitle = "Bağlı"
            self.deviceStatus.statusDetail = "\(BLEConstants.targetDeviceName) servisleri keşfediliyor..."
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.lastPeripheralKey)
            peripheral.discoverServices([BLEConstants.serviceUUID])
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            guard !self.isSimulationMode else { return }
            self.connectionState = .reconnecting
            self.scheduleRetry()  // anında tekrar denemek sıkı bir döngüye giriyordu: 3 sn bekle
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            // Sanal mod veya bilerek bırakılan (reconnect/shutdown) cihaz: yeniden bağlanma yok
            guard !self.isSimulationMode, peripheral.identifier == self.connectedPeripheral?.identifier else { return }
            self.clearCharacteristics()
            self.failPendingImageTransfer(with: BLEManagerError.notConnected)
            self.connectionState = .reconnecting
            self.deviceStatus.statusTitle = "Bağlantı Koptu"
            self.deviceStatus.statusDetail = "Gözlük menzile girince otomatik bağlanacak"
            central.connect(peripheral, options: Self.connectOptions)  // zaman aşımsız bekleyen bağlantı (döngü değil)
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BLEManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = peripheral.services else { return }
        for service in services where service.uuid == BLEConstants.serviceUUID {
            peripheral.discoverCharacteristics(
                [
                    BLEConstants.charEventNotifyUUID,
                    BLEConstants.charCommandWriteUUID,
                    BLEConstants.charImageStreamUUID
                ],
                for: service
            )
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard error == nil, let characteristics = service.characteristics else { return }

        Task { @MainActor in
            for char in characteristics {
                switch char.uuid {
                case BLEConstants.charEventNotifyUUID:
                    self.eventNotifyChar = char
                    peripheral.setNotifyValue(true, for: char)
                case BLEConstants.charCommandWriteUUID:
                    self.commandWriteChar = char
                case BLEConstants.charImageStreamUUID:
                    self.imageStreamChar = char
                    peripheral.setNotifyValue(true, for: char)
                default:
                    break
                }
            }
            self.deviceStatus.statusTitle = "Hazır"
            self.deviceStatus.statusDetail = "Hey Jarvis ve görsel komutlar aktif"
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil, let data = characteristic.value else { return }

        Task { @MainActor in
            switch characteristic.uuid {
            case BLEConstants.charEventNotifyUUID:
                self.handleEventNotification(data)
            case BLEConstants.charImageStreamUUID:
                self.handleImageStreamPacket(data)
            default:
                break
            }
        }
    }
}
