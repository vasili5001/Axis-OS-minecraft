# -*- coding: utf-8 -*-
"""Потоковая отдача Asksis Stream v1: palette-кадры (0-9a-f) + .dfpwm аудио, чанки по 1 с.

Протокол (JSON-сообщения в WS и в /api/stream/chunk):
  {"t":"chunk","index":N,"items":[ {"t":"frame","ts":ms,"seq":k,"fmt":"palette","w":W,"h":H,"rows":["..",..]},
                                     {"t":"audio","ts":ms,"codec":"dfpwm","data":"<base64>"} ], "last":bool}
Синхронизация на клиенте — по os.epoch("utc") с входным буфером 1 с.
"""
import base64
import hashlib
import json
import re
import shutil
import subprocess
import threading
import time

import config
import uploader
import youtube as yt

# Палитра из 16 цветов CC: индексы 0..f (совпадает с defaultColors16 в axis/apps/asksis.lua)
CC_COLORS = [
    (240, 240, 240), (242, 178, 51), (229, 127, 216), (153, 178, 242),
    (222, 237, 106), (127, 204, 25), (242, 178, 204), (76, 76, 76),
    (153, 153, 153), (76, 153, 178), (178, 102, 229), (51, 102, 204),
    (127, 102, 76), (87, 166, 78), (204, 76, 76), (25, 25, 25),
]
HEX = "0123456789abcdef"
_JOBS = threading.BoundedSemaphore(config.MAX_CONCURRENT_JOBS)
_ACTIVE = {}
_LOCK = threading.Lock()
MAX_DIM = 128


class StreamError(Exception):
    def __init__(self, code, message, status=400):
        super().__init__(message)
        self.code = code
        self.message = message
        self.status = status


def nearest_color(r, g, b):
    best_i, best_d = 0, 1 << 60
    for i, (cr, cg, cb) in enumerate(CC_COLORS):
        d = (r - cr) * (r - cr) + (g - cg) * (g - cg) + (b - cb) * (b - cb)
        if d < best_d:
            best_d, best_i = d, i
            if d == 0:
                break
    return best_i


def rgb_to_palette_rows(frame_bytes, w, h):
    if len(frame_bytes) < w * h * 3:
        frame_bytes = frame_bytes + b"\x00" * (w * h * 3 - len(frame_bytes))
    rows = []
    idx = 0
    for _y in range(h):
        chars = []
        for _x in range(w):
            r, g, b = frame_bytes[idx], frame_bytes[idx + 1], frame_bytes[idx + 2]
            idx += 3
            chars.append(HEX[nearest_color(r, g, b)])
        rows.append("".join(chars))
    return rows


def b64(data):
    return base64.b64encode(data).decode("ascii")


def build_chunks(w, h, fps, frames_rows, audio_bytes, duration=0.0, chunk_seconds=1.0):
    """Собирает список chunk-сообщений из готовых кадров (rows) и dfpwm-аудио (bytes)."""
    fps = max(1, min(30, int(fps or 8)))
    total_frames = len(frames_rows or [])
    dur = max(duration, total_frames / float(fps), len(audio_bytes or b"") / 6000.0)
    per_chunk = max(1, int(round(fps * chunk_seconds)))
    audio_per_chunk = int(6000 * chunk_seconds)
    chunks = []
    n_chunks = max(1, int((dur + chunk_seconds - 1e-6) // chunk_seconds))
    for ci in range(n_chunks):
        items = []
        f0 = ci * per_chunk
        for fi in range(f0, min(total_frames, f0 + per_chunk)):
            items.append({"t": "frame", "ts": int(fi * 1000 / fps), "seq": fi, "fmt": "palette", "w": w, "h": h,
                          "rows": frames_rows[fi]})
        if audio_bytes:
            a0 = ci * audio_per_chunk
            # отдаём звук полусекундными кусками, чтобы клиент плавнее планировал speaker.playAudio
            half = max(1, audio_per_chunk // 2)
            for off in range(0, audio_per_chunk, half):
                s = a0 + off
                if s >= len(audio_bytes):
                    break
                piece = audio_bytes[s:s + half]
                if piece:
                    items.append({"t": "audio", "ts": int((s / 6000.0) * 1000), "codec": "dfpwm", "data": b64(piece)})
        chunks.append({"t": "chunk", "index": ci, "items": items, "last": ci == n_chunks - 1, "done": ci == n_chunks - 1})
    return chunks


def _ffmpeg_available():
    return shutil.which("ffmpeg") is not None


def extract_video_rows(source, w, h, fps, max_seconds):
    cmd = ["ffmpeg", "-v", "error", "-i", str(source), "-t", str(max_seconds),
           "-vf", "scale=%d:%d:flags=bilinear,fps=%d" % (w, h, fps), "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
    res = subprocess.run(cmd, capture_output=True, timeout=120)
    if res.returncode != 0:
        raise StreamError("ffmpeg_error", (res.stderr or b"ffmpeg error").decode("utf-8", "replace")[-200:], 500)
    raw = res.stdout
    frame_bytes = w * h * 3
    rows_list = []
    for off in range(0, len(raw) - frame_bytes + 1, frame_bytes):
        rows_list.append(rgb_to_palette_rows(raw[off:off + frame_bytes], w, h))
    return rows_list


def extract_audio_dfpwm(source, max_seconds):
    cmd = ["ffmpeg", "-v", "error", "-i", str(source), "-t", str(max_seconds), "-vn",
           "-ac", "1", "-ar", "48000", "-c:a", "dfpwm", "-f", "dfpwm", "-"]
    try:
        res = subprocess.run(cmd, capture_output=True, timeout=120)
    except Exception:
        return b""
    if res.returncode != 0:
        return b""
    return res.stdout or b""


def _stream_key(source_desc, mode, w, h, fps, include_audio, include_video):
    raw = "%s|%s|%d|%d|%d|%s|%s" % (source_desc, mode, w, h, fps, include_audio, include_video)
    return hashlib.sha1(raw.encode("utf-8")).hexdigest()[:16]


def _stream_dir(token):
    return config.STREAM_DIR / token


def cleanup_streams(now=None):
    now = time.time() if now is None else now
    config.ensure_dirs()
    removed = 0
    total = 0
    entries = []
    for d in config.STREAM_DIR.glob("*"):
        if not d.is_dir():
            continue
        size = sum(f.stat().st_size for f in d.glob("*") if f.is_file())
        mtime = d.stat().st_mtime
        entries.append((mtime, size, d))
        total += size
    # TTL
    for mtime, size, d in list(entries):
        if config.STREAM_TTL_HOURS > 0 and now - mtime > config.STREAM_TTL_HOURS * 3600:
            shutil.rmtree(d, ignore_errors=True)
            total -= size
            removed += 1
            entries.remove((mtime, size, d))
    # лимит размера кэша
    max_bytes = config.CACHE_MAX_MB * 1024 * 1024
    entries.sort()
    while entries and total > max_bytes:
        mtime, size, d = entries.pop(0)
        shutil.rmtree(d, ignore_errors=True)
        total -= size
        removed += 1
    return removed


def resolve_source(item_id, is_code=None):
    """Возвращает (source_path_or_url, info) для кода загрузки, каталога или YouTube ID."""
    item_id = str(item_id or "").strip()
    if not item_id or len(item_id) > 64:
        raise StreamError("unavailable", "Bad stream id", 400)
    # 1) код загрузки (4-8 заглавных букв/цифр)
    if is_code or re.match(r"^[A-Z0-9]{4,8}$", item_id):
        meta = uploader.get_upload(item_id)
        if meta:
            return meta["source"], {"id": meta["code"], "title": meta.get("title") or meta["code"],
                                    "channel": "Upload", "duration": float(meta.get("duration") or 0)}
    # 2) демо-ролик каталога
    cat = uploader.catalog_source(item_id)
    if cat:
        src, info = cat
        return str(src), {"id": info["id"], "title": info["title"], "channel": "Catalog", "duration": info["duration"]}
    # 3) YouTube
    if yt.VIDEO_ID_RE.match(item_id):
        try:
            url, info = yt.resolve_stream_source(item_id)
        except yt.YTError as e:
            raise StreamError(e.code, e.message, 403 if e.code == "blocked" else 400)
        return url, {"id": item_id, "title": info["title"], "channel": info["channel"], "duration": info["duration"]}
    raise StreamError("unavailable", "Видео не найдено (неизвестный код/ID).", 404)


def stream_info(item_id, mode="gpu", w=72, h=40, fps=10, audio=1, video=1, is_code=None):
    config.ensure_dirs()
    mode = mode if mode in ("gpu", "term", "pocket") else "gpu"
    w = max(8, min(MAX_DIM, int(w or 72)))
    h = max(4, min(MAX_DIM, int(h or 40)))
    fps = max(1, min(15, int(fps or 10)))
    include_audio = str(audio) not in ("0", "false", "False")
    include_video = str(video) not in ("0", "false", "False")
    if not include_audio and not include_video:
        raise StreamError("bad_request", "audio=0 ? video=0 ? ?????? ??????????????", 400)
    source, info = resolve_source(item_id, is_code)
    token = _stream_key(str(source), mode, w, h, fps, include_audio, include_video)
    d = _stream_dir(token)
    meta_path = d / "meta.json"
    if meta_path.exists():
        try:
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
            return dict(meta, cached=True)
        except Exception:
            pass
    if not _ffmpeg_available():
        raise StreamError("ffmpeg_error", "ffmpeg is not installed on server", 503)
    if not _JOBS.acquire(blocking=False):
        raise StreamError("busy", "Сервер занят подготовкой потока — повторите позже.", 503)
    try:
        max_seconds = max(5.0, min(float(config.MAX_VIDEO_SECONDS), float(info.get("duration") or config.MAX_VIDEO_SECONDS)))
        frames_rows = []
        if include_video:
            frames_rows = extract_video_rows(source, w, h, fps, max_seconds)
        audio_bytes = extract_audio_dfpwm(source, max_seconds) if include_audio else b""
        chunks = build_chunks(w, h, fps, frames_rows, audio_bytes, duration=len(frames_rows) / float(fps), chunk_seconds=1.0)
        d.mkdir(parents=True, exist_ok=True)
        for ch in chunks:
            (d / ("chunk_%d.json" % ch["index"])).write_text(json.dumps(ch, ensure_ascii=False), encoding="utf-8")
        meta = {"ok": True, "streamId": token, "id": item_id, "title": info.get("title") or item_id,
                "channel": info.get("channel") or "", "duration": len(frames_rows) / float(fps),
                "mode": mode, "w": w, "h": h, "fps": fps, "audio": 1 if include_audio else 0,
                "hasVideo": include_video, "chunks": len(chunks), "format": "asksis-stream-v1"}
        meta_path.write_text(json.dumps(meta, ensure_ascii=False), encoding="utf-8")
        cleanup_streams()
        return meta
    except StreamError:
        raise
    except subprocess.TimeoutExpired:
        raise StreamError("busy", "ffmpeg timeout", 504)
    finally:
        _JOBS.release()


def read_chunk(token, index):
    token = str(token or "")
    if not re.match(r"^[a-f0-9]{8,32}$", token):
        raise StreamError("bad_stream", "Bad stream id", 400)
    try:
        index = int(index)
    except Exception:
        raise StreamError("bad_stream", "Bad chunk index", 400)
    if index < 0 or index > 100000:
        raise StreamError("bad_stream", "Bad chunk index", 400)
    d = _stream_dir(token)
    p = d / ("chunk_%d.json" % index)
    if not p.exists():
        meta_path = d / "meta.json"
        if meta_path.exists():
            try:
                meta = json.loads(meta_path.read_text(encoding="utf-8"))
                if index >= int(meta.get("chunks", 0)):
                    return {"ok": True, "t": "chunk", "index": index, "items": [], "last": True, "done": True, "eof": True}
            except Exception:
                pass
        raise StreamError("not_found", "Stream expired or not found", 404)
    return json.loads(p.read_text(encoding="utf-8"))
