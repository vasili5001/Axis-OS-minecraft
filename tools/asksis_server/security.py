# -*- coding: utf-8 -*-
"""Безопасность Asksis Server: SSRF-защита, безопасная загрузка URL, rate limit."""
import ipaddress
import socket
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict, deque

import config


class FetchError(Exception):
    def __init__(self, code, message="", status=0):
        super().__init__(message or code)
        self.code = code
        self.message = message or code
        self.status = status


def is_forbidden_ip(ip_str):
    """True для приватных/локальных/служебных адресов (SSRF)."""
    try:
        ip = ipaddress.ip_address(str(ip_str).split("%")[0])
    except ValueError:
        return True
    if config.ALLOW_PRIVATE_URLS:
        return False
    return bool(
        ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_multicast
        or ip.is_reserved or ip.is_unspecified or not ip.is_global
        or (ip.version == 6 and ip.ipv4_mapped is not None and is_forbidden_ip(ip.ipv4_mapped))
    )


def validate_url(url, resolve=True):
    """Проверяет URL: только http/https, без userinfo, DNS-адрес не приватный."""
    if not isinstance(url, str) or not url.strip():
        raise FetchError("bad_url", "Empty URL", 400)
    url = url.strip()
    if len(url) > 2048:
        raise FetchError("bad_url", "URL too long", 400)
    try:
        p = urllib.parse.urlsplit(url)
    except Exception:
        raise FetchError("bad_url", "Malformed URL", 400)
    if p.scheme.lower() not in ("http", "https"):
        raise FetchError("bad_url", "Only http/https allowed", 400)
    if p.username or p.password:
        raise FetchError("bad_url", "Userinfo is not allowed", 400)
    host = p.hostname
    if not host:
        raise FetchError("bad_url", "No host", 400)
    try:
        port = p.port or (443 if p.scheme.lower() == "https" else 80)
    except ValueError:
        raise FetchError("bad_url", "Bad port", 400)
    if port not in (80, 443):
        # разрешаем только стандартные веб-порты (или явно указанный 8080/8443 в dev)
        if not config.ALLOW_PRIVATE_URLS:
            raise FetchError("bad_url", "Port not allowed", 400)
    if resolve and not config.ALLOW_PRIVATE_URLS:
        try:
            infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
        except socket.gaierror:
            raise FetchError("dns_error", "DNS resolve failed", 502)
        if not infos:
            raise FetchError("dns_error", "DNS resolve failed", 502)
        for fam, _, _, _, sockaddr in infos:
            addr = sockaddr[0]
            if is_forbidden_ip(addr):
                raise FetchError("blocked_host", "Private/local address is blocked (SSRF)", 403)
    elif config.ALLOW_PRIVATE_URLS:
        try:
            infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
            for _, _, _, _, sockaddr in infos:
                if not config.ALLOW_PRIVATE_URLS and is_forbidden_ip(sockaddr[0]):
                    raise FetchError("blocked_host", "Private/local address is blocked", 403)
        except socket.gaierror:
            raise FetchError("dns_error", "DNS resolve failed", 502)
    return urllib.parse.urlunsplit((p.scheme.lower(), p.netloc, p.path or "/", p.query, ""))


class _SafeRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        newurl = urllib.parse.urljoin(req.full_url, newurl)
        safe = validate_url(newurl, resolve=True)  # каждый redirect проверяется заново
        return super().redirect_request(req, fp, code, msg, headers, safe)


def safe_fetch(url, timeout=None, max_bytes=None, max_redirects=5):
    """GET с ручной проверкой redirect'ов и лимитом размера. Возвращает (final_url, bytes, content_type)."""
    timeout = timeout or config.READER_TIMEOUT
    max_bytes = max_bytes or config.READER_MAX_BYTES
    current = validate_url(url, resolve=True)
    opener = urllib.request.build_opener(_SafeRedirectHandler())
    req = urllib.request.Request(current, headers={
        "User-Agent": config.USER_AGENT,
        "Accept": "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.5",
        "Accept-Language": "ru,en;q=0.8",
    })
    try:
        with opener.open(req, timeout=timeout) as resp:
            final_url = validate_url(resp.geturl() or current, resolve=True)
            ctype = resp.headers.get("Content-Type", "")
            chunks, total = [], 0
            while True:
                piece = resp.read(65536)
                if not piece:
                    break
                total += len(piece)
                if total > max_bytes:
                    raise FetchError("too_large", "Response too large", 413)
                chunks.append(piece)
            return final_url, b"".join(chunks), ctype
    except FetchError:
        raise
    except urllib.error.HTTPError as e:
        raise FetchError("http_error", "HTTP %s" % e.code, int(e.code or 502))
    except urllib.error.URLError as e:
        reason = str(getattr(e, "reason", e))
        if "timed out" in reason.lower():
            raise FetchError("timeout", "Request timeout", 504)
        raise FetchError("network_error", reason[:200], 502)
    except socket.timeout:
        raise FetchError("timeout", "Request timeout", 504)
    except Exception as e:
        raise FetchError("network_error", str(e)[:200], 502)


class RateLimiter:
    """Простой in-memory лимитер запросов на IP (скользящее окно 60 с)."""

    def __init__(self, per_minute):
        self.limit = max(1, int(per_minute))
        self.hits = defaultdict(deque)

    def allow(self, key, now=None):
        now = time.monotonic() if now is None else now
        q = self.hits[key]
        while q and now - q[0] > 60.0:
            q.popleft()
        if len(q) >= self.limit:
            return False
        q.append(now)
        if len(self.hits) > 4096:
            self._cleanup(now)
        return True

    def _cleanup(self, now):
        for k in list(self.hits.keys()):
            q = self.hits[k]
            while q and now - q[0] > 60.0:
                q.popleft()
            if not q:
                del self.hits[k]


def client_key(request):
    fwd = request.headers.get("x-forwarded-for", "") if hasattr(request, "headers") else ""
    if fwd:
        return fwd.split(",")[0].strip()
    return getattr(getattr(request, "client", None), "host", "unknown") or "unknown"


def error_payload(code, message, status=400):
    return {"ok": False, "code": code, "error": message or code, "status": status}
