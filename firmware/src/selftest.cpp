#include "selftest.h"

#include <SD_MMC.h>
#include <esp_heap_caps.h>
#include <img_converters.h>
#include <math.h>

#include "camera_ctl.h"
#include "config.h"
#include "imu.h"
#include "pin_config.h"
#include "power.h"
#include "storage.h"
#include "video_rec.h"
#include "wake_word.h"

namespace {

int s_pass = 0, s_fail = 0, s_skip = 0;

void result(const char* name, int status, const char* fmt, ...) {  // status: 1 OK, 0 FAIL, -1 SKIP
  char msg[160];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(msg, sizeof(msg), fmt, ap);
  va_end(ap);
  (status > 0 ? s_pass : status == 0 ? s_fail : s_skip)++;
  Serial.printf("[SELFTEST] %-8s %-4s %s\n", name, status > 0 ? "OK" : status == 0 ? "FAIL" : "SKIP", msg);
}

// --- Kamera ASCII önizleme: yönü (vflip/hmirror) telefonsuz kontrol etmek için --------------
void ascii_preview(const camera_fb_t* fb) {
  const size_t rgbLen = fb->width * fb->height * 3;
  uint8_t* rgb = (uint8_t*)ps_malloc(rgbLen);
  if (!rgb || !fmt2rgb888(fb->buf, fb->len, fb->format, rgb)) {
    Serial.println("  (onizleme cozulemedi)");
    free(rgb);
    return;
  }
  static const char RAMP[] = " .:-=+*#%@";  // koyu -> parlak
  const int cols = 64, rows = cols * fb->height / fb->width / 2;  // karakterler ~2:1 uzun
  Serial.printf("  +%.*s+  vflip=%d hmirror=%d (parlak bir nesneyi ust-sola tut)\n", cols,
                "----------------------------------------------------------------", cam_vflip(), cam_hmirror());
  char line[cols + 1];
  for (int r = 0; r < rows; ++r) {
    for (int c = 0; c < cols; ++c) {
      const uint8_t* p = rgb + ((r * fb->height / rows) * fb->width + c * fb->width / cols) * 3;
      const int luma = (p[0] + 2 * p[1] + p[2]) / 4;  // RGB/BGR sırasından bağımsız
      line[c] = RAMP[luma * (sizeof(RAMP) - 2) / 255];
    }
    line[cols] = 0;
    Serial.printf("  |%s|\n", line);
  }
  free(rgb);
}

bool preview_frame() {
  if (video_active()) {
    Serial.println("  video kaydi suruyor: yon canli uygulandi, onizleme atlandi");
    return false;
  }
  if (!cam_begin(CamMode::AI_FRAME)) return false;
  camera_fb_t* fb = esp_camera_fb_get();
  if (fb) {
    ascii_preview(fb);
    esp_camera_fb_return(fb);
  }
  cam_end();
  return fb != nullptr;
}

// --- Testler ---------------------------------------------------------------------------------
void test_psram() {
  const size_t total = ESP.getPsramSize();
  constexpr size_t N = 1024 * 1024 / sizeof(uint32_t);  // 1 MB desen testi
  uint32_t* buf = (uint32_t*)ps_malloc(N * sizeof(uint32_t));
  if (!total || !buf) {
    result("PSRAM", 0, "PSRAM yok/ayrilamadi (toplam %u KB) - qio_opi ayarini kontrol et", (unsigned)(total / 1024));
    return;
  }
  uint32_t t0 = micros();
  for (size_t i = 0; i < N; ++i) buf[i] = i * 2654435761u;
  const uint32_t tw = micros() - t0;
  size_t bad = 0;
  t0 = micros();
  for (size_t i = 0; i < N; ++i) bad += buf[i] != i * 2654435761u;
  const uint32_t tr = micros() - t0;
  free(buf);
  result("PSRAM", total >= 7 * 1024 * 1024 && !bad, "%u KB toplam, %u KB bos, 1MB desen %s, yaz %.1f / oku %.1f MB/s",
         (unsigned)(total / 1024), (unsigned)(ESP.getFreePsram() / 1024), bad ? "HATALI" : "dogru",
         1e6f / tw, 1e6f / tr);
}

void test_camera() {
  if (video_active()) return result("KAMERA", -1, "video kaydi suruyor");
  uint32_t t0 = millis();
  if (!cam_begin(CamMode::AI_FRAME)) return result("KAMERA", 0, "esp_camera_init basarisiz (SCCB GPIO4/5, XCLK 15)");
  const uint32_t tInit = millis() - t0;
  sensor_t* s = esp_camera_sensor_get();
  const uint16_t pid = s ? s->id.PID : 0;

  constexpr int FRAMES = 5;
  size_t minLen = SIZE_MAX, maxLen = 0;
  int got = 0;
  t0 = millis();
  for (int i = 0; i < FRAMES; ++i) {
    camera_fb_t* fb = esp_camera_fb_get();
    if (!fb) continue;
    ++got;
    minLen = min(minLen, fb->len);
    maxLen = max(maxLen, fb->len);
    if (i == FRAMES - 1) ascii_preview(fb);
    esp_camera_fb_return(fb);
  }
  const uint32_t dt = millis() - t0;
  cam_end();
  result("KAMERA", got == FRAMES && pid == OV3660_PID, "PID 0x%04x%s, init %lu ms, %d/%d kare, %.1f fps, JPEG %u-%u KB",
         pid, pid == OV3660_PID ? " (OV3660)" : " (beklenmeyen)", (unsigned long)tInit, got, FRAMES,
         dt ? got * 1000.f / dt : 0.f, (unsigned)(got ? minLen / 1024 : 0), (unsigned)(maxLen / 1024));
}

void test_sd() {
  if (video_active()) return result("SD", -1, "video kaydi SD'ye yaziyor");
  if (!sd_ensure()) return result("SD", 0, "kart baglanamadi (CMD38 CLK39 D0 40, 1-bit)");
  constexpr size_t BLK = 32 * 1024, COUNT = 32;  // 1 MB
  constexpr const char* PATH = "/selftest.bin";
  uint8_t* buf = (uint8_t*)heap_caps_malloc(BLK, MALLOC_CAP_DMA);
  if (!buf) return result("SD", 0, "tampon ayrilamadi");

  File f = SD_MMC.open(PATH, FILE_WRITE);
  bool ok = (bool)f;
  uint32_t t0 = millis();
  for (size_t b = 0; ok && b < COUNT; ++b) {
    memset(buf, (int)(b * 37 + 11), BLK);
    ok &= f.write(buf, BLK) == BLK;
  }
  if (f) f.close();  // close() flush dahil -> süreye girer
  const uint32_t tw = millis() - t0;

  f = SD_MMC.open(PATH, FILE_READ);
  t0 = millis();
  for (size_t b = 0; ok && f && b < COUNT; ++b) {
    ok &= f.read(buf, BLK) == BLK && buf[0] == (uint8_t)(b * 37 + 11) && buf[BLK - 1] == buf[0];
  }
  const uint32_t tr = millis() - t0;
  if (f) f.close();
  SD_MMC.remove(PATH);
  free(buf);
  result("SD", ok, "%llu MB kart, %llu MB dolu, 1MB yaz %.2f MB/s, oku %.2f MB/s, dogrulama %s",
         SD_MMC.cardSize() >> 20, SD_MMC.usedBytes() >> 20, tw ? 1000.f / tw : 0.f, tr ? 1000.f / tr : 0.f,
         ok ? "dogru" : "HATALI");
}

void test_imu() {
  ImuSample m;
  if (!imu_read(m)) return result("MPU6050", 0, "I2C yanit yok (SDA 47, SCL 21, adres 0x%02x)", IMU_I2C_ADDR);
  float gsum = 0, gmax = 0;
  constexpr int N = 10;
  for (int i = 0; i < N; ++i) {  // 1 sn canli okuma, 10 Hz
    if (!imu_read(m)) return result("MPU6050", 0, "okuma koptu");
    const float a = sqrtf(m.ax * m.ax + m.ay * m.ay + m.az * m.az);
    const float g = sqrtf(m.gx * m.gx + m.gy * m.gy + m.gz * m.gz);
    gsum += a;
    gmax = max(gmax, g);
    Serial.printf("  pitch %6.1f  roll %6.1f deg | a %5.2f %5.2f %5.2f g (|a| %.2f) | gyro %6.1f %6.1f %6.1f dps\n",
                  degrees(atan2f(-m.ax, sqrtf(m.ay * m.ay + m.az * m.az))), degrees(atan2f(m.ay, m.az)), m.ax, m.ay,
                  m.az, a, m.gx, m.gy, m.gz);
    delay(100);
  }
  const float amean = gsum / N;
  result("MPU6050", amean > 0.8f && amean < 1.2f, "|a| ort %.2f g (beklenen ~1.00), gyro maks %.1f dps%s, INT(GPIO14)=%d",
         amean, gmax, gmax > 20 ? " (hareket var)" : "", digitalRead(IMU_PIN_INT));
}

void test_mic() {
  const MicLevel a = wake_word_mic_level();
  float rmsSum = 0;
  int16_t peak = 0;
  constexpr int N = 10;
  for (int i = 0; i < N; ++i) {  // 1 sn
    delay(100);
    const MicLevel l = wake_word_mic_level();
    rmsSum += l.rms;
    peak = max(peak, l.peak);
  }
  const MicLevel b = wake_word_mic_level();
  const uint32_t frames = b.frames - a.frames;
  const float rms = rmsSum / N;
  const float dbfs = rms > 0 ? 20.f * log10f(rms / 32768.f) : -120.f;
  char bar[21];
  const int n = constrain((int)((dbfs + 90.f) / 4.5f), 0, 20);  // -90..0 dBFS
  for (int i = 0; i < 20; ++i) bar[i] = i < n ? '#' : '.';
  bar[20] = 0;
  if (!frames) return result("MIC", 0, "I2S veri akmiyor (SCK 41, WS 42, SD 2)");
  result("MIC", rms > 0.5f, "[%s] RMS %.1f (%.1f dBFS), tepe %d, %lu kare/sn%s", bar, rms, dbfs, peak,
         (unsigned long)frames, rms > 0.5f ? " - konusarak seviyenin arttigini kontrol et" : " - hep sifir: SD/L-R baglantisi?");
}

void test_led() {
  const int level = digitalRead(RGB_LED_PIN);  // OUTPUT modunda giriş tamponu da açık (0x03)
  result("LED48", level == LOW, "veri hatti %s, WS2812'ye siyah gonderildi (gizli mod)", level == LOW ? "LOW" : "HIGH!");
}

void run_all() {
  s_pass = s_fail = s_skip = 0;
  Serial.println("\n========== JARVIS SELF-TEST ==========");
  test_psram();
  test_camera();
  test_sd();
  test_imu();
  test_mic();
  test_led();
  Serial.printf("========== %d OK, %d FAIL, %d SKIP ==========\n\n", s_pass, s_fail, s_skip);
}

}  // namespace

void selftest_print_help() {
  Serial.println("Seri komutlar: t=self-test  f=vflip  m=hmirror  w=Hey Jarvis testi  h=yardim");
}

void selftest_poll() {
  while (Serial.available()) {
    const int c = Serial.read();
    switch (c) {
      case 't': case 'T':
        power_touch();
        run_all();
        break;
      case 'f': case 'F':
        Serial.printf("[SELFTEST] vflip=%d kaydedildi (NVS)\n", cam_toggle_vflip());
        preview_frame();
        break;
      case 'm': case 'M':
        Serial.printf("[SELFTEST] hmirror=%d kaydedildi (NVS)\n", cam_toggle_hmirror());
        preview_frame();
        break;
      case 'w': case 'W':
#if WAKE_WORD_TEST_INPUTS
        wake_word_trigger_test();
#else
        Serial.println("[SELFTEST] WAKE_WORD_TEST_INPUTS=0, test tetigi kapali");
#endif
        break;
      case 'h': case 'H': case '?':
        selftest_print_help();
        break;
      default:
        break;  // \r \n vb.
    }
    power_touch();
  }
}
