#include "storage.h"

#include <Preferences.h>
#include <SD_MMC.h>

#include "config.h"
#include "pin_config.h"

namespace {
bool s_mounted = false;
}

bool sd_ensure() {
  if (s_mounted) return true;
  SD_MMC.setPins(SD_PIN_CLK, SD_PIN_CMD, SD_PIN_D0);
  if (!SD_MMC.begin("/sdcard", true /*1-bit*/, false, SDMMC_FREQ_DEFAULT)) {
    LOGF("SD bagli degil");
    return false;
  }
  if (SD_MMC.cardType() == CARD_NONE) {
    SD_MMC.end();
    LOGF("SD kart yok");
    return false;
  }
  if (!SD_MMC.exists(DCIM_DIR)) SD_MMC.mkdir(DCIM_DIR);
  s_mounted = true;
  LOGF("SD hazir: %llu MB", SD_MMC.cardSize() / (1024ULL * 1024ULL));
  return true;
}

void sd_end() {
  if (!s_mounted) return;
  SD_MMC.end();
  s_mounted = false;
}

String sd_next_path(const char* prefix, const char* ext) {
  Preferences prefs;
  prefs.begin("jarvis", false);
  uint32_t n = prefs.getUInt("seq", 0);
  char path[40];
  do {
    ++n;
    snprintf(path, sizeof(path), DCIM_DIR "/%s_%05lu%s", prefix, (unsigned long)n, ext);
  } while (SD_MMC.exists(path));  // kart değiştirildiyse çakışmayı atla
  prefs.putUInt("seq", n);
  prefs.end();
  return String(path);
}

bool sd_write_file(const String& path, const uint8_t* data, size_t len) {
  File f = SD_MMC.open(path, FILE_WRITE);
  if (!f) return false;
  size_t written = f.write(data, len);
  f.close();
  return written == len;
}
