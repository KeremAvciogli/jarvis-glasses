// GPIO1 fiziksel buton: kısa basış (bırakınca) / uzun basış (1.5 sn'de, basılıyken)
#pragma once

enum class ButtonEvent { NONE, SHORT, LONG };

void button_begin();
ButtonEvent button_poll();  // loop()'ta sık çağır
