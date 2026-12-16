#include "video_rec.h"

#include <SD_MMC.h>

#include "camera_ctl.h"
#include "config.h"
#include "imu.h"
#include "storage.h"

namespace {

struct IdxEntry {
  uint32_t offset;  // 'movi' fourcc'sine göre
  uint32_t size;
};

// AVI başlığı yerleşimi (RIFF/hdrl/avih/strl/strh/strf/LIST movi)
constexpr uint32_t AVI_HDR_SIZE = 224;

File s_avi;
File s_csv;
IdxEntry* s_idx = nullptr;
SemaphoreHandle_t s_done = nullptr;  // her task çıkışta bir kez verir
volatile bool s_run = false;
volatile bool s_active = false;
volatile bool s_autoStop = false;
uint32_t s_frames = 0, s_moviBytes = 0, s_maxFrame = 0;
uint32_t s_t0 = 0, s_tLast = 0;
uint16_t s_w = 0, s_h = 0;

void put16(uint8_t* p, uint16_t v) { p[0] = v; p[1] = v >> 8; }
void put32(uint8_t* p, uint32_t v) { p[0] = v; p[1] = v >> 8; p[2] = v >> 16; p[3] = v >> 24; }
void putcc(uint8_t* p, const char* cc) { memcpy(p, cc, 4); }

void build_header(uint8_t* h, uint32_t durMs) {
  memset(h, 0, AVI_HDR_SIZE);
  const uint32_t usPerFrame = s_frames ? (uint32_t)((uint64_t)durMs * 1000 / s_frames) : 1000000 / VIDEO_FPS;
  const uint32_t fpsX1000 = durMs ? (uint32_t)((uint64_t)s_frames * 1000000 / durMs) : VIDEO_FPS * 1000;
  const uint32_t bytesPerSec = durMs ? (uint32_t)((uint64_t)s_moviBytes * 1000 / durMs) : 0;

  putcc(h + 0, "RIFF");
  put32(h + 4, AVI_HDR_SIZE - 8 + s_moviBytes + 8 + s_frames * 16);
  putcc(h + 8, "AVI ");
  putcc(h + 12, "LIST");
  put32(h + 16, 192);
  putcc(h + 20, "hdrl");

  putcc(h + 24, "avih");
  put32(h + 28, 56);
  uint8_t* a = h + 32;
  put32(a + 0, usPerFrame);
  put32(a + 4, bytesPerSec);
  put32(a + 12, 0x10);  // AVIF_HASINDEX
  put32(a + 16, s_frames);
  put32(a + 24, 1);     // stream sayısı
  put32(a + 28, s_maxFrame);
  put32(a + 32, s_w);
  put32(a + 36, s_h);

  putcc(h + 88, "LIST");
  put32(h + 92, 116);
  putcc(h + 96, "strl");
  putcc(h + 100, "strh");
  put32(h + 104, 56);
  uint8_t* s = h + 108;
  putcc(s + 0, "vids");
  putcc(s + 4, "MJPG");
  put32(s + 20, 1000);      // dwScale
  put32(s + 24, fpsX1000);  // dwRate -> fps = rate/scale (gerçek ölçülen)
  put32(s + 32, s_frames);
  put32(s + 36, s_maxFrame);
  put32(s + 40, 0xFFFFFFFF);
  put16(s + 52, s_w);
  put16(s + 54, s_h);

  putcc(h + 164, "strf");
  put32(h + 168, 40);
  uint8_t* b = h + 172;
  put32(b + 0, 40);
  put32(b + 4, s_w);
  put32(b + 8, s_h);
  put16(b + 12, 1);
  put16(b + 14, 24);
  putcc(b + 16, "MJPG");
  put32(b + 20, (uint32_t)s_w * s_h * 3);

  putcc(h + 212, "LIST");
  put32(h + 216, 4 + s_moviBytes);
  putcc(h + 220, "movi");
}

bool write_frame(const uint8_t* data, uint32_t len) {
  uint8_t ch[8];
  putcc(ch, "00dc");
  put32(ch + 4, len);
  const uint8_t pad = 0;
  if (s_avi.write(ch, 8) != 8 || s_avi.write(data, len) != len) return false;
  if ((len & 1) && s_avi.write(&pad, 1) != 1) return false;
  s_idx[s_frames++] = {4 + s_moviBytes, len};
  s_moviBytes += 8 + len + (len & 1);
  if (len > s_maxFrame) s_maxFrame = len;
  s_tLast = millis();
  return true;
}

void video_task(void*) {
  const TickType_t period = pdMS_TO_TICKS(1000 / VIDEO_FPS);
  TickType_t last = xTaskGetTickCount();
  while (s_run) {
    camera_fb_t* fb = esp_camera_fb_get();
    if (fb) {
      const bool ok = write_frame(fb->buf, fb->len);
      esp_camera_fb_return(fb);
      if (!ok || s_frames >= VIDEO_MAX_FRAMES || s_moviBytes >= VIDEO_MAX_BYTES) {
        LOGF("VIDEO otomatik durdu (%s)", ok ? "limit" : "SD yazma hatasi");
        s_autoStop = true;
        s_run = false;
        break;
      }
    }
    vTaskDelayUntil(&last, period);
  }
  xSemaphoreGive(s_done);
  vTaskDelete(nullptr);
}

void imu_log_task(void*) {
  const TickType_t period = pdMS_TO_TICKS(1000 / IMU_LOG_HZ);
  TickType_t last = xTaskGetTickCount();
  char line[96];
  while (s_run) {
    ImuSample m;
    if (imu_read(m)) {
      const int n = snprintf(line, sizeof(line), "%lu,%.3f,%.3f,%.3f,%.4f,%.4f,%.4f\n",
                             (unsigned long)(millis() - s_t0), m.gx, m.gy, m.gz, m.ax, m.ay, m.az);
      s_csv.write((const uint8_t*)line, n);
    }
    vTaskDelayUntil(&last, period);
  }
  xSemaphoreGive(s_done);
  vTaskDelete(nullptr);
}

void finalize_avi() {
  s_avi.seek(AVI_HDR_SIZE + s_moviBytes);  // yarım kalmış (hatalı) son kareyi ez
  uint8_t ih[8];
  putcc(ih, "idx1");
  put32(ih + 4, s_frames * 16);
  s_avi.write(ih, 8);
  uint8_t e[16];
  putcc(e, "00dc");
  put32(e + 4, 0x10);  // AVIIF_KEYFRAME (MJPEG'de her kare)
  for (uint32_t i = 0; i < s_frames; ++i) {
    put32(e + 8, s_idx[i].offset);
    put32(e + 12, s_idx[i].size);
    s_avi.write(e, 16);
  }
  uint8_t hdr[AVI_HDR_SIZE];
  build_header(hdr, s_tLast - s_t0);
  s_avi.seek(0);
  s_avi.write(hdr, AVI_HDR_SIZE);
  s_avi.close();
}

void release_resources() {
  if (s_avi) s_avi.close();
  if (s_csv) s_csv.close();
  free(s_idx);
  s_idx = nullptr;
  cam_end();
}

}  // namespace

bool video_start() {
  if (s_active) return false;
  if (!sd_ensure()) return false;
  if (!s_done) s_done = xSemaphoreCreateCounting(2, 0);

  const String aviPath = sd_next_path("VID", ".AVI");
  const String csvPath = aviPath.substring(0, aviPath.length() - 4) + ".CSV";

  if (!cam_begin(CamMode::VIDEO)) return false;
  s_idx = (IdxEntry*)ps_malloc(VIDEO_MAX_FRAMES * sizeof(IdxEntry));
  s_avi = SD_MMC.open(aviPath, FILE_WRITE);
  s_csv = SD_MMC.open(csvPath, FILE_WRITE);
  if (!s_idx || !s_avi || !s_csv) {
    LOGF("VIDEO baslatilamadi");
    release_resources();
    return false;
  }

  s_w = resolution[VIDEO_FRAMESIZE].width;
  s_h = resolution[VIDEO_FRAMESIZE].height;
  s_frames = s_moviBytes = s_maxFrame = 0;
  uint8_t hdr[AVI_HDR_SIZE];
  build_header(hdr, 0);  // yer tutucu, durdurunca yeniden yazılır
  s_avi.write(hdr, AVI_HDR_SIZE);
  s_csv.print("timestamp_ms,gx,gy,gz,ax,ay,az\n");

  s_t0 = s_tLast = millis();
  s_autoStop = false;
  s_run = true;
  s_active = true;
  xTaskCreatePinnedToCore(video_task, "video", 6144, nullptr, 2, nullptr, 1);
  xTaskCreatePinnedToCore(imu_log_task, "imulog", 4096, nullptr, 3, nullptr, 1);
  LOGF("VIDEO basladi: %s", aviPath.c_str());
  return true;
}

void video_stop() {
  if (!s_active) return;
  s_run = false;
  for (int i = 0; i < 2; ++i) xSemaphoreTake(s_done, pdMS_TO_TICKS(5000));
  finalize_avi();
  release_resources();
  s_active = false;
  s_autoStop = false;
  LOGF("VIDEO durdu: %lu kare, %lu KB", (unsigned long)s_frames, (unsigned long)(s_moviBytes / 1024));
}

bool video_active() { return s_active; }

bool video_auto_stopped() { return s_active && s_autoStop; }
