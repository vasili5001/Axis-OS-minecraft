# -*- coding: utf-8 -*-
"""Настройки Asksis Server (читаются из окружения / .env через docker-compose)."""
import os
from pathlib import Path

BASE_DIR = Path(__file__).resolve().parent
DATA_DIR = Path(os.getenv("ASKSIS_DATA_DIR", str(BASE_DIR / "data")))
UPLOAD_DIR = DATA_DIR / "uploads"
STREAM_DIR = DATA_DIR / "streams"
CACHE_DIR = DATA_DIR / "cache"
CATALOG_DIR = Path(os.getenv("ASKSIS_CATALOG_DIR", str(BASE_DIR / "catalog")))


def _int(name, default, lo=None, hi=None):
    try:
        v = int(os.getenv(name, str(default)))
    except Exception:
        v = default
    if lo is not None and v < lo:
        v = lo
    if hi is not None and v > hi:
        v = hi
    return v


def _float(name, default):
    try:
        return float(os.getenv(name, str(default)))
    except Exception:
        return default


MAX_VIDEO_SECONDS = _int("MAX_VIDEO_SECONDS", 360, 5, 7200)
MAX_UPLOAD_MB = _int("MAX_UPLOAD_MB", 40, 1, 1024)
MAX_CONCURRENT_JOBS = _int("MAX_CONCURRENT_JOBS", 1, 1, 8)
RATE_LIMIT_PER_MIN = _int("RATE_LIMIT_PER_MIN", 120, 1, 100000)
CACHE_TTL_HOURS = _float("CACHE_TTL_HOURS", 24.0)
CACHE_MAX_MB = _int("CACHE_MAX_MB", 500, 16, 100000)
UPLOAD_TTL_HOURS = _float("UPLOAD_TTL_HOURS", 24.0)
STREAM_TTL_HOURS = _float("STREAM_TTL_HOURS", 2.0)
READER_TIMEOUT = _float("READER_TIMEOUT", 8.0)
READER_MAX_BYTES = _int("READER_MAX_BYTES", 2 * 1024 * 1024, 4096, 16 * 1024 * 1024)
SEARCH_PROVIDER = os.getenv("SEARCH_PROVIDER", "wikipedia").strip().lower()
SEARCH_URL = os.getenv("SEARCH_URL", "").strip()
PUBLIC_BASE_URL = os.getenv("PUBLIC_BASE_URL", "").strip().rstrip("/")
USER_AGENT = os.getenv("ASKSIS_USER_AGENT", "AsksisBrowser-AxisOS/1.0 (CC-Tweaked; AsksisServer)")
ALLOW_PRIVATE_URLS = os.getenv("ALLOW_PRIVATE_URLS", "0") == "1"  # только для локальной отладки!


def ensure_dirs():
    for d in (DATA_DIR, UPLOAD_DIR, STREAM_DIR, CACHE_DIR, CATALOG_DIR):
        d.mkdir(parents=True, exist_ok=True)
