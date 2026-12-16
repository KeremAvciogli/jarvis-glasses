#!/usr/bin/env python3
"""Sentetik uçtan uca doğrulama: yapay titremeli AVI + senkron CSV -> stabilize.py -> MP4.

- AVI, firmware/src/video_rec.cpp (build_header / write_frame / finalize_avi) ile bayt düzeyinde aynı
  yazılır; CSV aynı printf biçimiyle ("%lu,%.3f,%.3f,%.3f,%.4f,%.4f,%.4f") 50 Hz üretilir.
- Kamera hareketi: yavaş pan + 6-11 Hz titreme (pitch/yaw/roll); gyro = analitik türev + bias + gürültü.
- Doğrulananlar: CLI çıkış kodu, MP4 açılıyor / kare sayısı / çözünürlük, siyah kenar yok,
  titreme (yüksek frekanslı kayma) belirgin şekilde azalmış, sonlandırılmamış AVI okunabiliyor.

Kullanım:  python test_synthetic.py [--keep KLASOR]      (çıkış kodu 0 = başarılı)
"""
import argparse
import math
import os
import struct
import subprocess
import sys
import tempfile

import cv2
import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import stabilize  # noqa: E402

W, H, FPS, SECONDS, IMU_HZ, HFOV = 320, 240, 15, 4.0, 50, 62.0
MARGIN = 48
failures = []


def check(cond, msg):
    print(("  OK   " if cond else "  FAIL ") + msg)
    if not cond:
        failures.append(msg)


# --- video_rec.cpp birebir AVI yazıcı ----------------------------------------------------------
AVI_HDR_SIZE = 224


def avi_header(w, h, frames, movi_bytes, max_frame, dur_ms, fps_nominal=FPS):
    hd = bytearray(AVI_HDR_SIZE)
    us_per_frame = (dur_ms * 1000 // frames) if frames else 1000000 // fps_nominal
    fps_x1000 = (frames * 1000000 // dur_ms) if dur_ms else fps_nominal * 1000
    bps = (movi_bytes * 1000 // dur_ms) if dur_ms else 0
    struct.pack_into("<4sI4s", hd, 0, b"RIFF", AVI_HDR_SIZE - 8 + movi_bytes + 8 + frames * 16, b"AVI ")
    struct.pack_into("<4sI4s", hd, 12, b"LIST", 192, b"hdrl")
    struct.pack_into("<4sI", hd, 24, b"avih", 56)
    struct.pack_into("<IIIIIIIIII", hd, 32, us_per_frame, bps, 0, 0x10, frames, 0, 1, max_frame, w, h)
    struct.pack_into("<4sI4s", hd, 88, b"LIST", 116, b"strl")
    struct.pack_into("<4sI", hd, 100, b"strh", 56)
    struct.pack_into("<4s4s", hd, 108, b"vids", b"MJPG")
    struct.pack_into("<II", hd, 108 + 20, 1000, fps_x1000)
    struct.pack_into("<IIi", hd, 108 + 32, frames, max_frame, -1)
    struct.pack_into("<HH", hd, 108 + 52, w, h)
    struct.pack_into("<4sI", hd, 164, b"strf", 40)
    struct.pack_into("<IiiHH4sI", hd, 172, 40, w, h, 1, 24, b"MJPG", w * h * 3)
    struct.pack_into("<4sI4s", hd, 212, b"LIST", 4 + movi_bytes, b"movi")
    return bytes(hd)


def write_firmware_avi(path, jpegs, frame_ms, finalize=True):
    idx, movi = [], 0
    with open(path, "wb") as f:
        f.write(avi_header(W, H, 0, 0, 0, 0))  # video_start(): yer tutucu başlık
        for j in jpegs:
            f.write(struct.pack("<4sI", b"00dc", len(j)) + j + (b"\0" if len(j) & 1 else b""))
            idx.append((4 + movi, len(j)))
            movi += 8 + len(j) + (len(j) & 1)
        if not finalize:  # güç kesintisi: idx1 yok, başlık yer tutucu kalır
            return
        f.write(struct.pack("<4sI", b"idx1", len(idx) * 16))
        for off, size in idx:
            f.write(struct.pack("<4sIII", b"00dc", 0x10, off, size))
        f.seek(0)
        f.write(avi_header(W, H, len(jpegs), movi, max(len(j) for j in jpegs), int(frame_ms[-1])))


def write_firmware_csv(path, t_ms, gyro, acc):
    with open(path, "w", newline="\n") as f:
        f.write("timestamp_ms,gx,gy,gz,ax,ay,az\n")
        for t, g, a in zip(t_ms, gyro, acc):
            f.write("%lu,%.3f,%.3f,%.3f,%.4f,%.4f,%.4f\n" % (t, g[0], g[1], g[2], a[0], a[1], a[2]))


# --- sentetik sahne + hareket -------------------------------------------------------------------
def make_scene(rng):
    sw, sh = W + 2 * MARGIN, H + 2 * MARGIN
    img = np.full((sh, sw, 3), 128, np.uint8)
    for _ in range(140):
        color = tuple(int(c) for c in rng.integers(45, 225, 3))
        x, y = int(rng.integers(0, sw)), int(rng.integers(0, sh))
        if rng.random() < 0.5:
            cv2.rectangle(img, (x, y), (x + int(rng.integers(6, 40)), y + int(rng.integers(6, 40))), color, -1)
        else:
            cv2.circle(img, (x, y), int(rng.integers(3, 18)), color, -1)
    return cv2.GaussianBlur(img, (3, 3), 0)


def motion_deg(t):
    """Kamera yönelimi (pitch, yaw, roll) derece ve türevi (deg/s)."""
    parts = [  # (eksen, genlik, frekans, faz)
        (0, 1.4, 7.0, 0.0), (0, 0.6, 11.0, 1.0),
        (1, 1.2, 6.0, 0.5), (1, 0.5, 9.5, 2.0),
        (2, 0.7, 5.0, 0.3),
    ]
    th, rate = np.zeros((len(t), 3)), np.zeros((len(t), 3))
    th[:, 1] += 3.0 * t  # yavaş pan 3 deg/s (korunmalı)
    rate[:, 1] += 3.0
    for ax, amp, fr, ph in parts:
        w = 2 * math.pi * fr
        th[:, ax] += amp * np.sin(w * t + ph)
        rate[:, ax] += amp * w * np.cos(w * t + ph)
    return th, rate


def render(scene, K_base, theta_deg):
    R, _ = cv2.Rodrigues(np.radians(theta_deg).reshape(3, 1))
    T = np.array([[1, 0, -MARGIN], [0, 1, -MARGIN], [0, 0, 1.0]])
    M = T @ K_base @ R.T @ np.linalg.inv(K_base)  # u = K Rᵀ K⁻¹ u0  (bkz. stabilize.py modelı)
    return cv2.warpPerspective(scene, M, (W, H), flags=cv2.INTER_LINEAR, borderMode=cv2.BORDER_REFLECT)


# --- metrik -------------------------------------------------------------------------------------
def jitter_rms(frames):
    """Ardışık kare kaymaları (phase correlation) -> yörünge -> yüksek frekans artığının RMS'i (px)."""
    win = cv2.createHanningWindow((W, H), cv2.CV_64F)
    gray = [cv2.cvtColor(f, cv2.COLOR_BGR2GRAY).astype(np.float64) for f in frames]
    shifts = [cv2.phaseCorrelate(a, b, win)[0] for a, b in zip(gray[:-1], gray[1:])]
    traj = np.vstack([[0.0, 0.0], np.cumsum(np.array(shifts), axis=0)])
    resid = traj - stabilize.smooth(traj, 0.25 * FPS)
    return float(np.sqrt((resid ** 2).sum(axis=1).mean()))


def read_mp4(path):
    cap = cv2.VideoCapture(path)
    frames = []
    while cap.isOpened():
        ok, fr = cap.read()
        if not ok:
            break
        frames.append(fr)
    cap.release()
    return frames


def run(out_dir):
    rng = np.random.default_rng(7)
    scene = make_scene(rng)
    f = (W / 2) / math.tan(math.radians(HFOV) / 2)
    K_base = np.array([[f, 0, (W + 2 * MARGIN) / 2], [0, f, (H + 2 * MARGIN) / 2], [0, 0, 1.0]])

    n = int(SECONDS * FPS)
    frame_ms = np.arange(n) * 1000.0 / FPS                 # vTaskDelayUntil ile 1000/FPS ms aralık
    th_f, _ = motion_deg(frame_ms / 1000.0)
    frames_in = [render(scene, K_base, th) for th in th_f]
    jpegs = [cv2.imencode(".jpg", fr, [cv2.IMWRITE_JPEG_QUALITY, 85])[1].tobytes() for fr in frames_in]

    imu_ms = np.arange(0, frame_ms[-1] + 200, 1000 // IMU_HZ)  # 50 Hz, kaydı kapsar
    _, rate = motion_deg(imu_ms / 1000.0)
    gyro = rate + np.array([0.4, -0.3, 0.2]) + rng.normal(0, 0.05, rate.shape)  # MPU6050 bias + gürültü
    acc = np.tile([0.0, 0.0, 1.0], (len(imu_ms), 1)) + rng.normal(0, 0.01, (len(imu_ms), 3))

    avi, csv, mp4 = (os.path.join(out_dir, n_) for n_ in ("VID_00001.AVI", "VID_00001.CSV", "VID_00001_stab.mp4"))
    write_firmware_avi(avi, jpegs, frame_ms)
    write_firmware_csv(csv, imu_ms, gyro, acc)
    print(f"  girdi: {n} kare {W}x{H} @ {FPS} fps, {len(imu_ms)} IMU ornegi -> {out_dir}")

    print("[1] AVI okuyucu (firmware formati)")
    info = stabilize.read_avi(avi)
    check(len(info.frames) == n and (info.width, info.height) == (W, H), f"{len(info.frames)} kare, {info.width}x{info.height}")
    err = np.abs(info.frame_times_ms() - frame_ms).max()
    check(err < 1.0, f"kare zaman damgalari firmware usPerFrame'den geri kuruldu (maks hata {err:.2f} ms)")
    trunc = os.path.join(out_dir, "VID_00002.AVI")
    write_firmware_avi(trunc, jpegs[:20], frame_ms[:20], finalize=False)
    check(len(stabilize.read_avi(trunc).frames) == 20, "sonlandirilmamis AVI (guc kesintisi) 20/20 kare okundu")

    print("[2] stabilize.py CLI")
    r = subprocess.run([sys.executable, os.path.join(HERE, "stabilize.py"), avi, "-o", mp4, "--hfov", str(HFOV)],
                       capture_output=True, text=True)
    print("  " + (r.stdout.strip() or r.stderr.strip()[-400:]))
    check(r.returncode == 0, f"cikis kodu {r.returncode}")
    check(os.path.exists(mp4) and os.path.getsize(mp4) > 0, "MP4 olustu")

    print("[3] Cikti dogrulama")
    out = read_mp4(mp4)
    check(len(out) == n, f"MP4 kare sayisi {len(out)}/{n}")
    check(bool(out) and out[0].shape[:2] == (H, W), f"cozunurluk {out[0].shape[1]}x{out[0].shape[0]}" if out else "kare yok")
    if len(out) == n:
        black = max(float((fr.max(axis=2) < 12).mean()) for fr in out)
        check(black < 0.002, f"siyah kenar yok (en kotu karede siyah piksel orani {black:.4%})")
        j_in, j_out = jitter_rms(frames_in), jitter_rms(out)
        check(j_out < 0.35 * j_in, f"titreme RMS {j_in:.2f} px -> {j_out:.2f} px (%{100 * (1 - j_out / j_in):.0f} azalma)")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--keep", help="ciktilari bu klasorde birak")
    a = ap.parse_args()
    if a.keep:
        os.makedirs(a.keep, exist_ok=True)
        run(a.keep)
    else:
        with tempfile.TemporaryDirectory() as d:
            run(d)
    print("\nSONUC:", "BASARILI" if not failures else f"{len(failures)} HATA")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
