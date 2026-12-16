// Jarvis Glasses - KILITLI pin haritasi (ESP32-S3 N16R8)
// Bu dosyadaki atamalar donanimla birebirdir; degistirmeden once kart semasini kontrol et.
#pragma once

// ---------------------------------------------------------------------------
// OV3660 kamera - standart ESP32-S3-CAM pinout (GPIO 4-13, 15-18)
// PWDN / RESET hatlari bagli degil -> guc tasarrufu yazilimsal standby + deinit ile.
// ---------------------------------------------------------------------------
#define CAM_PIN_PWDN    -1
#define CAM_PIN_RESET   -1
#define CAM_PIN_XCLK    15
#define CAM_PIN_SIOD    4    // SCCB SDA
#define CAM_PIN_SIOC    5    // SCCB SCL
#define CAM_PIN_D7      16   // Y9
#define CAM_PIN_D6      17   // Y8
#define CAM_PIN_D5      18   // Y7
#define CAM_PIN_D4      12   // Y6
#define CAM_PIN_D3      10   // Y5
#define CAM_PIN_D2      8    // Y4
#define CAM_PIN_D1      9    // Y3
#define CAM_PIN_D0      11   // Y2
#define CAM_PIN_VSYNC   6
#define CAM_PIN_HREF    7
#define CAM_PIN_PCLK    13

// ---------------------------------------------------------------------------
// Octal PSRAM: GPIO 35, 36, 37 dahili olarak kullanilir. ASLA pinMode vb. yapma.
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// microSD - SD_MMC 1-bit mod
// ---------------------------------------------------------------------------
#define SD_PIN_CMD      38
#define SD_PIN_CLK      39
#define SD_PIN_D0       40

// ---------------------------------------------------------------------------
// INMP441 I2S MEMS mikrofon (L/R -> GND => sol kanal)
// ---------------------------------------------------------------------------
#define MIC_PIN_SCK     41   // BCLK
#define MIC_PIN_WS      42   // LRCLK
#define MIC_PIN_SD      2    // DATA IN
// #define MIC_PIN_SD   3    // YEDEK: GPIO3 (strapping pini - JTAG secimi, boot'ta dikkat)

// ---------------------------------------------------------------------------
// MPU6050 (I2C + hareket kesmesi / deep-sleep uyandirma)
// GPIO48 KULLANMA (dahili RGB LED).
// ---------------------------------------------------------------------------
#define IMU_PIN_SDA     47
#define IMU_PIN_SCL     21
#define IMU_PIN_INT     14   // RTC GPIO -> ext1 wake (aktif HIGH)
#define IMU_I2C_ADDR    0x68 // AD0 = GND

// ---------------------------------------------------------------------------
// Fiziksel buton (INPUT_PULLUP, aktif LOW) - RTC GPIO -> ext0 wake
// ---------------------------------------------------------------------------
#define BUTTON_PIN      1

// ---------------------------------------------------------------------------
// Dahili WS2812 RGB LED - GIZLI MOD: her zaman KAPALI
// ---------------------------------------------------------------------------
#define RGB_LED_PIN     48

// ---------------------------------------------------------------------------
// Faz 1 test girisi: kart uzerindeki BOOT butonu (GPIO0, strapping).
// Yalnizca WAKE_WORD_TEST_INPUTS=1 iken "Hey Jarvis" (0x01) tetigini simule eder.
// ---------------------------------------------------------------------------
#define WAKE_TEST_BUTTON_PIN 0

// ---------------------------------------------------------------------------
// Pin denetimi (firmware/test/verify_protocol.py otomatik kontrol eder):
// - Çakışma yok; flash (26-32), Octal PSRAM (33-37), USB (19/20), UART0 Serial (43/44) boş.
// - Strapping: GPIO0 (BOOT) yalnızca test girişi - reset anında basılı tutulursa indirme moduna girer.
//   GPIO3 (JTAG kaynak seçimi) yalnızca yorumdaki yedek mikrofon pini; GPIO45/46 kullanılmıyor.
// - GPIO15/16 = XTAL_32K pinleri: harici 32 kHz kristal olmadığı için kamera kullanabilir.
// - GPIO39-42 = harici JTAG pinleri (SD CLK/D0, mic SCK/WS): yalnızca USB-JTAG (19/20) ile debug.
// - GPIO47/48 N16R8'de 3.3V (yalnızca "V" son ekli 1.8V modüllerde 1.8V olur).
// - Uyandırma pinleri GPIO1 ve GPIO14 RTC GPIO (deep sleep ext0/ext1 için şart).
// - SCCB (GPIO4/5, I2C1) ile MPU6050 (GPIO47/21, I2C0) ayrı I2C portlarında.
// ---------------------------------------------------------------------------
