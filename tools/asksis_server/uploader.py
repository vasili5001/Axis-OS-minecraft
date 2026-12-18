# -*- coding: utf-8 -*-
"""Загрузка пользовательских видео: короткий 4-значный код, конвертация ffmpeg, TTL-очистка."""
import json
import random
import re
import shutil
import subprocess
import threading
import time

import config

CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"  # без похожих 0/O/1/I
CODE_RE = re.compile(r"^[A-Z0-9]{4,8}$")
_LOCK = threading.Lock()
_JOBS = threading.BoundedSemaphore(config.MAX_CONCURRENT_JOBS)


class UploadError(Exception):
    def __init__(self, code, message, status=400):
        super().__init__(message)
        self.code = code
        self.message = message
        self.status = status


def registry_path():
    return config.UPLOAD_DIR / "registry.json"


def load_registry():
    p = registry_path()
    if not p.exists():
        return {}
    try:
        data = json.loads(p.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def save_registry(reg):
    config.ensure_dirs()
    tmp = registry_path().with_suffix(".tmp")
    tmp.write_text(json.dumps(reg, ensure_ascii=False, indent=1), encoding="utf-8")
    tmp.replace(registry_path())


def new_code(reg=None):
    reg = load_registry() if reg is None else reg
    for _ in range(200):
        code = "".join(random.choice(CODE_ALPHABET) for _ in range(4))
        if code not in reg:
            return code
    raise UploadError("busy", "No free upload codes", 503)


def cleanup_uploads(now=None):
    now = time.time() if now is None else now
    reg = load_registry()
    changed = False
    for code, meta in list(reg.items()):
        ts = float(meta.get("created", 0) or 0)
        if config.UPLOAD_TTL_HOURS > 0 and now - ts > config.UPLOAD_TTL_HOURS * 3600:
            d = config.UPLOAD_DIR / code
            if d.is_dir():
                shutil.rmtree(d, ignore_errors=True)
            reg.pop(code, None)
            changed = True
    if changed:
        save_registry(reg)
    return changed


def _probe_duration(path):
    if not shutil.which("ffprobe"):
        return 0.0
    try:
        res = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "default=nw=1:nk=1", str(path)],
                             capture_output=True, text=True, timeout=15)
        return float((res.stdout or "0").strip() or 0)
    except Exception:
        return 0.0


def register_upload(code, src_path, original_name="upload.mp4"):
    """Конвертирует файл в совместимый MP4 (ffmpeg), кладёт в uploads/<code>/video.mp4."""
    config.ensure_dirs()
    folder = config.UPLOAD_DIR / code
    folder.mkdir(parents=True, exist_ok=True)
    out = folder / "video.mp4"
    if not shutil.which("ffmpeg"):
        raise UploadError("unavailable", "ffmpeg is not installed on server", 503)
    if not _JOBS.acquire(blocking=False):
        raise UploadError("busy", "Сервер занят конвертацией — повторите позже", 503)
    try:
        cmd = ["ffmpeg", "-y", "-v", "error", "-i", str(src_path),
               "-t", str(config.MAX_VIDEO_SECONDS),
               "-vf", "scale='min(640,iw)':-2,fps=15",
               "-c:v", "libx264", "-preset", "veryfast", "-crf", "28", "-pix_fmt", "yuv420p",
               "-c:a", "aac", "-b:a", "64k", "-movflags", "+faststart", str(out)]
        res = subprocess.run(cmd, capture_output=True, text=True, timeout=180)
        if res.returncode != 0 or not out.exists():
            raise UploadError("conversion_failed", (res.stderr or "ffmpeg failed")[-300:], 422)
        dur = _probe_duration(out)
        if dur > config.MAX_VIDEO_SECONDS:
            out.unlink(missing_ok=True)
            raise UploadError("too_long", "Видео длиннее лимита %d с." % config.MAX_VIDEO_SECONDS, 413)
        meta = {"code": code, "title": (original_name or code)[:120], "duration": dur, "created": time.time(),
                "source": str(out), "size": out.stat().st_size}
        (folder / "meta.json").write_text(json.dumps(meta, ensure_ascii=False), encoding="utf-8")
        with _LOCK:
            reg = load_registry()
            reg[code] = meta
            save_registry(reg)
        return meta
    except UploadError:
        raise
    except subprocess.TimeoutExpired:
        raise UploadError("busy", "ffmpeg timeout", 504)
    finally:
        _JOBS.release()
        try:
            src_path.unlink(missing_ok=True)
        except Exception:
            pass


def get_upload(code):
    code = str(code or "").strip().upper()
    if not CODE_RE.match(code):
        return None
    reg = load_registry()
    meta = reg.get(code)
    if not meta:
        return None
    src = config.UPLOAD_DIR / code / "video.mp4"
    if not src.exists():
        return None
    meta = dict(meta)
    meta["source"] = str(src)
    return meta


def catalog_list():
    """Список демо-роликов из catalog/ (catalog.json + видеофайлы)."""
    config.ensure_dirs()
    items = []
    cj = config.CATALOG_DIR / "catalog.json"
    if cj.exists():
        try:
            data = json.loads(cj.read_text(encoding="utf-8"))
            arr = data.get("items", data) if isinstance(data, dict) else data
            if isinstance(arr, list):
                for it in arr:
                    if isinstance(it, dict) and it.get("id"):
                        items.append({"id": str(it["id"]), "title": str(it.get("title", it["id"])),
                                      "desc": str(it.get("desc", it.get("description", "")))})
        except Exception:
            pass
    seen = {x["id"] for x in items}
    for f in sorted(config.CATALOG_DIR.glob("*")):
        if f.suffix.lower() in (".mp4", ".webm", ".mkv", ".mov", ".gif") and f.stem not in seen:
            items.append({"id": f.stem, "title": f.stem, "desc": "Демо-ролик с сервера"})
    return items


def catalog_source(item_id):
    item_id = str(item_id or "").strip()
    if not re.match(r"^[A-Za-z0-9_-]{1,64}$", item_id):
        return None
    for f in config.CATALOG_DIR.glob("*"):
        if f.stem == item_id and f.suffix.lower() in (".mp4", ".webm", ".mkv", ".mov", ".gif"):
            return f, {"id": item_id, "title": item_id, "channel": "Catalog", "duration": _probe_duration(f)}
    cj = config.CATALOG_DIR / "catalog.json"
    if cj.exists():
        try:
            data = json.loads(cj.read_text(encoding="utf-8"))
            arr = data.get("items", data) if isinstance(data, dict) else data
            for it in arr if isinstance(arr, list) else []:
                if isinstance(it, dict) and str(it.get("id")) == item_id and it.get("file"):
                    f = config.CATALOG_DIR / str(it["file"])
                    if f.exists():
                        return f, {"id": item_id, "title": str(it.get("title", item_id)), "channel": "Catalog", "duration": _probe_duration(f)}
        except Exception:
            pass
    return None
