// Jarvis Glasses <-> iOS ortak BLE protokolü (iOS tarafı bu sabitleri birebir kullanmalı)
// Ses bağlantısı ayrı modülden "Kerem_Meta" adıyla yapılır; bu servis yalnızca kontrol + görüntü taşır.
#pragma once
#include <stddef.h>
#include <stdint.h>

#define BLE_DEVICE_NAME       "Kerem_Meta_BLE"
#define BLE_SERVICE_UUID      "12345678-1234-5678-1234-56789abcdef0"
#define BLE_CHAR_EVENT_UUID   "12345678-1234-5678-1234-56789abcdef1"  // Notify, 1 bayt
#define BLE_CHAR_COMMAND_UUID "12345678-1234-5678-1234-56789abcdef2"  // Write, 1 bayt
#define BLE_CHAR_IMAGE_UUID   "12345678-1234-5678-1234-56789abcdef3"  // Notify, paketli JPEG

// CHAR_EVENT_NOTIFY olayları (iOS BLEProtocol.swift::BLEEventCode ile birebir)
namespace evt {
constexpr uint8_t WAKE_WORD     = 0x01;  // "Hey Jarvis" algılandı
constexpr uint8_t PHOTO_SAVED   = 0x02;  // SD'ye fotoğraf kaydedildi
constexpr uint8_t VIDEO_STARTED = 0x03;
constexpr uint8_t VIDEO_STOPPED = 0x04;
}  // namespace evt

// CHAR_COMMAND_WRITE komutları
namespace cmd {
constexpr uint8_t AI_FRAME        = 0x10;  // PSRAM'e ~40-60KB JPEG çek, BLE ile gönder (SD'ye yazma)
constexpr uint8_t SD_PHOTO        = 0x11;
constexpr uint8_t SD_VIDEO_TOGGLE = 0x12;
constexpr uint8_t GALLERY_ON      = 0x13;  // Wi-Fi AP + HTTP galeri
constexpr uint8_t GALLERY_OFF     = 0x14;
}  // namespace cmd

// CHAR_IMAGE_STREAM paket yapısı - tüm çok baytlı alanlar BIG-ENDIAN (iOS BLEImageAssembler ile birebir)
//   Başlangıç: [0x01, size_b3, size_b2, size_b1, size_b0]   (UInt32 toplam JPEG boyutu)
//   Veri     : [0x02, seq_hi, seq_lo, payload...]            (UInt16 seq, 0'dan başlar; payload <= MTU-3-3)
//   Bitiş    : [0x03, crc16_hi, crc16_lo]                    (tüm JPEG üzerinde CRC-16)
// Doğrulama: firmware/test/verify_protocol.py
namespace img {
constexpr uint8_t PKT_START    = 0x01;
constexpr uint8_t PKT_DATA     = 0x02;
constexpr uint8_t PKT_END      = 0x03;
constexpr size_t  START_LEN    = 5;
constexpr size_t  DATA_HDR_LEN = 3;
constexpr size_t  END_LEN      = 3;
constexpr size_t  ATT_HDR_LEN  = 3;  // notify başına ATT opcode + handle
}  // namespace img

// CRC-16/CCITT-FALSE: poly 0x1021, init 0xFFFF, refin/refout yok, xorout 0x0000.
// Kontrol değeri: "123456789" -> 0x29B1
inline uint16_t crc16_ccitt(const uint8_t* data, size_t len) {
  uint16_t crc = 0xFFFF;
  while (len--) {
    crc ^= static_cast<uint16_t>(*data++) << 8;
    for (int i = 0; i < 8; ++i) crc = (crc & 0x8000) ? (crc << 1) ^ 0x1021 : (crc << 1);
  }
  return crc;
}
