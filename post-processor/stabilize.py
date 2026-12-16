#!/usr/bin/env python3
"""Jarvis Glasses - gyro tabanlı video sabitleyici.

Girdi : firmware/src/video_rec.cpp çıktısı
        VID_xxxxx.AVI  MJPEG, AVI 1.0 (+idx1). Güç kesilip sonlandırılmamış dosyalar da okunur.
        VID_xxxxx.CSV  50 Hz  timestamp_ms,gx,gy,gz,ax,ay,az   (gyro deg/s, ivme g, t=0 kayıt başı)
Çıktı : stabilize .mp4 (mp4v)

Yöntem:
  1. Gyro (kamera eksenlerine eşlenmiş) yamuk kuralıyla entegre edilir -> ham yönelim  θ(t)
  2. Sıfır fazlı Gauss alçak geçiren filtre -> amaçlanan (yumuşak) kafa hareketi  θs(t)
  3. Kare başına saf dönme düzeltmesi:  H = K · R(θ - θs) · K⁻¹
  4. Dinamik kırpma: siyah kenar bırakmayan en küçük zoom kare başına bulunur, kayan-maksimum +
     Gauss ile yumuşatılır (sonuç her karede gerekenden >= kalır -> kenar asla siyah olmaz).
     Gereken zoom --max-zoom'u aşarsa o karenin düzeltmesi sınıra kadar zayıflatılır.

Kullanım:
  python stabilize.py VID_00012.AVI                  # VID_00012.CSV otomatik bulunur
  python stabilize.py VID_00012.AVI -o out.mp4 --hfov 62 --cutoff 0.8 --max-zoom 1.3 --axes x,y,z
"""
from __future__ import annotations

import argparse
import math
import os
import struct
import sys
from dataclasses import dataclass, field

import cv2
import numpy as np

# --------------------------------------------------------------------------------------------
# AVI (MJPEG) okuyucu - video_rec.cpp düzeni: RIFF/hdrl/avih/strl + LIST movi ('00dc' kareler) + idx1
# --------------------------------------------------------------------------------------------


@dataclass
class AviInfo:
    path: str
    width: int = 0
    height: int = 0
    us_per_frame: int = 0
    header_frames: int = 0                     # avih.dwTotalFrames (0 = sonlandırılmamış kayıt)
    frames: list = field(default_factory=list)  # [(dosya_ofseti, boyut), ...]

    def frame_times_ms(self) -> np.ndarray:
        """Kare zaman damgaları (kayıt başlangıcına göre ms).

        Firmware sonlandırırken usPerFrame = (t_son_kare - t0) / N yazar; bu yüzden kare k ≈ k·süre/(N-1).
        Sonlandırılmamış dosyada usPerFrame nominal (1e6 / VIDEO_FPS) olur -> k·usPerFrame.
        """
        n = len(self.frames)
        if n > 1 and self.header_frames == n:
            duration = self.us_per_frame * n / 1000.0
            return np.arange(n) * duration / (n - 1)
        return np.arange(n) * self.us_per_frame / 1000.0


def read_avi(path: str) -> AviInfo:
    info = AviInfo(path)
    file_size = os.path.getsize(path)
    with open(path, "rb") as f:
        riff, _, form = struct.unpack("<4sI4s", f.read(12))
        if riff != b"RIFF" or form != b"AVI ":
            raise ValueError(f"{path}: AVI degil")

        def walk(start: int, end: int) -> None:
            pos = start
            while pos + 8 <= end:
                f.seek(pos)
                cid, size = struct.unpack("<4sI", f.read(8))
                if cid == b"LIST":
                    kind = f.read(4)
                    if kind == b"movi" and size <= 4:  # güç kesintisi: movi boyutu hiç yazılmamış
                        size = end - pos - 8
                    if kind in (b"hdrl", b"strl", b"movi"):
                        walk(pos + 12, min(pos + 8 + size, end))
                elif cid == b"avih":
                    a = f.read(56)
                    info.us_per_frame, = struct.unpack_from("<I", a, 0)
                    info.header_frames, = struct.unpack_from("<I", a, 16)
                    info.width, info.height = struct.unpack_from("<II", a, 32)
                elif cid[2:] in (b"dc", b"db") and cid[:2].isdigit():
                    if pos + 8 + size > end:
                        break  # yarım kalmış son kare
                    info.frames.append((pos + 8, size))
                pos += 8 + size + (size & 1)

        walk(12, file_size)
    if not info.frames:
        raise ValueError(f"{path}: video karesi yok")
    if info.us_per_frame == 0:
        info.us_per_frame = 66666
    return info


def decode_frame(f, offset: int, size: int):
    f.seek(offset)
    return cv2.imdecode(np.frombuffer(f.read(size), np.uint8), cv2.IMREAD_COLOR)


# --------------------------------------------------------------------------------------------
# IMU CSV
# --------------------------------------------------------------------------------------------


def read_imu_csv(path: str):
    """-> (t_ms[N], gyro_dps[N,3], accel_g[N,3]); bozuk/yarım satırlar atlanır."""
    rows = []
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            parts = line.strip().split(",")
            if len(parts) != 7:
                continue
            try:
                rows.append([float(p) for p in parts])
            except ValueError:
                continue  # başlık satırı
    if len(rows) < 2:
        raise ValueError(f"{path}: yeterli IMU ornegi yok")
    a = np.asarray(rows)
    a = a[np.argsort(a[:, 0], kind="stable")]
    return a[:, 0], a[:, 1:4], a[:, 4:7]


def parse_axes(spec: str) -> np.ndarray:
    """'x,y,z' / '-y,x,z' -> 3x3 matris: kamera(pitch, yaw, roll) = M @ imu(gx, gy, gz)."""
    m = np.zeros((3, 3))
    tokens = [t.strip().lower() for t in spec.split(",")]
    if len(tokens) != 3:
        raise ValueError("--axes uc eleman olmali, or. x,y,z")
    for row, tok in enumerate(tokens):
        sign = -1.0 if tok.startswith("-") else 1.0
        axis = tok.lstrip("+-")
        if axis not in "xyz" or len(axis) != 1:
            raise ValueError(f"gecersiz eksen: {tok}")
        m[row, "xyz".index(axis)] = sign
    return m


# --------------------------------------------------------------------------------------------
# Sinyal işleme
# --------------------------------------------------------------------------------------------


def integrate_gyro(t_s: np.ndarray, rate_rad: np.ndarray) -> np.ndarray:
    """Yamuk kuralı; θ(0) = 0."""
    dt = np.diff(t_s)[:, None]
    steps = 0.5 * (rate_rad[1:] + rate_rad[:-1]) * dt
    return np.vstack([np.zeros((1, 3)), np.cumsum(steps, axis=0)])


def gaussian_kernel(sigma: float) -> np.ndarray:
    r = max(1, int(math.ceil(3 * sigma)))
    k = np.exp(-0.5 * (np.arange(-r, r + 1) / sigma) ** 2)
    return k / k.sum()


def smooth(x: np.ndarray, sigma: float, odd_reflect: bool = True) -> np.ndarray:
    """Sıfır fazlı Gauss; uçlarda tek-yansıtma doğrusal hareketi (pan) bükmez."""
    if sigma <= 0:
        return x.copy()
    k = gaussian_kernel(sigma)
    r = len(k) // 2
    x2 = x.reshape(len(x), -1)
    if odd_reflect and len(x) > 1:
        r_eff = min(r, len(x) - 1)
        p = np.pad(x2, ((r_eff, r_eff), (0, 0)), mode="reflect", reflect_type="odd")
        p = np.pad(p, ((r - r_eff, r - r_eff), (0, 0)), mode="edge")
    else:
        p = np.pad(x2, ((r, r), (0, 0)), mode="edge")
    out = np.column_stack([np.convolve(p[:, i], k, mode="valid") for i in range(x2.shape[1])])
    return out.reshape(x.shape)


def lowpass_orientation(t_s: np.ndarray, theta: np.ndarray, cutoff_hz: float):
    """Düzgün ızgaraya örnekle -> Gauss (-3 dB = cutoff_hz) -> (ızgara_t, θ_yumuşak)."""
    fs = 1.0 / float(np.median(np.diff(t_s)))
    grid = np.arange(t_s[0], t_s[-1] + 0.5 / fs, 1.0 / fs)
    g = np.column_stack([np.interp(grid, t_s, theta[:, i]) for i in range(3)])
    sigma_samples = (0.1325 / cutoff_hz) * fs  # Gauss: |H(fc)| = 1/sqrt(2)  <=>  σ_t = 0.1325 / fc
    return grid, smooth(g, sigma_samples)


# --------------------------------------------------------------------------------------------
# Geometri
# --------------------------------------------------------------------------------------------


def camera_matrix(w: int, h: int, hfov_deg: float) -> np.ndarray:
    f = (w / 2.0) / math.tan(math.radians(hfov_deg) / 2.0)
    return np.array([[f, 0, w / 2.0], [0, f, h / 2.0], [0, 0, 1.0]])


def rotation_homography(K: np.ndarray, rvec: np.ndarray) -> np.ndarray:
    R, _ = cv2.Rodrigues(np.asarray(rvec, dtype=np.float64).reshape(3, 1))
    return K @ R @ np.linalg.inv(K)


def zoom_matrix(z: float, w: int, h: int) -> np.ndarray:
    cx, cy = w / 2.0, h / 2.0
    return np.array([[z, 0, cx * (1 - z)], [0, z, cy * (1 - z)], [0, 0, 1.0]])


def covers(H: np.ndarray, z: float, w: int, h: int) -> bool:
    """Çıkış dikdörtgeninin 4 köşesi (zoom z) kaynağa geri eşlenince kaynak içinde mi? (dışbükeylik yeterli)"""
    c = np.array([w / 2.0, h / 2.0])
    corners = np.array([[0, 0], [w - 1, 0], [w - 1, h - 1], [0, h - 1]], float)
    pts = c + (corners - c) / z
    p = np.linalg.inv(H) @ np.vstack([pts.T, np.ones(4)])
    if np.any(p[2] <= 0):
        return False
    x, y = p[0] / p[2], p[1] / p[2]
    eps = 1e-6
    return bool(np.all((x >= -eps) & (x <= w - 1 + eps) & (y >= -eps) & (y <= h - 1 + eps)))


def required_zoom(H: np.ndarray, w: int, h: int, zmax: float) -> float:
    if covers(H, 1.0, w, h):
        return 1.0
    lo, hi = 1.0, zmax
    for _ in range(30):
        mid = 0.5 * (lo + hi)
        lo, hi = (lo, mid) if covers(H, mid, w, h) else (mid, hi)
    return hi


def sliding_max(x: np.ndarray, r: int) -> np.ndarray:
    p = np.pad(x, r, mode="edge")
    return np.array([p[i:i + 2 * r + 1].max() for i in range(len(x))])


# --------------------------------------------------------------------------------------------
# Ana iş akışı
# --------------------------------------------------------------------------------------------


@dataclass
class Params:
    hfov_deg: float = 62.0       # OV3660 lensine göre ayarla
    cutoff_hz: float = 0.8       # bunun altı "amaçlanan" kafa hareketi, üstü titreme
    max_zoom: float = 1.3
    zoom_smooth_s: float = 0.5
    axes: str = "x,y,z"          # kamera (pitch, yaw, roll) <- IMU eksenleri
    time_offset_ms: float = 0.0  # IMU zamanına eklenir (senkron ince ayarı)


def compute_transforms(info: AviInfo, t_ms, gyro_dps, p: Params):
    """Kare başına nihai warp matrisleri + istatistikler (piksel okumadan)."""
    w, h = info.width, info.height
    K = camera_matrix(w, h, p.hfov_deg)
    rate = (parse_axes(p.axes) @ np.radians(gyro_dps).T).T
    t_s = (t_ms + p.time_offset_ms) / 1000.0
    theta = integrate_gyro(t_s, rate)
    grid, theta_s = lowpass_orientation(t_s, theta, p.cutoff_hz)

    ft = info.frame_times_ms() / 1000.0
    raw = np.column_stack([np.interp(ft, t_s, theta[:, i]) for i in range(3)])
    smo = np.column_stack([np.interp(ft, grid, theta_s[:, i]) for i in range(3)])
    corr = raw - smo

    Hs, zreq, limited = [], np.ones(len(ft)), 0
    for i, rv in enumerate(corr):
        H = rotation_homography(K, rv)
        if not covers(H, p.max_zoom, w, h):  # düzeltme sınırı: zoom'a sığana kadar zayıflat
            lo, hi = 0.0, 1.0
            for _ in range(20):
                mid = 0.5 * (lo + hi)
                lo, hi = (mid, hi) if covers(rotation_homography(K, rv * mid), p.max_zoom, w, h) else (lo, mid)
            H = rotation_homography(K, rv * lo)
            corr[i] = rv * lo
            limited += 1
        Hs.append(H)
        zreq[i] = required_zoom(H, w, h, p.max_zoom)

    fps = 1000.0 / float(np.median(np.diff(info.frame_times_ms()))) if len(ft) > 1 else 15.0
    sig = max(p.zoom_smooth_s * fps, 1e-3)
    r = len(gaussian_kernel(sig)) // 2
    z = smooth(sliding_max(zreq, r), sig, odd_reflect=False)  # her karede z >= zreq (bkz. modül notu)
    z = np.minimum(np.maximum(z, zreq), p.max_zoom)

    mats = [zoom_matrix(zi, w, h) @ H for zi, H in zip(z, Hs)]
    stats = {
        "frames": len(ft), "fps": fps, "imu_samples": len(t_ms),
        "corr_rms_deg": float(np.degrees(np.sqrt((corr ** 2).sum(axis=1).mean()))),
        "zoom_mean": float(z.mean()), "zoom_max": float(z.max()), "limited_frames": limited,
    }
    return mats, stats


def stabilize(avi_path: str, csv_path: str, out_path: str, p: Params | None = None) -> dict:
    p = p or Params()
    info = read_avi(avi_path)
    t_ms, gyro, _ = read_imu_csv(csv_path)
    mats, stats = compute_transforms(info, t_ms, gyro, p)

    w, h = info.width, info.height
    writer = cv2.VideoWriter(out_path, cv2.VideoWriter_fourcc(*"mp4v"), stats["fps"], (w, h))
    if not writer.isOpened():
        raise RuntimeError(f"{out_path}: mp4 yazici acilamadi")
    last, bad = None, 0
    with open(avi_path, "rb") as f:
        for (off, size), M in zip(info.frames, mats):
            img = decode_frame(f, off, size)
            if img is None or img.shape[1] != w or img.shape[0] != h:
                bad += 1
                img = last if last is not None else np.zeros((h, w, 3), np.uint8)
            last = img
            writer.write(cv2.warpPerspective(img, M, (w, h), flags=cv2.INTER_LINEAR,
                                             borderMode=cv2.BORDER_CONSTANT))
    writer.release()
    stats["bad_frames"] = bad
    stats["size"] = f"{w}x{h}"
    return stats


def find_csv(avi_path: str) -> str:
    stem = os.path.splitext(avi_path)[0]
    for ext in (".CSV", ".csv"):
        if os.path.exists(stem + ext):
            return stem + ext
    raise FileNotFoundError(f"{stem}.CSV bulunamadi (--csv ile ver)")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Jarvis Glasses gyro video sabitleyici (AVI+CSV -> MP4)")
    ap.add_argument("avi")
    ap.add_argument("--csv", help="IMU CSV (varsayilan: AVI ile ayni ad)")
    ap.add_argument("-o", "--output", help="cikti .mp4 (varsayilan: <ad>_stab.mp4)")
    d = Params()
    ap.add_argument("--hfov", type=float, default=d.hfov_deg, help="yatay gorus acisi, derece")
    ap.add_argument("--cutoff", type=float, default=d.cutoff_hz, help="alcak gecirgen kesim frekansi, Hz")
    ap.add_argument("--max-zoom", type=float, default=d.max_zoom)
    ap.add_argument("--axes", default=d.axes, help="kamera pitch,yaw,roll <- IMU eksenleri, or. -y,x,z")
    ap.add_argument("--time-offset-ms", type=float, default=d.time_offset_ms)
    a = ap.parse_args(argv)

    out = a.output or os.path.splitext(a.avi)[0] + "_stab.mp4"
    stats = stabilize(a.avi, a.csv or find_csv(a.avi), out,
                      Params(a.hfov, a.cutoff, a.max_zoom, d.zoom_smooth_s, a.axes, a.time_offset_ms))
    print(f"{out}: " + ", ".join(f"{k}={v:.3f}" if isinstance(v, float) else f"{k}={v}" for k, v in stats.items()))
    return 0


if __name__ == "__main__":
    sys.exit(main())
