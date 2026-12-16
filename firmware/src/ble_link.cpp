#include "ble_link.h"

#include <NimBLEDevice.h>

#include "ble_protocol.h"
#include "config.h"

namespace {

constexpr uint16_t MAX_MTU = 517;

NimBLEServer* s_server = nullptr;
NimBLECharacteristic* s_evtChar = nullptr;
NimBLECharacteristic* s_imgChar = nullptr;
BleCommandHandler s_onCommand = nullptr;
volatile bool s_connected = false;
volatile bool s_imgSubscribed = false;
volatile uint16_t s_mtu = 23;

class ServerCallbacks : public NimBLEServerCallbacks {
  void onConnect(NimBLEServer* srv, NimBLEConnInfo& info) override {
    s_connected = true;
    s_mtu = info.getMTU();
    // iOS minimumu 15 ms: 15-30 ms aralık görüntü akışı için verimi artırır
    srv->updateConnParams(info.getConnHandle(), 12, 24, 0, 400);
    LOGF("BLE baglandi");
  }
  void onDisconnect(NimBLEServer*, NimBLEConnInfo&, int reason) override {
    s_connected = false;
    s_imgSubscribed = false;
    s_mtu = 23;
    LOGF("BLE koptu (0x%x), reklam yeniden basliyor", reason);
  }
  void onMTUChange(uint16_t mtu, NimBLEConnInfo&) override {
    s_mtu = mtu;
    LOGF("BLE MTU=%u", mtu);
  }
};

class CommandCallbacks : public NimBLECharacteristicCallbacks {
  void onWrite(NimBLECharacteristic* c, NimBLEConnInfo&) override {
    NimBLEAttValue v = c->getValue();
    if (v.size() >= 1 && s_onCommand) s_onCommand(v.data()[0]);
  }
};

class ImageCallbacks : public NimBLECharacteristicCallbacks {
  void onSubscribe(NimBLECharacteristic*, NimBLEConnInfo&, uint16_t subValue) override {
    s_imgSubscribed = subValue & 0x0001;  // notify biti
  }
};

ServerCallbacks s_serverCb;
CommandCallbacks s_cmdCb;
ImageCallbacks s_imgCb;

// NimBLE mbuf havuzu dolunca notify() false döner: boşalana kadar bekleyip aynı paketi tekrar dene
bool notify_retry(NimBLECharacteristic* c, const uint8_t* data, size_t len) {
  for (int attempt = 0; attempt < 400; ++attempt) {  // ~2 sn
    if (!s_connected) return false;
    if (c->notify(data, len)) return true;
    vTaskDelay(pdMS_TO_TICKS(5));
  }
  return false;
}

}  // namespace

void ble_begin(BleCommandHandler onCommand) {
  s_onCommand = onCommand;
  NimBLEDevice::init(BLE_DEVICE_NAME);
  NimBLEDevice::setMTU(MAX_MTU);

  s_server = NimBLEDevice::createServer();
  s_server->setCallbacks(&s_serverCb, false);
  s_server->advertiseOnDisconnect(true);

  NimBLEService* svc = s_server->createService(BLE_SERVICE_UUID);
  s_evtChar = svc->createCharacteristic(BLE_CHAR_EVENT_UUID, NIMBLE_PROPERTY::NOTIFY);
  NimBLECharacteristic* cmdChar =
      svc->createCharacteristic(BLE_CHAR_COMMAND_UUID, NIMBLE_PROPERTY::WRITE | NIMBLE_PROPERTY::WRITE_NR);
  cmdChar->setCallbacks(&s_cmdCb);
  s_imgChar = svc->createCharacteristic(BLE_CHAR_IMAGE_UUID, NIMBLE_PROPERTY::NOTIFY);
  s_imgChar->setCallbacks(&s_imgCb);  // servis, reklam başlarken sunucu ile birlikte başlar (NimBLE 2.x)

  // 128-bit UUID + ad 31 bayta sığmaz: UUID reklamda, ad scan response'ta
  NimBLEAdvertisementData advData;
  advData.setFlags(BLE_HS_ADV_F_DISC_GEN | BLE_HS_ADV_F_BREDR_UNSUP);
  advData.setCompleteServices(NimBLEUUID(BLE_SERVICE_UUID));
  NimBLEAdvertisementData scanData;
  scanData.setName(BLE_DEVICE_NAME);
  NimBLEAdvertising* adv = NimBLEDevice::getAdvertising();
  adv->enableScanResponse(true);  // host reset sonrası start() ad verisini de yeniden yazsın
  adv->setAdvertisementData(advData);
  adv->setScanResponseData(scanData);
  adv->start();
  LOGF("BLE reklam: %s", BLE_DEVICE_NAME);
}

bool ble_connected() { return s_connected; }

void ble_notify_event(uint8_t code) {
  if (!s_connected) {
    LOGF("BLE bagli degil, olay 0x%02x atlandi", code);
    return;
  }
  s_evtChar->notify(&code, 1);
}

bool ble_send_image(const uint8_t* jpeg, size_t len) {
  if (!s_connected || !s_imgSubscribed) {
    LOGF("IMG: istemci bagli/abone degil");
    return false;
  }
  const size_t attPayload = (size_t)s_mtu - img::ATT_HDR_LEN;  // transfer boyunca sabit
  const size_t chunk = attPayload - img::DATA_HDR_LEN;
  if ((len + chunk - 1) / chunk > 0x10000) return false;  // 16-bit seq taşmasın

  const uint8_t start[img::START_LEN] = {img::PKT_START, (uint8_t)(len >> 24), (uint8_t)(len >> 16),
                                         (uint8_t)(len >> 8), (uint8_t)len};  // BE
  if (!notify_retry(s_imgChar, start, sizeof(start))) return false;

  static uint8_t pkt[MAX_MTU];
  uint16_t seq = 0;
  for (size_t off = 0; off < len; off += chunk, ++seq) {
    const size_t n = (len - off < chunk) ? len - off : chunk;
    pkt[0] = img::PKT_DATA;
    pkt[1] = seq >> 8;  // BE
    pkt[2] = seq & 0xFF;
    memcpy(pkt + img::DATA_HDR_LEN, jpeg + off, n);
    if (!notify_retry(s_imgChar, pkt, n + img::DATA_HDR_LEN)) {
      LOGF("IMG: paket %u gonderilemedi", seq);
      return false;
    }
  }

  const uint16_t crc = crc16_ccitt(jpeg, len);
  const uint8_t end[img::END_LEN] = {img::PKT_END, (uint8_t)(crc >> 8), (uint8_t)crc};  // BE
  const bool ok = notify_retry(s_imgChar, end, sizeof(end));
  LOGF("IMG: %u bayt, %u paket, MTU %u, CRC 0x%04x %s", (unsigned)len, seq, s_mtu, crc, ok ? "OK" : "HATA");
  return ok;
}
