// MPU6050 - doğrudan register sürücüsü (I2C, hareket kesmesi GPIO14)
#pragma once

struct ImuSample {
  float gx, gy, gz;  // deg/s (±500 dps)
  float ax, ay, az;  // g     (±4 g)
};

bool imu_begin();                 // reset + aralıklar + latched motion interrupt
bool imu_read(ImuSample& out);    // thread-safe
bool imu_motion_pending();        // INT_STATUS okur (latch'i temizler); son okumadan beri hareket var mı
void imu_prepare_sleep();         // düşük güç döngü modu (yalnızca ivmeölçer, 5 Hz) + hareket kesmesi açık
