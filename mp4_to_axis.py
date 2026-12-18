#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""mp4_to_axis.py — конвертер MP4 -> .axv (Axis 1 Player) + .dfpwm (DFPWM 48kHz mono).

Формат .axv:
    AXV1 <width> <height> <fps>
    <RLE-кадр 1>
    <RLE-кадр 2>
    ...
Кадр — плоская строка RLE-токенов <hex-цвет><десятичная длина> через пробел
(0..f — 16-цветная палитра CC:Tweaked; разделитель обязателен, чтобы цвета 0..9
не сливались с длиной соседнего run).
"""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
from functools import lru_cache

# 16-цветная палитра CC:Tweaked: 0=white, 1=orange, ... f=black
CC_COLORS = [
    (240, 240, 240),  # 0 white
    (249, 128, 29),   # 1 orange
    (199, 78, 189),   # 2 magenta
    (58, 179, 239),   # 3 lightBlue
    (254, 216, 61),   # 4 yellow
    (128, 199, 65),   # 5 lime
    (243, 139, 170),  # 6 pink
    (87, 87, 87),     # 7 gray
    (160, 160, 160),  # 8 lightGray
    (34, 140, 140),   # 9 cyan
    (123, 83, 178),   # a purple
    (56, 103, 178),   # b blue
    (128, 74, 43),    # c brown
    (84, 109, 27),    # d green
    (204, 76, 76),    # e red
    (0, 0, 0),        # f black
]
HEX_DIGITS = "0123456789abcdef"

# Веса не используются: ближайший цвет по евклидову расстоянию RGB


def nearest_color(r: int, g: int, b: int, palette=None) -> int:
    """Вернуть индекс (0..15) ближайшего цвета палитры CC:Tweaked."""
    palette = palette or CC_COLORS
    best_i, best_d = 0, float("inf")
    for i, (pr, pg, pb) in enumerate(palette):
        dr, dg, db = r - pr, g - pg, b - pb
        d = dr * dr + dg * dg + db * db
        if d < best_d:
            best_d, best_i = d, i
    return best_i


@lru_cache(maxsize=65536)
def _nearest_cached(r: int, g: int, b: int) -> int:
    return nearest_color(r, g, b)


def encode_rle(pixels, width: int, height: int) -> str:
    """RLE-кодирование плоского кадра (список/массив индексов 0..15 row-major)."""
    out = []
    if not pixels:
        return ""
    prev = pixels[0]
    run = 1
    for i in range(1, len(pixels)):
        code = pixels[i]
        if code == prev:
            run += 1
        else:
            out.append(HEX_DIGITS[prev] + str(run))
            prev, run = code, 1
    out.append(HEX_DIGITS[prev] + str(run))
    return " ".join(out)


def frame_to_rle(raw: bytes, width: int, height: int, dither: bool = False) -> str:
    """RGB24-байты кадра -> RLE-строка .axv."""
    pixels = map_frame(raw, width, height, dither=dither)
    return encode_rle(pixels, width, height)


def map_frame(raw: bytes, width: int, height: int, dither: bool = False):
    """Смапить RGB24-кадр в индексы палитры CC (с опциональным Floyd–Steinberg)."""
    pixels = [0] * (width * height)
    if not dither:
        idx = 0
        for i in range(0, len(raw) - 2, 3):
            if idx >= len(pixels):
                break
            r, g, b = raw[i], raw[i + 1], raw[i + 2]
            # Кэш по 15-битному ключу ускоряет обработку видео
            pixels[idx] = _nearest_cached(r, g, b)
            idx += 1
        return pixels

    # Floyd–Steinberg dithering
    buf = [[0.0, 0.0, 0.0] for _ in range(width * height)]
    for y in range(height):
        for x in range(width):
            i = y * width + x
            src = i * 3
            if src + 2 < len(raw):
                rr = raw[src] + buf[i][0]
                gg = raw[src + 1] + buf[i][1]
                bb = raw[src + 2] + buf[i][2]
            else:
                rr, gg, bb = buf[i]
            cr = max(0, min(255, int(round(rr))))
            cg = max(0, min(255, int(round(gg))))
            cb = max(0, min(255, int(round(bb))))
            ci = nearest_color(cr, cg, cb)
            pixels[i] = ci
            pr, pg, pb = CC_COLORS[ci]
            er, eg, eb = rr - pr, gg - pg, bb - pb
            def add_er(dx: int, dy: int, f: float):
                nx = x + dx
                ny = y + dy
                if 0 <= nx < width and 0 <= ny < height:
                    j = ny * width + nx
                    buf[j][0] += er * f
                    buf[j][1] += eg * f
                    buf[j][2] += eb * f
            add_er(1, 0, 7 / 16)
            add_er(-1, 1, 3 / 16)
            add_er(0, 1, 5 / 16)
            add_er(1, 1, 1 / 16)
    return pixels


class DfpwmEncoder:
    """Потоковый DFPWM-энкодер (совместим с cc.audio.dfpwm)."""

    def __init__(self):
        self.charge = 0
        self.strength = 0
        self.previous_bit = False
        self._bitbuf = 0
        self._bitcount = 0

    @staticmethod
    def _sdiv1024(v: int) -> int:
        # Арифметическое деление с округлением вниз, как в Java/CC (floor)
        return v >> 10 if v >= 0 else -((-v + 1023) >> 10)

    def encode_sample(self, sample: int) -> int:
        """Закодировать один 16-битный signed sample, вернуть бит 0/1."""
        level = max(-128, min(127, int(round(sample / 256.0))))
        current_bit = level > self.charge or (level == self.charge and self.charge == 127)
        target = 127 if current_bit else -128
        # nextCharge = charge + (strength * (target - charge) + 512 >> 10)
        raw = self.strength * (target - self.charge) + 512
        nxt = self.charge + (raw >> 10 if raw >= 0 else -((-raw + 1023) >> 10))
        if nxt == self.charge and nxt != target:
            nxt += 1 if current_bit else -1
        z = 1023 if current_bit == self.previous_bit else 0
        next_strength = self.strength
        if self.strength != z:
            next_strength += 1 if current_bit == self.previous_bit else -1
        if next_strength < 8:
            next_strength = 8
        self.charge = nxt
        self.strength = next_strength
        self.previous_bit = current_bit
        return 1 if current_bit else 0

    def feed_pcm16le(self, data: bytes) -> bytes:
        """Преобразовать буфер s16le PCM в DFPWM-байты (потоково)."""
        out = bytearray()
        n = len(data) - (len(data) % 2)
        for i in range(0, n, 2):
            sample = int.from_bytes(data[i:i + 2], "little", signed=True)
            bit = self.encode_sample(sample)
            if bit:
                self._bitbuf |= (1 << self._bitcount)
            self._bitcount += 1
            if self._bitcount == 8:
                out.append(self._bitbuf)
                self._bitbuf = 0
                self._bitcount = 0
        return bytes(out)

    def flush(self) -> bytes:
        if self._bitcount == 0:
            return b""
        # Остаточные биты дополняем нулями и отдаём полный байт
        out = bytes([self._bitbuf])
        self._bitbuf = 0
        self._bitcount = 0
        return out


def probe_audio(ffmpeg: str, input_path: str) -> bool:
    """Есть ли в видео аудиодорожка (через ffmpeg -map 0:a:0)."""
    try:
        cmd = [ffmpeg, "-v", "error", "-i", input_path, "-map", "0:a:0", "-t", "0.05", "-f", "null", "-"]
        res = subprocess.run(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        return res.returncode == 0
    except Exception:
        return False


def extract_dfpwm(ffmpeg: str, input_path: str, output_path: str) -> bool:
    """Извлечь звук 48kHz mono через ffmpeg и закодировать в DFPWM."""
    cmd = [
        ffmpeg, "-v", "error", "-i", input_path,
        "-vn", "-map", "0:a:0", "-ac", "1", "-ar", "48000",
        "-f", "s16le", "-acodec", "pcm_s16le", "pipe:1",
    ]
    try:
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except Exception:
        return False
    enc = DfpwmEncoder()
    wrote = False
    tmp_path = output_path + ".tmp"
    try:
        with open(tmp_path, "wb") as fh:
            while True:
                chunk = proc.stdout.read(8192 * 2 if hasattr(proc.stdout, "read") else 16384)
                if not chunk:
                    break
                data = enc.feed_pcm16le(chunk)
                if data:
                    fh.write(data)
                    wrote = True
            tail = enc.flush()
            if tail:
                fh.write(tail)
                wrote = True
        proc.stdout.close()
        err = proc.stderr.read() if proc.stderr else b""
        if proc.stderr:
            proc.stderr.close()
        rc = proc.wait()
        if rc != 0 or not wrote:
            try:
                os.remove(tmp_path)
            except OSError:
                pass
            return False
        os.replace(tmp_path, output_path)
        return True
    except Exception:
        try:
            if proc.poll() is None:
                proc.kill()
        except Exception:
            pass
        try:
            os.remove(tmp_path)
        except OSError:
            pass
        return False


def find_ffmpeg() -> str | None:
    return shutil.which("ffmpeg")


def convert(input_path: str, output_path: str, width: int, height: int, fps: float,
            dither: bool = False, audio: bool = True) -> int:
    ffmpeg = find_ffmpeg()
    if not ffmpeg:
        print("Error: ffmpeg not found in PATH", file=sys.stderr)
        return 1
    if not os.path.isfile(input_path):
        print(f"Error: input not found: {input_path}", file=sys.stderr)
        return 1
    if width < 1 or height < 1:
        print("Error: invalid dimensions", file=sys.stderr)
        return 1
    if fps <= 0:
        print("Error: fps must be > 0", file=sys.stderr)
        return 1

    vf = f"fps={fps},scale={width}:{height}:flags=area"
    cmd = [
        ffmpeg, "-v", "error", "-i", input_path,
        "-an", "-vf", vf, "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1",
    ]
    try:
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    except Exception as exc:
        print(f"Error: cannot run ffmpeg: {exc}", file=sys.stderr)
        return 1

    frame_size = width * height * 3
    frames = 0
    frame_index = 0
    dirname = os.path.dirname(os.path.abspath(output_path))
    if dirname:
        os.makedirs(dirname, exist_ok=True)
    tmp_output = output_path + ".tmp"
    try:
        raw_stream = proc.stdout
        if raw_stream is None:
            raise RuntimeError("ffmpeg stdout unavailable")
        buffered = b""
        with open(tmp_output, "w", encoding="ascii", newline="\n") as out:
            fps_text = str(int(fps)) if float(fps).is_integer() else str(fps)
            out.write(f"AXV1 {width} {height} {fps_text}\n")
            while True:
                chunk = raw_stream.read(65536)
                if chunk:
                    buffered += chunk
                if len(buffered) < frame_size:
                    if not chunk:
                        break
                    continue
                while len(buffered) >= frame_size:
                    frame = buffered[:frame_size]
                    buffered = buffered[frame_size:]
                    out.write(frame_to_rle(frame, width, height, dither=dither) + "\n")
                    frames += 1
                    frame_index += 1
                if not chunk:
                    break
        err = proc.stderr.read().decode("utf-8", "replace") if proc.stderr else ""
        if proc.stderr:
            proc.stderr.close()
        rc = proc.wait()
        if rc != 0:
            print(f"Error: ffmpeg failed: {err.strip()}", file=sys.stderr)
            try:
                os.remove(tmp_output)
            except OSError:
                pass
            return 1
        if frames == 0:
            print("Error: no video frames decoded", file=sys.stderr)
            try:
                os.remove(tmp_output)
            except OSError:
                pass
            return 1
        os.replace(tmp_output, output_path)
    except Exception as exc:
        print(f"Error during conversion: {exc}", file=sys.stderr)
        try:
            if proc.poll() is None:
                proc.kill()
        except Exception:
            pass
        try:
            os.remove(tmp_output)
        except OSError:
            pass
        return 1

    audio_path = os.path.splitext(output_path)[0] + ".dfpwm"
    audio_ok = False
    if audio:
        if probe_audio(ffmpeg, input_path):
            audio_ok = extract_dfpwm(ffmpeg, input_path, audio_path)
            if not audio_ok:
                print("Warning: failed to extract DFPWM audio", file=sys.stderr)
        else:
            print("Info: no audio stream in input")

    size_kb = os.path.getsize(output_path) / 1024.0
    print(f"Converted {input_path} -> {output_path} ({width}x{height} @ {fps} fps, {frames} frames, {size_kb:.1f} KiB)")
    if audio_ok:
        print(f"Audio: {audio_path} ({os.path.getsize(audio_path) / 1024.0:.1f} KiB DFPWM 48kHz mono)")
    return 0


def parse_args(argv=None):
    ap = argparse.ArgumentParser(description="Convert MP4 to Axis 1 Player .axv (CC:Tweaked 16-color RLE)")
    ap.add_argument("input", help="input .mp4 file")
    ap.add_argument("-o", "--output", default=None, help="output .axv (default: <input>.axv)")
    ap.add_argument("--width", type=int, default=64, help="frame width (default: 64)")
    ap.add_argument("--height", type=int, default=32, help="frame height (default: 32)")
    ap.add_argument("--fps", type=float, default=10.0, help="frames per second (default: 10)")
    ap.add_argument("--preset", choices=["pocket"], default=None, help="preset: pocket -> 24x12, 10 FPS")
    ap.add_argument("--dither", action="store_true", help="Floyd–Steinberg dithering to 16-color palette")
    ap.add_argument("--no-audio", action="store_true", help="do not extract .dfpwm audio")
    return ap.parse_args(argv)


def main(argv=None) -> int:
    args = parse_args(argv)
    width, height, fps = args.width, args.height, args.fps
    if args.preset == "pocket":
        width, height, fps = 24, 12, 10.0
    output = args.output
    if not output:
        output = os.path.splitext(args.input)[0] + ".axv"
    return convert(args.input, output, width, height, fps,
                   dither=args.dither, audio=not args.no_audio)


if __name__ == "__main__":
    sys.exit(main())
