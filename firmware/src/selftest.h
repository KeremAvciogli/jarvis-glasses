// Seri port donanım teşhis modu (115200 baud). BLE protokolü ve pin haritası değişmez.
//   t  -> tam self-test: PSRAM, OV3660 kare testi + ASCII önizleme, SD_MMC hız, MPU6050 canlı,
//         INMP441 RMS, GPIO48 LED kapalı durumu
//   f  -> kamera vflip aç/kapa (NVS'ye kalıcı) + ASCII önizleme
//   m  -> kamera hmirror aç/kapa (NVS'ye kalıcı) + ASCII önizleme
//   w  -> "Hey Jarvis" 0x01 test tetiği (WAKE_WORD_TEST_INPUTS=1 iken)
//   h/? -> yardım
#pragma once

void selftest_poll();  // loop()'tan; Serial'ı okuyan tek yer
void selftest_print_help();
