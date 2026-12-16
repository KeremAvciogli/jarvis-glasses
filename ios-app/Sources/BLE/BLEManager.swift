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
    @Published private(set) var lastCapturedImage: UIImage? = nil
    @Published private(set) var lastCapturedJPEG: Data? = nil
    @Published private(set) var rssi: Int? = nil

    /// Sanal Gözlük Modu (ESP32 donanımı olmadan BLE 0x01 / 0x10 / 0x11 / 0x12 / 0x13 / 0x14 akışını test eder)
    @Published var isSimulationMode: Bool = false {
        didSet {
            UserDefaults.standard.set(isSimulationMode, forKey: simulationModeKey)
            if isSimulationMode {
                stopScanning()
                deviceStatus.statusTitle = "Sanal Gözlük Aktif"
                deviceStatus.statusDetail = "Simülasyon modu açık (BLE taraması durduruldu)"
            } else {
                deviceStatus.statusTitle = connectionState.isConnected ? "Hazır" : "Bağlantı Bekleniyor"
                deviceStatus.statusDetail = connectionState.label
                startAutoConnect()
            }
        }
    }

    var isEffectivelyConnected: Bool {
        isSimulationMode || connectionState.isConnected
    }

    // Event hooks for JarvisCoordinator
    var onWakeWordReceived: (() -> Void)?
    var onStatusEventReceived: ((BLEEventCode, Data) -> Void)?
    var onImageAssembled: ((AssembledImageResult) -> Void)?
    var onErrorMessage: ((String) -> Void)?

    private var centralManager: CBCentralManager!
    private var connectedPeripheral: CBPeripheral?
    private var eventNotifyChar: CBCharacteristic?
    private var commandWriteChar: CBCharacteristic?
    private var imageStreamChar: CBCharacteristic?

    private let imageAssembler = BLEImageAssembler()
    private var pendingImageContinuation: CheckedContinuation<AssembledImageResult, Error>?
    private var imageTimeoutTask: Task<Void, Never>?

    private let lastPeripheralKey = "keremmeta.ble.lastPeripheralUUID"
    private let simulationModeKey = "keremmeta.ble.simulationMode"

    override init() {
        super.init()
        self.isSimulationMode = UserDefaults.standard.bool(forKey: simulationModeKey)
        centralManager = CBCentralManager(
            delegate: self,
            queue: nil,
            options: [
                CBCentralManagerOptionShowPowerAlertKey: true,
                CBCentralManagerOptionRestoreIdentifierKey: BLEConstants.restoreIdentifier
            ]
        )
        if isSimulationMode {
            deviceStatus.statusTitle = "Sanal Gözlük Aktif"
            deviceStatus.statusDetail = "Simülasyon modu açık (donanım gerekmez)"
        }
    }

    // MARK: - Public Controls

    func stopScanning() {
        if centralManager != nil, centralManager.state == .poweredOn, centralManager.isScanning {
            centralManager.stopScan()
        }
    }

    func startAutoConnect() {
        // Sanal Gözlük Modu açıkken sürekli BLE taraması yapma (UI akıcılığı ve pil için)
        if isSimulationMode {
            stopScanning()
            return
        }
        guard centralManager.state == .poweredOn else { return }

        let alreadyConnected = centralManager.retrieveConnectedPeripherals(withServices: [BLEConstants.serviceUUID])
        if let peripheral = alreadyConnected.first {
            connect(to: peripheral)
            return
        }

        if let uuidString = UserDefaults.standard.string(forKey: lastPeripheralKey),
           let uuid = UUID(uuidString: uuidString),
           let known = centralManager.retrievePeripherals(withIdentifiers: [uuid]).first {
            connectionState = .reconnecting
            connect(to: known)
        }

        connectionState = .scanning
        centralManager.scanForPeripherals(
            withServices: [BLEConstants.serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    func reconnect() {
        if isSimulationMode {
            deviceStatus.statusTitle = "Sanal Gözlük Aktif"
            deviceStatus.statusDetail = "Simülasyon bağlantısı yenilendi"
            return
        }
        if let peripheral = connectedPeripheral {
            centralManager.cancelPeripheralConnection(peripheral)
        }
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
        // Sanal Gözlük Modu: fiziksel BLE olmadan komutları simüle et
        if isSimulationMode && !connectionState.isConnected {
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

    /// Sends 0x10 and awaits reassembled JPEG frame from CHAR_IMAGE_STREAM (...def3).
    func requestVisualFrame(timeoutSeconds: TimeInterval = 18.0) async throws -> AssembledImageResult {
        let canUsePhysical = (connectedPeripheral?.state == .connected && commandWriteChar != nil)
        guard canUsePhysical || isSimulationMode else {
            throw BLEManagerError.notConnected
        }

        failPendingImageTransfer(with: BLEManagerError.transferFailed("Yeni kare isteği başlatıldı."))

        imageAssembler.reset()
        imageTransferProgress = 0.0

        return try await withCheckedThrowingContinuation { continuation in
            self.pendingImageContinuation = continuation

            let sent = self.sendCommand(.requestVisualAIFrame)
            if !sent {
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

    private func connect(to peripheral: CBPeripheral) {
        connectedPeripheral = peripheral
        peripheral.delegate = self
        connectionState = .connecting
        centralManager.connect(peripheral, options: [
            CBConnectPeripheralOptionNotifyOnConnectionKey: true,
            CBConnectPeripheralOptionNotifyOnDisconnectionKey: true
        ])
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

        deviceStatus.lastEventCode = rawCode
        deviceStatus.lastEventDate = Date()

        switch event {
        case .wakeWordHeyJarvis:
            deviceStatus.statusTitle = "Hey Jarvis Algılandı"
            deviceStatus.statusDetail = "Türkçe sesli komut dinleniyor (0x01)"
            onWakeWordReceived?()

        case .photoSaved:
            deviceStatus.statusTitle = "Fotoğraf Kaydedildi"
            deviceStatus.statusDetail = "SD karta yeni fotoğraf yazıldı (0x02)"
            onStatusEventReceived?(event, data)

        case .videoStarted:
            deviceStatus.isRecordingVideo = true
            deviceStatus.statusTitle = "Video Kaydı Başladı"
            deviceStatus.statusDetail = "SD karta MJPEG AVI + IMU kaydediliyor (0x03)"
            onStatusEventReceived?(event, data)

        case .videoStopped:
            deviceStatus.isRecordingVideo = false
            deviceStatus.statusTitle = "Video Kaydı Durduruldu"
            deviceStatus.statusDetail = "Video kaydı sonlandırıldı (0x04)"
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
            lastCapturedImage = result.image
            lastCapturedJPEG = result.jpegData

            if let continuation = pendingImageContinuation {
                pendingImageContinuation = nil
                continuation.resume(returning: result)
            }
            onImageAssembled?(result)

        case .failed(let error):
            failPendingImageTransfer(with: error)
            onErrorMessage?(error.localizedDescription)
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension BLEManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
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

        let matchesName = advertisedName == BLEConstants.targetDeviceName
        let matchesService = advertisedServices.contains(BLEConstants.serviceUUID)

        guard matchesName || matchesService else { return }

        Task { @MainActor in
            self.rssi = RSSI.intValue
            self.centralManager.stopScan()
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: self.lastPeripheralKey)
            self.connect(to: peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            self.connectionState = .connected
            self.deviceStatus.statusTitle = "Bağlı"
            self.deviceStatus.statusDetail = "\(BLEConstants.targetDeviceName) servisleri keşfediliyor..."
            UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: self.lastPeripheralKey)
            peripheral.discoverServices([BLEConstants.serviceUUID])
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            self.connectionState = .reconnecting
            self.startAutoConnect()
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            self.eventNotifyChar = nil
            self.commandWriteChar = nil
            self.imageStreamChar = nil
            self.failPendingImageTransfer(with: BLEManagerError.notConnected)
            self.connectionState = .reconnecting
            if !self.isSimulationMode {
                self.deviceStatus.statusTitle = "Bağlantı Koptu"
                self.deviceStatus.statusDetail = "Arka planda yeniden bağlanılıyor..."
            }

            self.centralManager.connect(peripheral, options: [
                CBConnectPeripheralOptionNotifyOnConnectionKey: true,
                CBConnectPeripheralOptionNotifyOnDisconnectionKey: true
            ])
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
