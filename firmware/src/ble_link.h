// NimBLE GATT sunucusu: olay bildirimi, komut alma, paketli JPEG akışı (bkz. include/ble_protocol.h)
#pragma once
#include <stddef.h>
#include <stdint.h>

using BleCommandHandler = void (*)(uint8_t cmd);  // NimBLE host task'ından çağrılır: kısa tut (kuyruğa at)

void ble_begin(BleCommandHandler onCommand);
bool ble_connected();
void ble_notify_event(uint8_t code);                   // CHAR_EVENT_NOTIFY, 1 bayt
bool ble_send_image(const uint8_t* jpeg, size_t len);  // CHAR_IMAGE_STREAM, bloklar (start/data/end)
