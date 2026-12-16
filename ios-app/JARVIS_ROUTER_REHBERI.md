# `Jarvis_Router` iOS Kestirme Kurulum Rehberi (0 TL / API'siz)

`KeremMeta` uygulaması hiçbir ücretli API anahtarına ihtiyaç duymadan çalışır. Gözlükten veya sanal test butonlarından gelen tüm sesli/görsel komutları tek bir JSON metni olarak iPhone'daki **`Jarvis_Router`** kestirmesine gönderir.

---

## 1. Kestirmeyi Oluşturma

1. iPhone'da **Kestirmeler (Shortcuts)** uygulamasını açın.
2. Sağ üstteki **`+`** simgesine dokunun.
3. Kestirmenin adını tam olarak **`Jarvis_Router`** yapın (büyük/küçük harf ve alt çizgi birebir olmalı).

---

## 2. Gelen JSON Verisini Okuma

KeremMeta, kestirmeyi şu adresle tetikler:
`shortcuts://run-shortcut?name=Jarvis_Router&input=text&text=<JSON>`

Kestirmenin en başına şu iki adımı ekleyin:

1. **Sözlük Al (Get Dictionary from Input)**
   - Giriş olarak `Kestirme Girişi` (`Shortcut Input`) seçili olsun.
2. İsteğe bağlı kolaylık için şu değerleri değişken olarak alın (**Sözlük Değeri Al / Get Dictionary Value**):
   - `action` -> `işlem`
   - `provider` -> `yapay_zeka`
   - `query` -> `soru`
   - `contact` -> `kişi`
   - `message` -> `mesaj`
   - `has_image` -> `gorsel_var`

Örnek gelen JSON:

```json
{
  "version": 1,
  "action": "ai_vision",
  "target_app": "gemini",
  "provider": "gemini",
  "query": "Önümdeki metni oku",
  "contact": null,
  "message": null,
  "raw_command": "Gemini ile önümdeki metni oku",
  "has_image": true,
  "timestamp": "2026-12-16T09:30:00Z"
}
```

---

## 3. `action` Değerine Göre Dallanma (`Eğer / If`)

### A) Metin AI Sorgusu (`action` == `ai_query`)
- `Eğer` `provider` == `chatgpt`:
  - **ChatGPT -> Ask ChatGPT** aksiyonunu ekleyin, metin olarak `query` verin.
  - Dönen metni **Metni Seslendir (Speak Text)** ile Türkçe (`tr-TR`) okutun.
- `Değilse Eğer` `provider` == `claude`:
  - **Claude** uygulama aksiyonunu (veya `query` metnini panoya kopyalayıp **Uygulamayı Aç -> Claude**) çalıştırın.
- `Değilse` (`gemini`):
  - **Google / Gemini** uygulama aksiyonunu (veya `query` metnini panoya kopyalayıp **Uygulamayı Aç -> Gemini**) çalıştırın.

### B) Görsel AI Sorgusu (`action` == `ai_vision`)
KeremMeta, `ai_vision` göndermeden hemen önce gözlüğün çektiği (veya Sanal Modda üretilen) JPEG kareyi **iPhone Panosuna (Clipboard)** kopyalar ve `has_image: true` gönderir.
1. **Panodan Al (Get Clipboard)** aksiyonu ile görüntüyü alın.
2. `provider` değerine göre:
   - `chatgpt` -> **ChatGPT** aksiyonuna panodaki görseli + `query` metnini verin, cevabı **Metni Seslendir** ile okuyun.
   - `gemini` / `claude` -> İlgili uygulamanın Kestirme aksiyonuna görsel + `query` verin (uygulama doğrudan görsel parametresi sunmuyorsa görsel zaten panoda olduğu için **Uygulamayı Aç** ile uygulamayı öne getirip tek dokunuşla yapıştırabilirsiniz).

### C) Telefon ve Uygulama Aksiyonları
- `action` == `whatsapp`:
  - **WhatsApp -> Mesaj Gönder** (Alıcı: `contact`, Metin: `message`).
- `action` == `phone_call`:
  - **Kişileri Bul (Find Contacts)** (`contact` adına göre) -> **Ara (Call)**.
- `action` == `alarm`:
  - **Alarm Ekle (Add Alarm)** veya **Sayaç Başlat (Start Timer)**.
- `action` == `notes`:
  - **Not Oluştur (Create Note)** (İçerik: `query`).
- `action` == `smart_home`:
  - **Ev Aksesuarını Kontrol Et (Control Home)** (ör. ışıkları aç/kapa).
- `action` == `spotify` / `maps`:
  - KeremMeta bu ikisini doğrudan URL Scheme (`spotify:`, `maps:`, `comgooglemaps:`) ile açar; uygulama yüklü değilse yedek olarak `Jarvis_Router`'a düşer.

---

## 4. Hızlı Test (Donanım Olmadan)

1. KeremMeta uygulamasında **Ayarlar -> Jarvis_Router Kestirmesini Test Et** butonuna basın.
2. Kestirmeler uygulaması açılıp `action: "system_shortcut"` içeren test JSON'unu alıyorsa köprü hazırdır.
3. Ardından **Ana Ekran -> Sanal Gözlük Modu (Simülasyon)** anahtarını açın:
   - **Sanal Hey Jarvis (`0x01`)** ile sesli komutunuzun `Jarvis_Router`'a akışını test edin.
   - **Sanal Görsel AI (`0x10`)** ile örnek JPEG'in BLE paketlerinden geçip panoya kopyalanarak `Jarvis_Router`'a ulaştığını doğrulayın.
