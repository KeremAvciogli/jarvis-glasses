// OV3660 kamera: yalnızca iş anında açılır, iş bitince yazılımsal standby + deinit.
#pragma once
#include "esp_camera.h"

enum class CamMode { PHOTO_FULL, AI_FRAME, VIDEO };

bool cam_begin(CamMode mode);  // sensörü uyandır + moda göre yapılandır + AE/AWB ısınma
void cam_end();                // sensör standby (0x3008) + XCLK/DMA/PSRAM tamponlarını bırak
bool cam_is_on();
bool cam_probe();              // boot'ta: sensörü bul ve hemen standby'a al

// Kamera yönü: NVS'de kalıcı (varsayılan config.h CAM_VFLIP/CAM_HMIRROR), yeniden başlatmadan uygulanır
void cam_load_orientation();   // setup()'ta cam_probe()'dan önce
bool cam_toggle_vflip();       // tersine çevir + kaydet + kamera açıksa anında uygula; yeni değer
bool cam_toggle_hmirror();
bool cam_vflip();
bool cam_hmirror();
