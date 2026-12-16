// SD video kaydı (MJPEG AVI) + eşzamanlı MPU6050 CSV logu
//   /DCIM/VID_xxxxx.AVI  ve  /DCIM/VID_xxxxx.CSV  (timestamp_ms,gx,gy,gz,ax,ay,az)
//   timestamp_ms = kayıt başlangıcından itibaren ms (videonun t=0 anı ile aynı)
#pragma once

bool video_start();
void video_stop();          // tekrar çağrılabilir; AVI index + header'ı yazar
bool video_active();
bool video_auto_stopped();  // limit/SD hatası nedeniyle kendiliğinden durduysa true (video_stop() bekliyor)
