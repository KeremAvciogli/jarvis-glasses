#include "button.h"

#include <Arduino.h>

#include "config.h"
#include "pin_config.h"

namespace {
bool s_stable = HIGH;
bool s_lastRead = HIGH;
bool s_longFired = false;
uint32_t s_changedAt = 0;
uint32_t s_pressedAt = 0;
}  // namespace

void button_begin() {
  pinMode(BUTTON_PIN, INPUT_PULLUP);
  // Butonla uyanıldıysa hâlâ basılı olabilir: bu basışı yok say (foto çekmesin)
  if (digitalRead(BUTTON_PIN) == LOW) {
    s_stable = s_lastRead = LOW;
    s_longFired = true;
  }
}

ButtonEvent button_poll() {
  const uint32_t now = millis();
  const bool r = digitalRead(BUTTON_PIN);
  if (r != s_lastRead) {
    s_lastRead = r;
    s_changedAt = now;
  }
  if (now - s_changedAt >= BUTTON_DEBOUNCE_MS && r != s_stable) {
    s_stable = r;
    if (s_stable == LOW) {
      s_pressedAt = now;
      s_longFired = false;
    } else if (!s_longFired) {
      return ButtonEvent::SHORT;
    }
  }
  if (s_stable == LOW && !s_longFired && now - s_pressedAt >= BUTTON_LONG_PRESS_MS) {
    s_longFired = true;
    return ButtonEvent::LONG;
  }
  return ButtonEvent::NONE;
}
