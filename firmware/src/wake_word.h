// "Hey Jarvis" yerel wake-word katmanı
// INMP441 (I2S, 16 kHz, mono) sürekli dinlenir; PCM kareleri takılabilir bir modele verilir.
// Ses BLE'den GÖNDERİLMEZ: algılamada yalnızca 0x01 olayı tetiklenir.
#pragma once
#include <stddef.h>
#include <stdint.h>

// FAZ 2: microWakeWord (TFLite Micro) veya Edge Impulse modeli bu arayüzü uygulayacak.
class WakeWordModel {
 public:
  virtual ~WakeWordModel() = default;
  virtual bool begin(uint32_t sampleRate) = 0;     // model/tensor arena hazırlığı (PSRAM)
  virtual size_t frameSamples() const = 0;         // process() başına örnek sayısı (ör. 160 = 10 ms)
  virtual bool process(const int16_t* pcm, size_t n) = 0;  // true -> wake word algılandı
};

// Faz 1 yer tutucu: hiçbir zaman tetiklemez. Test için seri 'w' veya BOOT butonu kullan.
class PlaceholderWakeWordModel : public WakeWordModel {
 public:
  bool begin(uint32_t) override { return true; }
  size_t frameSamples() const override { return 160; }  // microWakeWord 10 ms adımı ile uyumlu
  bool process(const int16_t*, size_t) override { return false; }  // FAZ 2: inference buraya
};

using WakeDetectedFn = void (*)();  // mikrofon task'ından çağrılır

bool wake_word_begin(WakeWordModel* model, WakeDetectedFn onDetected);
void wake_word_trigger_test();       // algılamayı simüle et (0x01 yolunu uçtan uca test eder)
void wake_word_poll_test_inputs();   // loop()'tan: BOOT (GPIO0) -> test tetiği (seri 'w' selftest.cpp'de)

struct MicLevel {
  float rms;        // son karenin RMS'i (int16 ölçeği)
  int16_t peak;     // son karenin mutlak tepe değeri
  uint32_t frames;  // okunan toplam kare (I2S akıyor mu?)
};
MicLevel wake_word_mic_level();      // self-test için; mikrofon task'ı ile paylaşılan anlık değer
