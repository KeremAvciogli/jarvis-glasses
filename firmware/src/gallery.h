// Wi-Fi Galeri: yalnızca 0x13 ile geçici açılır (SoftAP "Kerem_Meta_Gallery", http://192.168.4.1),
// 0x14 veya boşta zaman aşımıyla kapanır. Tüm dosyalar /DCIM altındadır.
//   GET    /api/files          -> [{"name":"IMG_00001.JPG","size":123456}, ...]   (JPG, AVI, CSV)
//   GET    /download?file=<AD> -> dosya içeriği (image/jpeg, video/x-msvideo, text/csv)
//   DELETE /delete?file=<AD>   -> {"deleted":"<AD>"}  (.AVI silinirse eşi .CSV de silinir)
//   GET    /                   -> tarayıcı için basit HTML liste
// iOS GalleryView.swift'in kullandığı takma adlar (aynı işleyiciler):
//   GET    /list               = /api/files
//   GET    /file?name=<AD>     = /download?file=<AD>
#pragma once

bool gallery_start();
void gallery_stop();
bool gallery_active();
void gallery_loop();  // loop()'tan
