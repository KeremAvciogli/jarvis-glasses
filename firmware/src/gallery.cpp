#include "gallery.h"

#include <SD_MMC.h>
#include <WebServer.h>
#include <WiFi.h>

#include "config.h"
#include "storage.h"

namespace {

WebServer* s_srv = nullptr;  // yalnızca galeri açıkken bellekte
uint32_t s_lastHit = 0;

bool ends_with_ci(const String& n, const char* ext) {
  String l = n;
  l.toLowerCase();
  return l.endsWith(ext);
}

bool safe_name(const String& n) {
  return n.length() > 0 && n.indexOf('/') < 0 && n.indexOf('\\') < 0 && n.indexOf('"') < 0 &&
         n.indexOf("..") < 0;
}

const char* mime_for(const String& n) {
  if (ends_with_ci(n, ".jpg")) return "image/jpeg";
  if (ends_with_ci(n, ".avi")) return "video/x-msvideo";
  if (ends_with_ci(n, ".csv")) return "text/csv";
  return "application/octet-stream";
}

String dcim_path(const String& n) { return String(DCIM_DIR) + "/" + n; }

template <typename F>
void for_each_file(F cb) {
  File dir = SD_MMC.open(DCIM_DIR);
  if (!dir || !dir.isDirectory()) return;
  for (File f = dir.openNextFile(); f; f = dir.openNextFile()) {
    const String name = f.name();
    if (!f.isDirectory() && safe_name(name)) cb(name, f.size());
    f.close();
  }
}

void begin_chunked(const char* type) {  // dosya sayısından bağımsız RAM
  s_srv->setContentLength(CONTENT_LENGTH_UNKNOWN);
  s_srv->send(200, type, "");
}

// GET /api/files  (takma ad: /list)
void handle_files() {
  s_lastHit = millis();
  begin_chunked("application/json");
  s_srv->sendContent("[");
  bool first = true;
  for_each_file([&](const String& name, size_t size) {
    String e = first ? "{\"name\":\"" : ",{\"name\":\"";
    e += name;
    e += "\",\"size\":";
    e += String((unsigned long)size);
    e += '}';
    s_srv->sendContent(e);
    first = false;
  });
  s_srv->sendContent("]");
  s_srv->sendContent("");
}

void handle_index() {
  s_lastHit = millis();
  begin_chunked("text/html");
  s_srv->sendContent(
      "<!doctype html><meta name=viewport content='width=device-width'>"
      "<title>Jarvis Galeri</title><h3>Jarvis Galeri</h3><ul>");
  for_each_file([](const String& name, size_t size) {
    String e = "<li><a href=\"/download?file=";
    e += name;
    e += "\">";
    e += name;
    e += "</a> ";
    e += String((unsigned long)(size / 1024));
    e += " KB</li>";
    s_srv->sendContent(e);
  });
  s_srv->sendContent("</ul>");
  s_srv->sendContent("");
}

// GET /download?file=<AD>  (takma ad: /file?name=<AD>)
void handle_download() {
  s_lastHit = millis();
  const String name = s_srv->hasArg("file") ? s_srv->arg("file") : s_srv->arg("name");
  if (!safe_name(name)) {
    s_srv->send(400, "text/plain", "bad name");
    return;
  }
  File f = SD_MMC.open(dcim_path(name));
  if (!f || f.isDirectory()) {
    s_srv->send(404, "text/plain", "not found");
    return;
  }
  s_srv->streamFile(f, mime_for(name));
  f.close();
}

// DELETE /delete?file=<AD>
void handle_delete() {
  s_lastHit = millis();
  const String name = s_srv->arg("file");
  if (!safe_name(name)) {
    s_srv->send(400, "text/plain", "bad name");
    return;
  }
  if (!SD_MMC.remove(dcim_path(name))) {
    s_srv->send(404, "text/plain", "not found");
    return;
  }
  if (ends_with_ci(name, ".avi")) SD_MMC.remove(dcim_path(name.substring(0, name.length() - 4) + ".CSV"));
  String body = "{\"deleted\":\"";
  body += name;
  body += "\"}";
  s_srv->send(200, "application/json", body);
  LOGF("GALERI: silindi %s", name.c_str());
}

}  // namespace

bool gallery_start() {
  if (s_srv) return true;
  if (!sd_ensure()) return false;

  WiFi.persistent(false);  // NVS'ye Wi-Fi ayarı yazma
  WiFi.mode(WIFI_AP);
  const IPAddress ip(GALLERY_AP_IP);
  if (!WiFi.softAP(GALLERY_AP_SSID, GALLERY_AP_PASS) || !WiFi.softAPConfig(ip, ip, IPAddress(255, 255, 255, 0))) {
    WiFi.mode(WIFI_OFF);
    LOGF("GALERI: AP acilamadi");
    return false;
  }
  s_srv = new WebServer(80);
  s_srv->on("/", HTTP_GET, handle_index);
  s_srv->on("/api/files", HTTP_GET, handle_files);
  s_srv->on("/download", HTTP_GET, handle_download);
  s_srv->on("/delete", HTTP_DELETE, handle_delete);
  s_srv->on("/list", HTTP_GET, handle_files);     // iOS GalleryView
  s_srv->on("/file", HTTP_GET, handle_download);  // iOS GalleryView
  s_srv->begin();
  s_lastHit = millis();
  LOGF("GALERI: acik  SSID=%s  http://%s/", GALLERY_AP_SSID, WiFi.softAPIP().toString().c_str());
  return true;
}

void gallery_stop() {
  if (!s_srv) return;
  s_srv->stop();
  delete s_srv;
  s_srv = nullptr;
  WiFi.softAPdisconnect(true);
  WiFi.mode(WIFI_OFF);  // radyo tamamen kapalı, yalnızca BLE kalır
  LOGF("GALERI: kapandi, Wi-Fi OFF");
}

bool gallery_active() { return s_srv != nullptr; }

void gallery_loop() {
  if (!s_srv) return;
  s_srv->handleClient();
  if (millis() - s_lastHit > GALLERY_IDLE_TIMEOUT_MS) {
    LOGF("GALERI: bosta zaman asimi");
    gallery_stop();
  }
}
