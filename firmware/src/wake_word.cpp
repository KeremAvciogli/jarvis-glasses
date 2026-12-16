#include "wake_word.h"

#include <Arduino.h>
#include <driver/i2s.h>

#include "config.h"
#include "pin_config.h"

namespace {

constexpr i2s_port_t MIC_PORT = I2S_NUM_0;  // kamera LCD_CAM kullanır, I2S0 boş

WakeWordModel* s_model = nullptr;
WakeDetectedFn s_onDetected = nullptr;
volatile uint32_t s_lastFire = 0;
volatile float s_rms = 0;
volatile int16_t s_peak = 0;
volatile uint32_t s_frames = 0;

void fire() {
  const uint32_t now = millis();
  if (s_lastFire && now - s_lastFire < WAKE_REFRACTORY_MS) return;
  s_lastFire = now;
  if (s_onDetected) s_onDetected();
}

bool mic_begin() {
  i2s_config_t cfg = {};
  cfg.mode = (i2s_mode_t)(I2S_MODE_MASTER | I2S_MODE_RX);
  cfg.sample_rate = MIC_SAMPLE_RATE;
  cfg.bits_per_sample = I2S_BITS_PER_SAMPLE_32BIT;  // INMP441: 24-bit veri, 32-bit slot
  cfg.channel_format = I2S_CHANNEL_FMT_ONLY_LEFT;   // L/R = GND -> sol kanal
  cfg.communication_format = I2S_COMM_FORMAT_STAND_I2S;
  cfg.intr_alloc_flags = ESP_INTR_FLAG_LEVEL1;
  cfg.dma_buf_count = 4;
  cfg.dma_buf_len = 256;

  i2s_pin_config_t pins = {};
  pins.mck_io_num = I2S_PIN_NO_CHANGE;
  pins.bck_io_num = MIC_PIN_SCK;
  pins.ws_io_num = MIC_PIN_WS;
  pins.data_out_num = I2S_PIN_NO_CHANGE;
  pins.data_in_num = MIC_PIN_SD;

  if (i2s_driver_install(MIC_PORT, &cfg, 0, nullptr) != ESP_OK) return false;
  if (i2s_set_pin(MIC_PORT, &pins) != ESP_OK) return false;
  i2s_zero_dma_buffer(MIC_PORT);
  return true;
}

void mic_task(void*) {
  const size_t n = s_model->frameSamples();
  int32_t* raw = (int32_t*)malloc(n * sizeof(int32_t));
  int16_t* pcm = (int16_t*)malloc(n * sizeof(int16_t));
  for (;;) {
    size_t bytes = 0;
    if (i2s_read(MIC_PORT, raw, n * sizeof(int32_t), &bytes, portMAX_DELAY) != ESP_OK) continue;
    const size_t got = bytes / sizeof(int32_t);
    float energy = 0;
    int16_t peak = 0;
    for (size_t i = 0; i < got; ++i) {
      int32_t s = raw[i] >> MIC_SAMPLE_SHIFT;
      pcm[i] = (int16_t)(s > 32767 ? 32767 : (s < -32768 ? -32768 : s));
      energy += (float)pcm[i] * pcm[i];
      const int16_t a = pcm[i] < 0 ? (pcm[i] == -32768 ? 32767 : -pcm[i]) : pcm[i];
      if (a > peak) peak = a;
    }
    if (got) {
      s_rms = sqrtf(energy / got);
      s_peak = peak;
      s_frames = s_frames + 1;
    }
    if (s_model->process(pcm, got)) fire();
  }
}

}  // namespace

bool wake_word_begin(WakeWordModel* model, WakeDetectedFn onDetected) {
  s_model = model;
  s_onDetected = onDetected;
#if WAKE_WORD_TEST_INPUTS
  pinMode(WAKE_TEST_BUTTON_PIN, INPUT_PULLUP);
#endif
  if (!s_model->begin(MIC_SAMPLE_RATE) || !mic_begin()) {
    LOGF("WAKE: mikrofon/model baslatilamadi");
    return false;
  }
  // Core 0: Faz 2'de inference yükü ana döngüyü (core 1) bloklamasın
  xTaskCreatePinnedToCore(mic_task, "wakeword", 8192, nullptr, 3, nullptr, 0);
  LOGF("WAKE: INMP441 dinleniyor (%d Hz)", MIC_SAMPLE_RATE);
  return true;
}

void wake_word_trigger_test() {
  LOGF("WAKE: test tetigi");
  fire();
}

MicLevel wake_word_mic_level() { return {s_rms, s_peak, s_frames}; }

void wake_word_poll_test_inputs() {
#if WAKE_WORD_TEST_INPUTS
  static bool lastLevel = HIGH;
  static uint32_t lastEdge = 0;
  const bool level = digitalRead(WAKE_TEST_BUTTON_PIN);
  if (level != lastLevel && millis() - lastEdge > 50) {
    lastEdge = millis();
    lastLevel = level;
    if (level == LOW) wake_word_trigger_test();
  }
#endif
}
