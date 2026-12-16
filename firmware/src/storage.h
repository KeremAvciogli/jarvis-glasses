// microSD (SD_MMC 1-bit) - /DCIM altında sıralı dosya adları
#pragma once
#include <Arduino.h>

bool sd_ensure();  // takılı değilse bağla (kart sonradan takılırsa tekrar dener)
void sd_end();
// "/DCIM/IMG_00042.JPG" gibi kullanılmamış bir yol döndürür (sayaç NVS'de, deep sleep'ten etkilenmez)
String sd_next_path(const char* prefix, const char* ext);
bool sd_write_file(const String& path, const uint8_t* data, size_t len);
