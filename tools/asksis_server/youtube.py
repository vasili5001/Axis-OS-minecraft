# -*- coding: utf-8 -*-
"""YouTube-мост Asksis: метаданные и прямой поток через yt-dlp (без cookies)."""
import json
import os
import re
import shutil
import subprocess
import threading
import time

import config

VIDEO_ID_RE = re.compile(r"^[A-Za-z0-9_-]{11}$")
_JOBS = threading.BoundedSemaphore(config.MAX_CONCURRENT_JOBS)
_LAST_ERR = ""


class YTError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


def binaries():
    return {"ffmpeg": shutil.which("ffmpeg") is not None, "yt_dlp": shutil.which("yt-dlp") is not None}


def map_ytdlp_error(stderr):
    low = (stderr or "").lower()
    if any(k in low for k in ("sign in to confirm", "not a bot", "bot check", "http error 403", "403: forbidden", "blocked", "captcha")):
        return "blocked", "YouTube заблокировал запрос с сервера (403 / bot check). Загрузите MP4 на сайт и введите код."
    if any(k in low for k in ("private video", "video unavailable", "this video is unavailable", "removed", "age", "members-only")):
        return "unavailable", "Видео недоступно (удалено, приватное или с ограничением)."
    if "live" in low and ("stream" in low or "premiere" in low):
        return "live", "Прямые трансляции не поддерживаются."
    if "too many requests" in low or "http error 429" in low or "rate" in low:
        return "rate_limited", "Слишком много запросов к YouTube — попробуйте позже."
    if "timed out" in low or "timeout" in low:
        return "unavailable", "YouTube не ответил вовремя."
    return "unavailable", "Не удалось получить видео с YouTube."


def cache_path(video_id):
    return config.CACHE_DIR / ("yt_%s.json" % video_id)


def cache_get(video_id):
    p = cache_path(video_id)
    if not p.exists():
        return None
    try:
        if time.time() - p.stat().st_mtime > config.CACHE_TTL_HOURS * 3600:
            p.unlink(missing_ok=True)
            return None
        return json.loads(p.read_text(encoding="utf-8"))
    except Exception:
        return None


def cache_put(video_id, data):
    try:
        config.CACHE_DIR.mkdir(parents=True, exist_ok=True)
        cache_path(video_id).write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    except Exception:
        pass


def _run(cmd, timeout=25):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise YTError("unavailable", "yt-dlp timeout")
    except FileNotFoundError:
        raise YTError("unavailable", "yt-dlp not installed on server")
    except Exception as e:
        raise YTError("unavailable", str(e)[:160])


def youtube_info(video_id, use_cache=True):
    video_id = str(video_id or "").strip()
    if not VIDEO_ID_RE.match(video_id):
        raise YTError("unavailable", "Bad YouTube video id")
    if not shutil.which("yt-dlp"):
        raise YTError("unavailable", "yt-dlp is not installed on server")
    if use_cache:
        cached = cache_get(video_id)
        if cached:
            return cached
    if not _JOBS.acquire(blocking=False):
        raise YTError("busy", "Сервер занят — повторите чуть позже.")
    try:
        cmd = [
            "yt-dlp", "--dump-single-json", "--skip-download", "--no-playlist",
            "--no-warnings", "--socket-timeout", "12", "--geo-bypass",
            "--user-agent", config.USER_AGENT,
            "https://www.youtube.com/watch?v=" + video_id,
        ]
        res = _run(cmd, timeout=22)
        if res.returncode != 0:
            code, msg = map_ytdlp_error((res.stderr or "") + "\n" + (res.stdout or ""))
            raise YTError(code, msg)
        try:
            data = json.loads(res.stdout)
        except Exception:
            raise YTError("unavailable", "Bad yt-dlp JSON")
        if data.get("is_live") or data.get("live_status") in ("is_live", "is_upcoming"):
            raise YTError("live", "Прямые трансляции не поддерживаются.")
        duration = float(data.get("duration") or 0)
        if duration > config.MAX_VIDEO_SECONDS:
            raise YTError("too_long", "Видео длиннее лимита сервера (%d с)." % config.MAX_VIDEO_SECONDS)
        info = {
            "ok": True,
            "id": video_id,
            "title": str(data.get("title") or ("Видео " + video_id))[:160],
            "channel": str(data.get("channel") or data.get("uploader") or "—")[:120],
            "duration": duration,
            "webpage_url": "https://www.youtube.com/watch?v=" + video_id,
        }
        cache_put(video_id, info)
        return info
    finally:
        _JOBS.release()


def resolve_stream_source(video_id):
    """Возвращает прямой URL медиапотока (через yt-dlp -g) или бросает YTError."""
    video_id = str(video_id or "").strip()
    if not VIDEO_ID_RE.match(video_id):
        raise YTError("unavailable", "Bad YouTube video id")
    info = youtube_info(video_id)  # проверка лимитов/ошибок + кэш
    if not shutil.which("yt-dlp"):
        raise YTError("unavailable", "yt-dlp is not installed on server")
    if not _JOBS.acquire(blocking=False):
        raise YTError("busy", "Сервер занят — повторите чуть позже.")
    try:
        cmd = [
            "yt-dlp", "-g", "--no-playlist", "--no-warnings", "--socket-timeout", "12",
            "--user-agent", config.USER_AGENT,
            "-f", "best[height<=480][ext=mp4]/best[height<=480]/best",
            "https://www.youtube.com/watch?v=" + video_id,
        ]
        res = _run(cmd, timeout=22)
        if res.returncode != 0:
            code, msg = map_ytdlp_error((res.stderr or "") + "\n" + (res.stdout or ""))
            raise YTError(code, msg)
        lines = [ln.strip() for ln in (res.stdout or "").splitlines() if ln.strip().startswith("http")]
        if not lines:
            raise YTError("unavailable", "yt-dlp did not return a stream URL")
        return lines[0], info
    finally:
        _JOBS.release()
