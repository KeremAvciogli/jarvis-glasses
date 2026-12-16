// Jarvis Glasses - ESP32-S3 N16R8 ana firmware
// Normal çalışma: yalnızca BLE açık, Wi-Fi kapalı, kamera standby, mikrofon wake-word dinliyor.
#include <Arduino.h>

#include "ble_link.h"
#include "ble_protocol.h"
#include "button.h"
#include "camera_ctl.h"
#include "config.h"
#include "gallery.h"
#include "imu.h"
#include "power.h"
#include "selftest.h"
#include "storage.h"
#include "video_rec.h"
#include "wake_word.h"

namespace {

QueueHandle_t s_cmdQueue = nullptr;     // BLE + buton komutları tek kuyrukta, loop() işler
PlaceholderWakeWordModel s_wakeModel;   // FAZ 2: eğitilen microWakeWord / Edge Impulse modeli ile değiştir

void post_command(uint8_t c) { xQueueSend(s_cmdQueue, &c, 0); }

void on_wake_word() {
  power_touch();
  ble_notify_event(evt::WAKE_WORD);
  LOGF("Hey Jarvis -> 0x01");
}

void do_sd_photo() {
  if (video_active()) {
    LOGF("FOTO: video kaydi sirasinda kamera mesgul");
    return;
  }
  if (!sd_ensure() || !cam_begin(CamMode::PHOTO_FULL)) return;
  camera_fb_t* fb = esp_camera_fb_get();
  bool ok = false;
  String path;
  if (fb) {
    path = sd_next_path("IMG", ".JPG");
    ok = sd_write_file(path, fb->buf, fb->len);
    LOGF("FOTO: %s %ux%u %u bayt %s", path.c_str(), fb->width, fb->height, (unsigned)fb->len, ok ? "OK" : "HATA");
    esp_camera_fb_return(fb);
  }
  cam_end();
  if (ok) ble_notify_event(evt::PHOTO_SAVED);
}

void do_ai_frame() {
  if (video_active()) {
    LOGF("AI: video kaydi sirasinda kamera mesgul");
    return;
  }
  if (!cam_begin(CamMode::AI_FRAME)) return;
  sensor_t* s = esp_camera_sensor_get();
  int q = AI_JPEG_QUALITY;
  camera_fb_t* fb = esp_camera_fb_get();
  // ~40-60KB hedefi: büyükse JPEG sıkıştırmasını artır
  while (fb && fb->len > AI_JPEG_MAX_BYTES && q + AI_JPEG_QUALITY_STEP <= AI_JPEG_QUALITY_LIMIT) {
    esp_camera_fb_return(fb);
    q += AI_JPEG_QUALITY_STEP;
    s->set_quality(s, q);
    for (int i = 0; i < 2; ++i) {  // eski kalitedeki kareleri at
      fb = esp_camera_fb_get();
      if (fb) esp_camera_fb_return(fb);
    }
    fb = esp_camera_fb_get();
  }
  uint8_t* jpg = nullptr;
  size_t len = 0;
  if (fb) {
    len = fb->len;
    jpg = (uint8_t*)ps_malloc(len);  // PSRAM kopyası -> kamera aktarımdan önce kapanabilir
    if (jpg) memcpy(jpg, fb->buf, len);
    esp_camera_fb_return(fb);
  }
  cam_end();
  if (!jpg) {
    LOGF("AI: kare alinamadi");
    return;
  }
  LOGF("AI: %u bayt JPEG (q=%d)", (unsigned)len, q);
  ble_send_image(jpg, len);
  free(jpg);
}

void toggle_video() {
  if (video_active()) {
    video_stop();
    ble_notify_event(evt::VIDEO_STOPPED);
  } else if (video_start()) {
    ble_notify_event(evt::VIDEO_STARTED);
  }
}

void handle_command(uint8_t c) {
  power_touch();
  switch (c) {
    case cmd::AI_FRAME: do_ai_frame(); break;
    case cmd::SD_PHOTO: do_sd_photo(); break;
    case cmd::SD_VIDEO_TOGGLE: toggle_video(); break;
    case cmd::GALLERY_ON: gallery_start(); break;
    case cmd::GALLERY_OFF: gallery_stop(); break;
    default: LOGF("Bilinmeyen komut 0x%02x", c); break;
  }
}

void enter_deep_sleep() {
  gallery_stop();
  video_stop();
  cam_end();
  sd_end();
  imu_prepare_sleep();
  power_deep_sleep();
}

}  // namespace

void setup() {
  power_init();  // önce RGB LED'i kapat (gizli mod)
  Serial.begin(115200);
  LOGF("Jarvis Glasses - uyanma: %s, PSRAM %u KB", power_wake_cause(), (unsigned)(ESP.getPsramSize() / 1024));

  s_cmdQueue = xQueueCreate(8, sizeof(uint8_t));
  button_begin();
  imu_begin();
  sd_ensure();
  cam_load_orientation();  // NVS'deki vflip/hmirror (self-test 'f'/'m' ile ayarlanır)
  cam_probe();             // sensörü bul, standby'a al
  ble_begin(post_command);
  wake_word_begin(&s_wakeModel, on_wake_word);
  // Wi-Fi hiç başlatılmaz; yalnızca 0x13 ile gallery_start() açar.
  selftest_print_help();
}

void loop() {
  switch (button_poll()) {
    case ButtonEvent::SHORT: post_command(cmd::SD_PHOTO); break;
    case ButtonEvent::LONG: post_command(cmd::SD_VIDEO_TOGGLE); break;
    default: break;
  }
  wake_word_poll_test_inputs();
  selftest_poll();  // seri: t / f / m / w / h

  uint8_t c;
  while (xQueueReceive(s_cmdQueue, &c, 0) == pdTRUE) handle_command(c);

  if (video_auto_stopped()) {
    video_stop();
    ble_notify_event(evt::VIDEO_STOPPED);
  }
  gallery_loop();

  static uint32_t lastImuPoll = 0;
  if (millis() - lastImuPoll >= IMU_MOTION_POLL_MS) {
    lastImuPoll = millis();
    if (imu_motion_pending()) power_touch();
  }
  if (power_idle_expired(!video_active() && !gallery_active())) enter_deep_sleep();

  delay(10);
}
