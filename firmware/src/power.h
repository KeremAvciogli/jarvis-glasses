// Güç yönetimi: RGB LED gizli mod, hareketsizlik zamanlayıcısı, deep sleep (GPIO14 / GPIO1 ile uyanış)
#pragma once
#include <stdint.h>

void power_init();                         // setup()'ın ilk satırı: LED kapat, sleep hold'larını bırak
const char* power_wake_cause();
void power_touch();                        // aktivite -> zamanlayıcıyı sıfırla (her task'tan çağrılabilir)
bool power_idle_expired(bool sleepAllowed);
[[noreturn]] void power_deep_sleep();      // çağırmadan önce modülleri kapat
