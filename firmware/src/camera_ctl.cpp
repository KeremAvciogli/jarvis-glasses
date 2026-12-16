#include "camera_ctl.h"

#include <Preferences.h>

#include "config.h"
#include "pin_config.h"

namespace {

bool s_on = false;
bool s_vflip = CAM_VFLIP;
bool s_hmirror = CAM_HMIRROR;

constexpr const char* NVS_NS = "jarvis";
constexpr const char* KEY_VFLIP = "cam_vflip";
constexpr const char* KEY_HMIRROR = "cam_hmirror";

void save_orientation() {
  Preferences p;
  p.begin(NVS_NS, false);
  p.putBool(KEY_VFLIP, s_vflip);
  p.putBool(KEY_HMIRROR, s_hmirror);
  p.end();
}

void apply_orientation() {
  sensor_t* s = s_on ? esp_camera_sensor_get() : nullptr;
  if (!s) return;  // kapalıysa bir sonraki cam_begin() uygular
  s->set_vflip(s, s_vflip);
  s->set_hmirror(s, s_hmirror);
}

constexpr int OV_SYSTEM_CTRL0 = 0x3008;  // OV3660: bit6 = yazılımsal power-down
constexpr int OV_SW_POWERDOWN = 0x42;

bool init_sensor(framesize_t size, int quality, int fbCount, int warmup) {
  if (s_on) cam_end();

  camera_config_t c = {};
  c.pin_pwdn = CAM_PIN_PWDN;
  c.pin_reset = CAM_PIN_RESET;
  c.pin_xclk = CAM_PIN_XCLK;
  c.pin_sccb_sda = CAM_PIN_SIOD;
  c.pin_sccb_scl = CAM_PIN_SIOC;
  c.pin_d7 = CAM_PIN_D7;
  c.pin_d6 = CAM_PIN_D6;
  c.pin_d5 = CAM_PIN_D5;
  c.pin_d4 = CAM_PIN_D4;
  c.pin_d3 = CAM_PIN_D3;
  c.pin_d2 = CAM_PIN_D2;
  c.pin_d1 = CAM_PIN_D1;
  c.pin_d0 = CAM_PIN_D0;
  c.pin_vsync = CAM_PIN_VSYNC;
  c.pin_href = CAM_PIN_HREF;
  c.pin_pclk = CAM_PIN_PCLK;
  c.xclk_freq_hz = CAM_XCLK_HZ;
  c.ledc_timer = LEDC_TIMER_0;
  c.ledc_channel = LEDC_CHANNEL_0;
  c.pixel_format = PIXFORMAT_JPEG;
  c.frame_size = size;
  c.jpeg_quality = quality;
  c.fb_count = fbCount;
  c.fb_location = CAMERA_FB_IN_PSRAM;
  c.grab_mode = fbCount > 1 ? CAMERA_GRAB_LATEST : CAMERA_GRAB_WHEN_EMPTY;

  esp_err_t err = esp_camera_init(&c);
  if (err != ESP_OK) {
    LOGF("CAM init hata 0x%x", err);
    return false;
  }
  s_on = true;
  apply_orientation();
  for (int i = 0; i < warmup; ++i) {
    camera_fb_t* fb = esp_camera_fb_get();
    if (fb) esp_camera_fb_return(fb);
  }
  return true;
}

}  // namespace

bool cam_begin(CamMode mode) {
  switch (mode) {
    case CamMode::PHOTO_FULL:
      return init_sensor(PHOTO_FRAMESIZE, PHOTO_JPEG_QUALITY, 1, CAM_WARMUP_FRAMES);
    case CamMode::AI_FRAME:
      return init_sensor(AI_FRAMESIZE, AI_JPEG_QUALITY, 2, CAM_WARMUP_FRAMES);
    case CamMode::VIDEO:
      return init_sensor(VIDEO_FRAMESIZE, VIDEO_JPEG_QUALITY, 2, CAM_WARMUP_FRAMES);
  }
  return false;
}

void cam_end() {
  if (!s_on) return;
  sensor_t* s = esp_camera_sensor_get();
  if (s) s->set_reg(s, OV_SYSTEM_CTRL0, 0xFF, OV_SW_POWERDOWN);  // PWDN pini yok -> SCCB ile standby
  esp_camera_deinit();
  s_on = false;
}

bool cam_is_on() { return s_on; }

void cam_load_orientation() {
  Preferences p;
  p.begin(NVS_NS, false);  // RW: ilk açılışta namespace yoksa oluştur (RO açılış hata loglar)
  s_vflip = p.getBool(KEY_VFLIP, CAM_VFLIP);
  s_hmirror = p.getBool(KEY_HMIRROR, CAM_HMIRROR);
  p.end();
}

bool cam_toggle_vflip() {
  s_vflip = !s_vflip;
  save_orientation();
  apply_orientation();
  return s_vflip;
}

bool cam_toggle_hmirror() {
  s_hmirror = !s_hmirror;
  save_orientation();
  apply_orientation();
  return s_hmirror;
}

bool cam_vflip() { return s_vflip; }
bool cam_hmirror() { return s_hmirror; }

bool cam_probe() {
  if (!init_sensor(FRAMESIZE_QVGA, 12, 1, 0)) return false;
  sensor_t* s = esp_camera_sensor_get();
  LOGF("CAM PID=0x%04x %s", s ? s->id.PID : 0, (s && s->id.PID == OV3660_PID) ? "(OV3660)" : "(beklenmeyen sensor)");
  cam_end();
  return true;
}
