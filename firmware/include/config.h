// Ayarlanabilir sabitler (pinler için pin_config.h)
#pragma once
#include <Arduino.h>

#define LOGF(fmt, ...) Serial.printf("[%7lu] " fmt "\n", (unsigned long)millis(), ##__VA_ARGS__)

// --- Güç ---
#define INACTIVITY_SLEEP_MS     (5UL * 60UL * 1000UL)  // bu süre hareketsiz -> deep sleep
#define IMU_MOTION_POLL_MS      250

// --- Buton ---
#define BUTTON_DEBOUNCE_MS      30
#define BUTTON_LONG_PRESS_MS    1500

// --- MPU6050 ---
#define IMU_MOTION_THRESHOLD    8     // MOT_THR (~2 mg/LSB)
#define IMU_MOTION_DURATION     1     // MOT_DUR
#define IMU_ACCEL_HPF           0x04  // hareket algılama DHPF: 0.63 Hz (yavaş kafa hareketini de yakalar)
#define IMU_LOG_HZ              50    // video sırasında CSV örnekleme hızı

// --- Kamera (OV3660) ---
#define CAM_XCLK_HZ             20000000
#define CAM_WARMUP_FRAMES       3     // AE/AWB oturması için atılan kareler
#define CAM_VFLIP               1     // gözlük gövdesindeki montaja göre ayarla
#define CAM_HMIRROR             0
#define PHOTO_FRAMESIZE         FRAMESIZE_QXGA  // 2048x1536 (OV3660 tam çözünürlük)
#define PHOTO_JPEG_QUALITY      10
#define AI_FRAMESIZE            FRAMESIZE_SVGA  // 800x600
#define AI_JPEG_QUALITY         12              // başlangıç (düşük = daha kaliteli)
#define AI_JPEG_MAX_BYTES       (60 * 1024)     // hedef 40-60KB; aşarsa kalite düşürülür
#define AI_JPEG_QUALITY_STEP    4
#define AI_JPEG_QUALITY_LIMIT   40

// --- Video (MJPEG AVI + IMU CSV) ---
#define VIDEO_FRAMESIZE         FRAMESIZE_HD    // 1280x720
#define VIDEO_JPEG_QUALITY      14
#define VIDEO_FPS               15
#define VIDEO_MAX_FRAMES        27000                         // 30 dk @ 15 fps
#define VIDEO_MAX_BYTES         (1800UL * 1024UL * 1024UL)    // AVI 1.0 için 2GB altında kal

// --- SD ---
#define DCIM_DIR                "/DCIM"

// --- Mikrofon / wake-word ---
#define MIC_SAMPLE_RATE         16000
#define MIC_SAMPLE_SHIFT        14    // 32-bit I2S -> int16 (INMP441 24-bit, ~4x kazanç)
#define WAKE_REFRACTORY_MS      2000  // art arda tetiklemeyi engelle

// --- Wi-Fi galeri (yalnızca 0x13 ile açılır) ---
#define GALLERY_AP_SSID         "Kerem_Meta_Gallery"
#define GALLERY_AP_IP           192, 168, 4, 1     // iOS SettingsStore varsayılanı: http://192.168.4.1
#define GALLERY_AP_PASS         "jarvis-gallery"   // WPA2, >= 8 karakter - kendi şifrenle değiştir
#define GALLERY_IDLE_TIMEOUT_MS (10UL * 60UL * 1000UL)  // istek gelmezse otomatik kapan
