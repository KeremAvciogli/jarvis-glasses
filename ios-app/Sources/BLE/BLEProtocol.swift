import CoreBluetooth
import Foundation
import UIKit

// MARK: - BLE Protocol Constants (firmware/include/ble_protocol.h ile birebir uyumlu)

enum BLEConstants {
    static let targetDeviceName = "Kerem_Meta_BLE"
    static let restoreIdentifier = "com.keremmeta.jarvis.ble.central"

    static let serviceUUID = CBUUID(string: "12345678-1234-5678-1234-56789abcdef0")
    static let charEventNotifyUUID = CBUUID(string: "12345678-1234-5678-1234-56789abcdef1")
    static let charCommandWriteUUID = CBUUID(string: "12345678-1234-5678-1234-56789abcdef2")
    static let charImageStreamUUID = CBUUID(string: "12345678-1234-5678-1234-56789abcdef3")

    // Wi-Fi Galeri SoftAP sabitleri (firmware/include/config.h ile uyumlu)
    static let galleryAPSSID = "Kerem_Meta_Gallery"
    static let galleryDefaultBaseURL = "http://192.168.4.1"
}

// MARK: - Event & Command Codes (firmware/include/ble_protocol.h)

enum BLEEventCode: UInt8 {
    case wakeWordHeyJarvis = 0x01   // "Hey Jarvis" algılandı
    case photoSaved = 0x02          // SD'ye fotoğraf kaydedildi
    case videoStarted = 0x03        // SD video kaydı başladı
    case videoStopped = 0x04        // SD video kaydı durduruldu
}

enum BLECommandCode: UInt8 {
    case requestVisualAIFrame = 0x10
    case captureSDPhoto = 0x11
    case toggleSDVideo = 0x12
    case enableWiFiGallery = 0x13
    case disableWiFiGallery = 0x14

    var description: String {
        switch self {
        case .requestVisualAIFrame: return "Görsel AI Karesi İste (0x10)"
        case .captureSDPhoto: return "SD Fotoğraf Çek (0x11)"
        case .toggleSDVideo: return "SD Video Başlat/Durdur (0x12)"
        case .enableWiFiGallery: return "Wi-Fi Galeri Aç (0x13)"
        case .disableWiFiGallery: return "Wi-Fi Galeri Kapat (0x14)"
        }
    }
}

// MARK: - Image Stream Reassembler & Packetizer
// firmware/include/ble_protocol.h & firmware/src/ble_link.cpp ile %100 uyumlu:
//   START: [0x01, size_b3, size_b2, size_b1, size_b0]   (5 bayt, UInt32 big-endian)
//   DATA : [0x02, seq_hi, seq_lo, payload...]           (3+ bayt, UInt16 big-endian seq)
//   END  : [0x03, crc16_hi, crc16_lo]                   (3 bayt, UInt16 big-endian CRC-16/CCITT-FALSE)

struct AssembledImageResult {
    let jpegData: Data
    let image: UIImage
    let crcVerified: Bool
    let crc16: UInt16
    let expectedSize: Int
    let receivedSize: Int
    let packetCount: Int
}

enum BLEImageAssemblerError: LocalizedError {
    case invalidPacketLength
    case noActiveTransfer
    case incompleteData(expected: Int, actual: Int)
    case crcMismatch(expected: UInt16, computed: UInt16)
    case invalidJPEGData

    var errorDescription: String? {
        switch self {
        case .invalidPacketLength:
            return "Geçersiz BLE görüntü paketi uzunluğu."
        case .noActiveTransfer:
            return "Başlangıç paketi (0x01) alınmadan görüntü verisi geldi."
        case .incompleteData(let expected, let actual):
            return "Eksik görüntü verisi (beklenen: \(expected) B, alınan: \(actual) B)."
        case .crcMismatch(let expected, let computed):
            return String(format: "CRC-16 uyuşmazlığı (beklenen: 0x%04X, hesaplanan: 0x%04X).", expected, computed)
        case .invalidJPEGData:
            return "Birleştirilen veri geçerli bir JPEG görüntüsüne dönüştürülemedi."
        }
    }
}

enum BLEImagePacketOutcome {
    case started(expectedSize: Int)
    case progress(Double, receivedBytes: Int, expectedSize: Int)
    case completed(AssembledImageResult)
    case failed(BLEImageAssemblerError)
}

final class BLEImageAssembler {
    private var isActive = false
    private var expectedSize: Int = 0
    private var chunks: [UInt16: Data] = [:]
    private var receivedByteCount: Int = 0

    func reset() {
        isActive = false
        expectedSize = 0
        chunks.removeAll(keepingCapacity: true)
        receivedByteCount = 0
    }

    func processPacket(_ data: Data) -> BLEImagePacketOutcome? {
        guard let packetType = data.first else {
            return .failed(.invalidPacketLength)
        }

        switch packetType {
        case 0x01:
            // [0x01, size_b3, size_b2, size_b1, size_b0] (big-endian)
            guard data.count >= 5 else {
                return .failed(.invalidPacketLength)
            }
            let size = readUInt32BE(data, offset: 1)
            reset()
            isActive = true
            expectedSize = Int(size)
            return .started(expectedSize: expectedSize)

        case 0x02:
            // [0x02, seq_hi, seq_lo, payload...] (big-endian)
            guard isActive else {
                return .failed(.noActiveTransfer)
            }
            guard data.count >= 3 else {
                return .failed(.invalidPacketLength)
            }
            let seq = readUInt16BE(data, offset: 1)
            let payload = data.subdata(in: (data.startIndex + 3)..<data.endIndex)

            if let previous = chunks[seq] {
                receivedByteCount -= previous.count
            }
            chunks[seq] = payload
            receivedByteCount += payload.count

            let progress = expectedSize > 0
                ? min(1.0, Double(receivedByteCount) / Double(expectedSize))
                : 0.0
            return .progress(progress, receivedBytes: receivedByteCount, expectedSize: expectedSize)

        case 0x03:
            // [0x03, crc16_hi, crc16_lo] (big-endian)
            guard isActive else {
                return .failed(.noActiveTransfer)
            }
            guard data.count >= 3 else {
                reset()
                return .failed(.invalidPacketLength)
            }

            let expectedCRC = readUInt16BE(data, offset: 1)
            let totalPackets = chunks.count

            var assembled = Data(capacity: max(expectedSize, receivedByteCount))
            for seq in chunks.keys.sorted() {
                if let chunk = chunks[seq] {
                    assembled.append(chunk)
                }
            }

            let expected = expectedSize
            reset()

            if expected > 0 && assembled.count < expected {
                return .failed(.incompleteData(expected: expected, actual: assembled.count))
            }

            if expected > 0 && assembled.count > expected {
                assembled = assembled.prefix(expected)
            }

            let computedCRC = Self.crc16CCITTFalse(assembled)
            guard computedCRC == expectedCRC else {
                return .failed(.crcMismatch(expected: expectedCRC, computed: computedCRC))
            }

            guard let image = UIImage(data: assembled) else {
                return .failed(.invalidJPEGData)
            }

            return .completed(
                AssembledImageResult(
                    jpegData: assembled,
                    image: image,
                    crcVerified: true,
                    crc16: computedCRC,
                    expectedSize: expected,
                    receivedSize: assembled.count,
                    packetCount: totalPackets
                )
            )

        default:
            return nil
        }
    }

    private func readUInt16BE(_ data: Data, offset: Int) -> UInt16 {
        let b0 = UInt16(data[data.startIndex + offset])
        let b1 = UInt16(data[data.startIndex + offset + 1])
        return (b0 << 8) | b1
    }

    private func readUInt32BE(_ data: Data, offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.startIndex + offset])
        let b1 = UInt32(data[data.startIndex + offset + 1])
        let b2 = UInt32(data[data.startIndex + offset + 2])
        let b3 = UInt32(data[data.startIndex + offset + 3])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    /// CRC-16/CCITT-FALSE: poly 0x1021, init 0xFFFF, refin/refout yok, xorout 0x0000.
    /// Kontrol değeri: "123456789" -> 0x29B1 (firmware/include/ble_protocol.h ile birebir)
    static func crc16CCITTFalse(_ data: Data) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in data {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                if (crc & 0x8000) != 0 {
                    crc = (crc << 1) ^ 0x1021
                } else {
                    crc <<= 1
                }
            }
        }
        return crc
    }
}

// MARK: - BLE Image Packetizer (Sanal Gözlük Simülasyon Modu için firmware ile birebir paket üretici)

enum BLEImagePacketizer {
    /// JPEG verisini firmware/src/ble_link.cpp ile birebir aynı START / DATA / END paketlerine böler.
    static func packetize(jpegData: Data, mtu: Int = 247) -> [Data] {
        let attPayload = max(20, mtu - 3)
        let chunkSize = max(16, attPayload - 3)
        let totalLen = UInt32(jpegData.count)

        var packets: [Data] = []

        // START: [0x01, size_b3, size_b2, size_b1, size_b0]
        let startPacket = Data([
            0x01,
            UInt8((totalLen >> 24) & 0xFF),
            UInt8((totalLen >> 16) & 0xFF),
            UInt8((totalLen >> 8) & 0xFF),
            UInt8(totalLen & 0xFF)
        ])
        packets.append(startPacket)

        // DATA: [0x02, seq_hi, seq_lo, payload...]
        var offset = 0
        var seq: UInt16 = 0
        while offset < jpegData.count {
            let end = min(offset + chunkSize, jpegData.count)
            var pkt = Data(capacity: 3 + (end - offset))
            pkt.append(0x02)
            pkt.append(UInt8((seq >> 8) & 0xFF))
            pkt.append(UInt8(seq & 0xFF))
            pkt.append(jpegData.subdata(in: offset..<end))
            packets.append(pkt)

            offset = end
            seq &+= 1
        }

        // END: [0x03, crc16_hi, crc16_lo]
        let crc = BLEImageAssembler.crc16CCITTFalse(jpegData)
        let endPacket = Data([
            0x03,
            UInt8((crc >> 8) & 0xFF),
            UInt8(crc & 0xFF)
        ])
        packets.append(endPacket)

        return packets
    }

    /// Donanım olmadan test etmek için okunabilir metin içeren örnek bir JPEG üretir.
    static func makeSampleSimulationJPEG() -> Data {
        let size = CGSize(width: 800, height: 600)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { ctx in
            // Koyu arka plan
            UIColor(red: 0.07, green: 0.10, blue: 0.15, alpha: 1.0).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))

            // Çerçeve
            UIColor(red: 0.22, green: 0.71, blue: 0.96, alpha: 1.0).setStroke()
            let frameRect = CGRect(x: 24, y: 24, width: size.width - 48, height: size.height - 48)
            let path = UIBezierPath(roundedRect: frameRect, cornerRadius: 20)
            path.lineWidth = 4
            path.stroke()

            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.boldSystemFont(ofSize: 38),
                .foregroundColor: UIColor(red: 0.22, green: 0.71, blue: 0.96, alpha: 1.0)
            ]
            let bodyAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 28, weight: .medium),
                .foregroundColor: UIColor.white
            ]
            let subAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 20, weight: .regular),
                .foregroundColor: UIColor.lightGray
            ]

            "KEREMMETA SANAL GÖZLÜK TESTİ".draw(at: CGPoint(x: 60, y: 80), withAttributes: titleAttrs)
            "Örnek Sahne: Masa üstünde sıcak kahve,\nbir kitap ve akıllı gözlük prototipi var.".draw(
                in: CGRect(x: 60, y: 180, width: 680, height: 140),
                withAttributes: bodyAttrs
            )

            let formatter = DateFormatter()
            formatter.dateFormat = "dd.MM.yyyy HH:mm:ss"
            let stamp = "BLE 0x10 Simülasyon • SVGA 800x600 • \(formatter.string(from: Date()))"
            stamp.draw(at: CGPoint(x: 60, y: 490), withAttributes: subAttrs)
        }

        return image.jpegData(compressionQuality: 0.75) ?? Data()
    }
}
