#include "power.h"

#include <Arduino.h>
#include <driver/gpio.h>
#include <driver/rtc_io.h>
#include <esp_sleep.h>

#include "config.h"
#include "pin_config.h"

namespace {

volatile uint32_t s_lastActivity = 0;

void rgb_led_off() {
  neopixelWrite(RGB_LED_PIN, 0, 0, 0);  // WS2812'ye siyah gönder
  pinMode(RGB_LED_PIN, OUTPUT);
  digitalWrite(RGB_LED_PIN, LOW);       // veri hattı LOW sabit
}

}  // namespace

void power_init() {
  gpio_hold_dis((gpio_num_t)RGB_LED_PIN);
  gpio_deep_sleep_hold_dis();
  rgb_led_off();
  // Uyandırma pinlerini RTC IO'dan normal GPIO'ya geri al
  rtc_gpio_deinit((gpio_num_t)BUTTON_PIN);
  rtc_gpio_deinit((gpio_num_t)IMU_PIN_INT);
  s_lastActivity = millis();
}

const char* power_wake_cause() {
  switch (esp_sleep_get_wakeup_cause()) {
    case ESP_SLEEP_WAKEUP_EXT0: return "buton (GPIO1)";
    case ESP_SLEEP_WAKEUP_EXT1: return "hareket (MPU6050 INT, GPIO14)";
    default: return "guc acilisi / reset";
  }
}

void power_touch() { s_lastActivity = millis(); }

bool power_idle_expired(bool sleepAllowed) {
  if (!sleepAllowed) {  // kayıt/galeri sürerken sayma; bittikten sonra tam süre beklenir
    s_lastActivity = millis();
    return false;
  }
  return millis() - s_lastActivity >= INACTIVITY_SLEEP_MS;
}

void power_deep_sleep() {
  LOGF("Deep sleep...");
  Serial.flush();

  // Uyanış basışı hemen tekrar uyandırmasın
  pinMode(BUTTON_PIN, INPUT_PULLUP);
  while (digitalRead(BUTTON_PIN) == LOW) delay(10);

  // GPIO48 RTC pini değil -> deep sleep boyunca dijital hold ile LOW tut (LED kesin kapalı)
  digitalWrite(RGB_LED_PIN, LOW);
  gpio_hold_en((gpio_num_t)RGB_LED_PIN);
  gpio_deep_sleep_hold_en();

  // GPIO1 buton: aktif LOW -> ext0
  esp_sleep_enable_ext0_wakeup((gpio_num_t)BUTTON_PIN, 0);
  rtc_gpio_pullup_en((gpio_num_t)BUTTON_PIN);
  rtc_gpio_pulldown_dis((gpio_num_t)BUTTON_PIN);

  // GPIO14 MPU6050 INT: aktif HIGH (latched) -> ext1
  esp_sleep_enable_ext1_wakeup(1ULL << IMU_PIN_INT, ESP_EXT1_WAKEUP_ANY_HIGH);
  rtc_gpio_pulldown_en((gpio_num_t)IMU_PIN_INT);
  rtc_gpio_pullup_dis((gpio_num_t)IMU_PIN_INT);

  esp_deep_sleep_start();
}
