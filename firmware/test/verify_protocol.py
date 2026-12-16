#!/usr/bin/env python3
"""Jarvis Glasses sanal protokol + pin doğrulaması (donanım gerektirmez).

1. CRC-16/CCITT-FALSE kontrol değeri
2. Firmware <-> iOS sabitleri (UUID, cihaz adı, olay/komut kodları, galeri SSID/IP/uç noktaları)
   iOS kaynakları her çalıştırmada okunur: iOS tarafı değişirse bu adım yakalar.
3. Örnek JPEG'i firmware paketleyicisi (ble_link.cpp::ble_send_image birebir kopyası) ile parçala,
   iOS BLEImageAssembler.processPacket birebir kopyası ile geri birleştir, CRC doğrula
4. Negatif testler: bozuk bayt -> CRC hatası, kayıp paket -> eksik veri
5. pin_config.h çakışma / strapping / flash-PSRAM / USB / RTC-wake denetimi

Kullanım:  python firmware/test/verify_protocol.py      (çıkış kodu 0 = başarılı)
"""
import os
import random
import re
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
FW = os.path.dirname(HERE)
ROOT = os.path.dirname(FW)
PROTO_H = os.path.join(FW, "include", "ble_protocol.h")
CONFIG_H = os.path.join(FW, "include", "config.h")
PIN_H = os.path.join(FW, "include", "pin_config.h")
GALLERY_CPP = os.path.join(FW, "src", "gallery.cpp")
IOS = os.path.join(ROOT, "ios-app", "Sources")
SWIFT_PROTO = os.path.join(IOS, "BLE", "BLEProtocol.swift")
SWIFT_GALLERY = os.path.join(IOS, "Views", "GalleryView.swift")

failures = []


def check(cond, msg):
    print(("  OK   " if cond else "  FAIL ") + msg)
    if not cond:
        failures.append(msg)


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def crc16_ccitt_false(data):
    crc = 0xFFFF
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021) & 0xFFFF if crc & 0x8000 else (crc << 1) & 0xFFFF
    return crc


# --- firmware/src/ble_link.cpp::ble_send_image ile birebir --------------------------------------
def firmware_packets(jpeg, mtu):
    att_payload = mtu - 3          # img::ATT_HDR_LEN
    chunk = att_payload - 3        # img::DATA_HDR_LEN
    assert (len(jpeg) + chunk - 1) // chunk <= 0x10000, "16-bit seq tasar"
    pkts = [bytes([0x01]) + struct.pack(">I", len(jpeg))]                       # [0x01, b3, b2, b1, b0]
    for seq, off in enumerate(range(0, len(jpeg), chunk)):
        pkts.append(bytes([0x02]) + struct.pack(">H", seq) + jpeg[off:off + chunk])  # [0x02, hi, lo, ...]
    pkts.append(bytes([0x03]) + struct.pack(">H", crc16_ccitt_false(jpeg)))     # [0x03, hi, lo]
    assert all(len(p) <= att_payload for p in pkts), "paket ATT payload'u asiyor"
    return pkts


# --- ios-app/Sources/BLE/BLEProtocol.swift::BLEImageAssembler.processPacket ile birebir ----------
def ios_reassemble(packets):
    active, expected, chunks = False, 0, {}
    for data in packets:
        t = data[0]
        if t == 0x01:
            if len(data) < 5:
                return None, "invalidPacketLength"
            active, expected, chunks = True, struct.unpack(">I", data[1:5])[0], {}
        elif t == 0x02:
            if not active:
                return None, "noActiveTransfer"
            if len(data) < 3:
                return None, "invalidPacketLength"
            chunks[struct.unpack(">H", data[1:3])[0]] = data[3:]
        elif t == 0x03:
            if not active:
                return None, "noActiveTransfer"
            if len(data) < 3:
                return None, "invalidPacketLength"
            expected_crc = struct.unpack(">H", data[1:3])[0]
            out = b"".join(chunks[k] for k in sorted(chunks))
            if expected > 0 and len(out) < expected:
                return None, f"incompleteData({expected},{len(out)})"
            if expected > 0 and len(out) > expected:
                out = out[:expected]
            if crc16_ccitt_false(out) != expected_crc:
                return None, "crcMismatch"
            if not (out.startswith(b"\xff\xd8") and out.endswith(b"\xff\xd9")):  # UIImage(data:) yerine
                return None, "invalidJPEGData"
            return out, "completed"
    return None, "END paketi gelmedi"


def sample_jpeg(size, rnd):
    return b"\xff\xd8\xff\xe0" + bytes(rnd.getrandbits(8) for _ in range(size - 6)) + b"\xff\xd9"


def verify_constants():
    print("[2] Firmware <-> iOS sabitleri")
    fw, cfg, gal = read(PROTO_H), read(CONFIG_H), read(GALLERY_CPP)
    ios, ios_gal = read(SWIFT_PROTO), read(SWIFT_GALLERY)

    fw_str = dict(re.findall(r'#define\s+(BLE_\w+)\s+"([^"]+)"', fw))
    fw_code = {k: int(v, 16) for k, v in re.findall(r"constexpr uint8_t\s+(\w+)\s*=\s*(0x[0-9A-Fa-f]+)", fw)}
    ios_uuid = dict(re.findall(r'static let (\w+)\s*=\s*CBUUID\(string:\s*"([^"]+)"\)', ios))
    ios_str = dict(re.findall(r'static let (\w+)\s*=\s*"([^"]+)"', ios))

    def ios_enum(name):
        m = re.search(r"enum %s: UInt8 \{(.*?)\n\}" % name, ios, re.S)
        return {k: int(v, 16) for k, v in re.findall(r"case (\w+) = (0x[0-9A-Fa-f]+)", m.group(1))} if m else {}

    check(fw_str.get("BLE_DEVICE_NAME") == ios_str.get("targetDeviceName"), f"cihaz adi {fw_str.get('BLE_DEVICE_NAME')}")
    for f, i in [("BLE_SERVICE_UUID", "serviceUUID"), ("BLE_CHAR_EVENT_UUID", "charEventNotifyUUID"),
                 ("BLE_CHAR_COMMAND_UUID", "charCommandWriteUUID"), ("BLE_CHAR_IMAGE_UUID", "charImageStreamUUID")]:
        check(fw_str.get(f, "").lower() == ios_uuid.get(i, "?").lower(), f"{f} == {i} ({fw_str.get(f)})")

    evt_map = {"WAKE_WORD": "wakeWordHeyJarvis", "PHOTO_SAVED": "photoSaved",
               "VIDEO_STARTED": "videoStarted", "VIDEO_STOPPED": "videoStopped"}
    cmd_map = {"AI_FRAME": "requestVisualAIFrame", "SD_PHOTO": "captureSDPhoto", "SD_VIDEO_TOGGLE": "toggleSDVideo",
               "GALLERY_ON": "enableWiFiGallery", "GALLERY_OFF": "disableWiFiGallery"}
    for (fmap, enum) in ((evt_map, "BLEEventCode"), (cmd_map, "BLECommandCode")):
        ie = ios_enum(enum)
        for f, i in fmap.items():
            check(fw_code.get(f) is not None and fw_code.get(f) == ie.get(i),
                  f"{f}=0x{fw_code.get(f, 0):02X} == {enum}.{i}")
    for k, v in {"PKT_START": 1, "PKT_DATA": 2, "PKT_END": 3}.items():
        check(fw_code.get(k) == v, f"img::{k} = 0x0{v}")
    for endian in ("readUInt32BE", "readUInt16BE"):
        check(endian in ios and endian.replace("BE", "LE") not in ios, f"iOS yalnizca {endian} kullaniyor (firmware BE)")
    check("crc16CCITTFalse" in ios and "Modbus" not in ios, "iOS CRC-16/CCITT-FALSE (tek algoritma)")

    print("[2b] Wi-Fi galeri")
    ssid = re.search(r'GALLERY_AP_SSID\s+"([^"]+)"', cfg).group(1)
    ip = ".".join(re.search(r"GALLERY_AP_IP\s+(\d+),\s*(\d+),\s*(\d+),\s*(\d+)", cfg).groups())
    check(ssid == ios_str.get("galleryAPSSID"), f"SoftAP SSID {ssid}")
    check(f"http://{ip}" == ios_str.get("galleryDefaultBaseURL"), f"IP {ip} == iOS {ios_str.get('galleryDefaultBaseURL')}")
    routes = set(re.findall(r'on\("([^"]+)",\s*HTTP_(\w+)', gal))
    for path, method in [("/api/files", "GET"), ("/download", "GET"), ("/delete", "DELETE")]:
        check((path, method) in routes, f"firmware {method} {path}")
    ios_paths = set(re.findall(r'\\\(base\)(/[A-Za-z/_]+)', ios_gal))
    for p in sorted(ios_paths):
        check(any(r[0] == p for r in routes), f"iOS GalleryView {p} firmware'de var")
    check('"name"' not in ios_gal or ('\\"name\\":\\"' in gal and '\\"size\\":' in gal),
          'liste JSON alanlari {"name","size"} iOS FirmwareFileEntry ile ayni')
    check("file?name=" not in ios_gal or 'arg("name")' in gal, "/file?name= parametresi destekleniyor")


def verify_packets():
    print("[3] Paketle (firmware) -> birlestir (iOS)")
    rnd = random.Random(42)
    sizes = [6, 17, 511, 4096, 12288, 40960, 45000, 60 * 1024, 65536, 150_000]
    for mtu in (23, 185, 247, 517):
        bad = [s for s in sizes if ios_reassemble(firmware_packets(sample_jpeg(s, rnd), mtu))[0] is None]
        n = len(firmware_packets(sample_jpeg(60 * 1024, rnd), mtu)) - 2
        check(not bad, f"MTU {mtu:3d}: {len(sizes) - len(bad)}/{len(sizes)} boyut hatasiz, 60KB = {n} veri paketi"
              + (f"  hatali: {bad}" if bad else ""))

    print("[4] Negatif testler")
    jpeg = sample_jpeg(50_000, rnd)
    pkts = firmware_packets(jpeg, 185)
    corrupt = list(pkts)
    corrupt[100] = corrupt[100][:50] + bytes([corrupt[100][50] ^ 0xFF]) + corrupt[100][51:]
    check(ios_reassemble(corrupt)[1] == "crcMismatch", "tek bayt bozulmasi -> crcMismatch")
    check(ios_reassemble(pkts[:50] + pkts[51:])[1].startswith("incompleteData"), "kayip veri paketi -> incompleteData")
    check(ios_reassemble(pkts[1:])[1] == "noActiveTransfer", "START olmadan veri -> noActiveTransfer")


def verify_pins():
    print("[5] pin_config.h denetimi")
    code = "\n".join(l for l in read(PIN_H).splitlines() if not l.strip().startswith("//"))
    used = {k: int(v) for k, v in re.findall(r"#define\s+(\w+)\s+(-?\d+)\b", code) if k != "IMU_I2C_ADDR" and int(v) >= 0}
    by_gpio = {}
    for k, v in used.items():
        by_gpio.setdefault(v, []).append(k)
    dup = {g: n for g, n in by_gpio.items() if len(n) > 1}
    check(not dup, f"{len(used)} sinyal, ayni GPIO'yu paylasan yok" if not dup else f"cakisma: {dup}")
    reserved = {**{g: "SPI flash" for g in range(26, 33)}, **{g: "Octal PSRAM" for g in range(33, 38)},
                19: "USB D-", 20: "USB D+", 43: "UART0 TX (Serial)", 44: "UART0 RX (Serial)"}
    hit = {g: (by_gpio[g], reserved[g]) for g in by_gpio if g in reserved}
    check(not hit, "flash 26-32 / PSRAM 33-37 / USB 19-20 / UART0 43-44 bos" if not hit else f"ayrilmis pin: {hit}")
    check(all(0 <= g <= 48 for g in by_gpio), "tum GPIO'lar ESP32-S3 araliginda (0-48)")
    check(by_gpio.get(48) == ["RGB_LED_PIN"], "GPIO48 yalnizca RGB LED (gizli mod)")
    check(used["BUTTON_PIN"] <= 21 and used["IMU_PIN_INT"] <= 21, "uyandirma pinleri RTC GPIO (<=21): GPIO1, GPIO14")
    cam = sorted(v for k, v in used.items() if k.startswith("CAM_PIN_"))
    check(cam == list(range(4, 14)) + list(range(15, 19)), f"kamera GPIO 4-13, 15-18 ({len(cam)} pin)")
    for g, why in {0: "BOOT modu", 3: "JTAG kaynak secimi", 45: "VDD_SPI voltaji", 46: "ROM log / boot"}.items():
        if g in by_gpio:
            print(f"  WARN GPIO{g} strapping ({why}): {by_gpio[g]}")
    jtag = {g: by_gpio[g] for g in (39, 40, 41, 42) if g in by_gpio}
    if jtag:
        print(f"  INFO harici JTAG (MTCK/MTDO/MTDI/MTMS) pinleri kullanimda {jtag}; USB-JTAG etkilenmez")


def main():
    print("[1] CRC-16/CCITT-FALSE")
    check(crc16_ccitt_false(b"123456789") == 0x29B1, 'crc16("123456789") == 0x29B1')
    for step in (verify_constants, verify_packets, verify_pins):
        try:
            step()
        except (OSError, AttributeError, KeyError) as e:
            check(False, f"{step.__name__}: kaynak okunamadi/ayristirilamadi ({e!r})")
    print("\nSONUC:", "BASARILI" if not failures else f"{len(failures)} HATA")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
