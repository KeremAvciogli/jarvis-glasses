// OV3660 kamera: yalnızca iş anında açılır, iş bitince yazılımsal standby + deinit.
#pragma once
#include "esp_camera.h"

enum class CamMode { PHOTO_FULL, AI_FRAME, VIDEO };

bool cam_begin(CamMode mode);  // sensörü uyandır + moda göre yapılandır + AE/AWB ısınma
void cam_end();                // sensör standby (0x3008) + XCLK/DMA/PSRAM tamponlarını bırak
bool cam_is_on();
bool cam_probe();              // boot'ta: sensörü bul ve hemen standby'a al
