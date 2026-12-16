#include "imu.h"

#include <Wire.h>

#include "config.h"
#include "pin_config.h"

namespace {

enum Reg : uint8_t {
  SMPLRT_DIV = 0x19,
  CONFIG = 0x1A,
  GYRO_CONFIG = 0x1B,
  ACCEL_CONFIG = 0x1C,
  MOT_THR = 0x1F,
  MOT_DUR = 0x20,
  INT_PIN_CFG = 0x37,
  INT_ENABLE = 0x38,
  INT_STATUS = 0x3A,
  ACCEL_XOUT_H = 0x3B,
  PWR_MGMT_1 = 0x6B,
  PWR_MGMT_2 = 0x6C,
  WHO_AM_I = 0x75,
};

constexpr uint8_t INT_MOT_BIT = 0x40;
constexpr float GYRO_LSB_PER_DPS = 65.5f;  // ±500 dps
constexpr float ACCEL_LSB_PER_G = 8192.f;  // ±4 g

bool s_ok = false;
SemaphoreHandle_t s_lock = nullptr;  // video IMU logu ile ana döngü aynı anda erişebilir

bool wr(uint8_t reg, uint8_t val) {
  Wire.beginTransmission(IMU_I2C_ADDR);
  Wire.write(reg);
  Wire.write(val);
  return Wire.endTransmission() == 0;
}

bool rd(uint8_t reg, uint8_t* buf, size_t n) {
  Wire.beginTransmission(IMU_I2C_ADDR);
  Wire.write(reg);
  if (Wire.endTransmission(false) != 0) return false;
  if (Wire.requestFrom((uint16_t)IMU_I2C_ADDR, n, true) != n) return false;
  for (size_t i = 0; i < n; ++i) buf[i] = Wire.read();
  return true;
}

struct Lock {
  Lock() { xSemaphoreTake(s_lock, portMAX_DELAY); }
  ~Lock() { xSemaphoreGive(s_lock); }
};

}  // namespace

bool imu_begin() {
  if (!s_lock) s_lock = xSemaphoreCreateMutex();
  Wire.begin(IMU_PIN_SDA, IMU_PIN_SCL, 400000U);
  Lock l;

  uint8_t who = 0;
  if (!rd(WHO_AM_I, &who, 1)) {
    LOGF("IMU yanit vermiyor");
    return s_ok = false;
  }
  if (who != 0x68) LOGF("IMU WHO_AM_I=0x%02x (klon olabilir, devam)", who);

  wr(PWR_MGMT_1, 0x80);  // reset
  delay(100);
  wr(PWR_MGMT_1, 0x01);  // uyan, PLL (gyro X) saat
  wr(PWR_MGMT_2, 0x00);
  wr(CONFIG, 0x03);       // DLPF 44 Hz
  wr(SMPLRT_DIV, 0x04);   // 1 kHz / 5 = 200 Hz
  wr(GYRO_CONFIG, 0x08);  // ±500 dps
  wr(ACCEL_CONFIG, 0x08 | IMU_ACCEL_HPF);  // ±4 g + hareket algılama yüksek geçiren filtresi
  wr(MOT_THR, IMU_MOTION_THRESHOLD);
  wr(MOT_DUR, IMU_MOTION_DURATION);
  wr(INT_PIN_CFG, 0x20);  // aktif HIGH, push-pull, INT_STATUS okunana kadar latch
  wr(INT_ENABLE, INT_MOT_BIT);
  uint8_t st;
  rd(INT_STATUS, &st, 1);
  return s_ok = true;
}

bool imu_read(ImuSample& out) {
  if (!s_ok) return false;
  uint8_t b[14];
  {
    Lock l;
    if (!rd(ACCEL_XOUT_H, b, sizeof(b))) return false;
  }
  auto v = [&](int i) { return (int16_t)((b[i] << 8) | b[i + 1]); };
  out.ax = v(0) / ACCEL_LSB_PER_G;
  out.ay = v(2) / ACCEL_LSB_PER_G;
  out.az = v(4) / ACCEL_LSB_PER_G;
  out.gx = v(8) / GYRO_LSB_PER_DPS;  // b[6..7] sıcaklık
  out.gy = v(10) / GYRO_LSB_PER_DPS;
  out.gz = v(12) / GYRO_LSB_PER_DPS;
  return true;
}

bool imu_motion_pending() {
  if (!s_ok) return false;
  Lock l;
  uint8_t st = 0;
  return rd(INT_STATUS, &st, 1) && (st & INT_MOT_BIT);
}

void imu_prepare_sleep() {
  if (!s_ok) return;
  Lock l;
  uint8_t st;
  rd(INT_STATUS, &st, 1);       // latch'i temizle -> INT LOW, ext1 hemen tetiklenmesin
  wr(PWR_MGMT_2, 0x40 | 0x07);  // LP_WAKE_CTRL=5 Hz, gyro X/Y/Z standby
  wr(PWR_MGMT_1, 0x20 | 0x08);  // CYCLE=1, TEMP_DIS=1, dahili 8 MHz osilatör
}
