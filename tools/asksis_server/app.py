# -*- coding: utf-8 -*-
"""Asksis Server — MVP-бэкенд для встроенного браузера Asksis (Axis OS / CC: Tweaked).

Запуск: uvicorn app:app --host 0.0.0.0 --port 8080   (см. README.md)
Эндпоинты:
  GET  /                      HTML-страница загрузки видео (тёмная тема + #ff5000)
  GET  /api/health            статус, ffmpeg/yt-dlp, лимиты
  GET  /api/reader?url=...    Reader Mode -> Asksis Page JSON (SSRF-защита)
  GET  /api/search?q=&lang=   веб-поиск (Wikipedia fallback)
  GET  /api/youtube/info?id=  метаданные YouTube (yt-dlp, кэш, коды ошибок)
  GET  /api/stream/info?id=&mode=&w=&h=&fps=&audio=
  GET  /api/stream/chunk?id=<streamId>&index=N
  WS   /ws/stream?id=&mode=&w=&h=&fps=&audio=
  POST /api/upload            загрузка .mp4/.webm/.gif -> код K7M2
  GET  /api/catalog           демо-ролики из catalog/
"""
import asyncio
import json
import os
import re
import time
from typing import Optional

from fastapi import FastAPI, File, Request, UploadFile, WebSocket, WebSocketDisconnect
from fastapi.responses import HTMLResponse, JSONResponse

import config
import models
import reader
import security
import streaming
import uploader
import youtube as yt

app = FastAPI(title="Asksis Server", version="1.0")
RATE = security.RateLimiter(config.RATE_LIMIT_PER_MIN)


@app.on_event("startup")
async def _startup():
    config.ensure_dirs()
    uploader.cleanup_uploads()
    streaming.cleanup_streams()


@app.middleware("http")
async def _ratelimit_mw(request: Request, call_next):
    path = request.url.path or "/"
    if path.startswith("/api/") and path != "/api/health":
        if not RATE.allow(security.client_key(request)):
            return JSONResponse(status_code=429, content=security.error_payload("rate_limited", "Слишком много запросов (rate limit)", 429))
    return await call_next(request)


def _err(exc, status=None):
    if isinstance(exc, security.FetchError):
        return JSONResponse(status_code=exc.status or 400, content=security.error_payload(exc.code, exc.message, exc.status or 400))
    if isinstance(exc, streaming.StreamError):
        return JSONResponse(status_code=exc.status or 400, content=security.error_payload(exc.code, exc.message, exc.status or 400))
    if isinstance(exc, uploader.UploadError):
        return JSONResponse(status_code=exc.status or 400, content=security.error_payload(exc.code, exc.message, exc.status or 400))
    if isinstance(exc, yt.YTError):
        st = 403 if exc.code == "blocked" else (503 if exc.code == "busy" else 400)
        return JSONResponse(status_code=st, content=security.error_payload(exc.code, exc.message, st))
    return JSONResponse(status_code=status or 500, content=security.error_payload("server_error", str(exc)[:200], status or 500))


@app.get("/api/health")
def api_health():
    config.ensure_dirs()
    b = yt.binaries()
    return {
        "ok": True, "name": "asksis-server", "version": app.version,
        "ffmpeg": b["ffmpeg"], "yt_dlp": b["yt_dlp"],
        "limits": {
            "max_video_seconds": config.MAX_VIDEO_SECONDS, "max_upload_mb": config.MAX_UPLOAD_MB,
            "max_concurrent_jobs": config.MAX_CONCURRENT_JOBS, "rate_limit_per_min": config.RATE_LIMIT_PER_MIN,
            "cache_ttl_hours": config.CACHE_TTL_HOURS, "cache_max_mb": config.CACHE_MAX_MB,
        },
        "format": "asksis-stream-v1", "page_format": "Asksis Page JSON",
        "time": int(time.time()),
    }


@app.get("/api/reader")
def api_reader(url: str):
    try:
        return reader.reader_page(url)
    except Exception as e:
        return _err(e)


@app.get("/api/search")
def api_search(q: str = "", lang: str = "ru"):
    try:
        return reader.search_page(q, lang)
    except Exception as e:
        return _err(e)


@app.get("/api/youtube/info")
def api_youtube_info(id: str):
    try:
        info = yt.youtube_info(id)
        return info
    except Exception as e:
        return _err(e)


def _int_param(v, default):
    try:
        return int(v)
    except Exception:
        return default


@app.get("/api/stream/info")
def api_stream_info(id: str, mode: str = "gpu", w: str = "72", h: str = "40", fps: str = "10",
                    audio: str = "1", video: str = "1", code: Optional[str] = None, yt: Optional[str] = None):
    try:
        if code:
            return streaming.stream_info(code, mode, _int_param(w, 72), _int_param(h, 40), _int_param(fps, 10), _int_param(audio, 1), _int_param(video, 1), is_code=True)
        target = yt or id
        return streaming.stream_info(target, mode, _int_param(w, 72), _int_param(h, 40), _int_param(fps, 10), _int_param(audio, 1), _int_param(video, 1))
    except Exception as e:
        return _err(e)


@app.get("/api/stream/chunk")
def api_stream_chunk(id: str, index: str = "0", mode: str = "gpu", w: str = "72", h: str = "40",
                     fps: str = "10", audio: str = "1", video: str = "1", code: Optional[str] = None, yt: Optional[str] = None):
    try:
        # id может быть streamId (token), либо исходным кодом/ID — тогда готовим поток на лету
        if re.match(r"^[a-f0-9]{8,32}$", id or ""):
            return streaming.read_chunk(id, index)
        info = api_stream_info(id, mode, w, h, fps, audio, video, code, yt)
        if isinstance(info, JSONResponse):
            return info
        if isinstance(info, dict) and info.get("ok"):
            return streaming.read_chunk(info["streamId"], index)
        return info
    except Exception as e:
        return _err(e)


@app.websocket("/ws/stream")
async def ws_stream(ws: WebSocket):
    q = ws.query_params
    item_id = str(q.get("id", "") or "")
    mode = str(q.get("mode", "gpu") or "gpu")
    w = _int_param(q.get("w"), 72); h = _int_param(q.get("h"), 40); fps = _int_param(q.get("fps"), 10)
    audio = _int_param(q.get("audio"), 1)
    video = _int_param(q.get("video"), 1)
    is_code = bool(q.get("code"))
    if q.get("yt") and not is_code:
        item_id = str(q.get("yt"))
    await ws.accept()
    try:
        loop = asyncio.get_event_loop()
        info = await loop.run_in_executor(None, lambda: streaming.stream_info(item_id, mode, w, h, fps, audio, video, is_code=is_code))
    except Exception as e:
        code = getattr(e, "code", "server_error")
        msg = getattr(e, "message", str(e))
        try:
            await ws.send_text(json.dumps({"t": "error", "code": code, "message": msg}, ensure_ascii=False))
            await ws.close()
        except Exception:
            pass
        return
    try:
        await ws.send_text(json.dumps({"t": "meta", "id": info.get("id"), "title": info.get("title"),
                                       "channel": info.get("channel"), "duration": info.get("duration"),
                                       "w": info.get("w"), "h": info.get("h"), "fps": info.get("fps"),
                                       "format": info.get("format")}, ensure_ascii=False))
        start = time.monotonic()
        nchunks = int(info.get("chunks", 0))
        lead = 1.3
        for ci in range(nchunks):
            # придерживаемся темпа: отправляем чанк не раньше чем за 1.3 с до его времени
            while True:
                target = ci - lead
                if target <= 0 or (time.monotonic() - start) >= target:
                    break
                await asyncio.sleep(0.05)
            chunk = streaming.read_chunk(info["streamId"], ci)
            await ws.send_text(json.dumps(chunk, ensure_ascii=False))
        await ws.send_text(json.dumps({"t": "end"}))
        await asyncio.sleep(0.2)
        await ws.close()
    except WebSocketDisconnect:
        return
    except Exception:
        try:
            await ws.send_text(json.dumps({"t": "error", "code": "stream_error", "message": "Stream failed"}))
            await ws.close()
        except Exception:
            pass


@app.post("/api/upload")
async def api_upload(request: Request, file: UploadFile = File(...)):
    try:
        name = os.path.basename(file.filename or "upload.mp4")
        ext = os.path.splitext(name)[1].lower()
        if ext not in (".mp4", ".webm", ".gif", ".mkv", ".mov"):
            return JSONResponse(status_code=400, content=security.error_payload("bad_file", "Разрешены .mp4/.webm/.gif", 400))
        config.ensure_dirs()
        limit = config.MAX_UPLOAD_MB * 1024 * 1024
        tmp = config.UPLOAD_DIR / ("upload_%d_%d%s" % (int(time.time() * 1000), os.getpid(), ext))
        size = 0
        try:
            with tmp.open("wb") as f:
                while True:
                    piece = await file.read(1024 * 1024)
                    if not piece:
                        break
                    size += len(piece)
                    if size > limit:
                        f.close()
                        tmp.unlink(missing_ok=True)
                        return JSONResponse(status_code=413, content=security.error_payload("too_large", "Файл больше %d МБ" % config.MAX_UPLOAD_MB, 413))
                    f.write(piece)
        finally:
            await file.close()
        reg = uploader.load_registry()
        code = uploader.new_code(reg)
        loop = asyncio.get_event_loop()
        meta = await loop.run_in_executor(None, lambda: uploader.register_upload(code, tmp, name))
        page = (config.PUBLIC_BASE_URL + "/") if config.PUBLIC_BASE_URL else "/"
        return {"ok": True, "code": meta["code"], "title": meta["title"], "duration": meta["duration"], "upload_page": page}
    except Exception as e:
        return _err(e)


@app.get("/api/catalog")
def api_catalog():
    items = uploader.catalog_list()
    return {"ok": True, "items": items}


UPLOAD_HTML = r"""<!doctype html>
<html lang="ru"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Asksis Server — загрузка видео</title>
<style>
:root{--bg:#0b0a0c;--panel:#191416;--card:#21191a;--line:#43322e;--fg:#f6f1ee;--muted:#b4a6a2;--accent:#ff5000}
*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--fg);font-family:system-ui,Segoe UI,Arial,sans-serif}
.wrap{max-width:760px;margin:0 auto;padding:32px 20px 60px}
header{display:flex;align-items:center;gap:14px;margin-bottom:8px}
.logo{width:38px;height:38px;border-radius:12px;background:var(--accent);display:grid;place-items:center;color:#0b0a0c;font-weight:800;font-size:20px}
h1{font-size:26px;margin:0}.sub{color:var(--muted);margin:6px 0 24px}
.drop{border:2px dashed var(--line);border-radius:18px;background:var(--panel);padding:38px 20px;text-align:center;transition:.15s}
.drop.hover{border-color:var(--accent);background:var(--card)}
.drop h2{margin:0 0 8px;font-size:20px}.drop p{color:var(--muted);margin:4px 0}
.btn{display:inline-block;margin-top:16px;background:var(--accent);color:#0b0a0c;border:0;border-radius:12px;padding:12px 22px;font-weight:700;font-size:15px;cursor:pointer}
.btn:disabled{opacity:.5;cursor:default}
.bar{height:8px;background:var(--card);border-radius:99px;overflow:hidden;margin-top:18px;display:none}
.bar>i{display:block;height:100%;width:0;background:var(--accent);transition:width .15s}
.card{margin-top:22px;background:var(--panel);border:1px solid var(--line);border-radius:16px;padding:20px;display:none}
.code{font-size:42px;letter-spacing:10px;font-weight:800;color:var(--accent);margin:8px 0}
.mono{font-family:ui-monospace,Consolas,monospace;color:var(--muted);word-break:break-all}
.err{color:#ff7b6e}
footer{margin-top:30px;color:var(--muted);font-size:13px;line-height:1.6}
kbd{background:var(--card);border:1px solid var(--line);border-radius:6px;padding:1px 7px}
</style></head><body><div class="wrap">
<header><div class="logo">&lt;/&gt;</div><div><h1>Asksis Server</h1></div></header>
<div class="sub">Загрузите короткое видео (.mp4 / .webm / .gif) — сервер сконвертирует его и выдаст 4-значный код для браузера Asksis на CC: Tweaked. Файлы автоматически удаляются по TTL.</div>
<div class="drop" id="drop">
  <h2>Перетащите видео сюда</h2>
  <p>или выберите файл · до <span id="maxmb">40</span> МБ · без .bat и лишних программ</p>
  <input id="file" type="file" accept="video/mp4,video/webm,image/gif,video/x-matroska" hidden>
  <button class="btn" id="pick" type="button">Выбрать файл</button>
  <div class="bar" id="bar"><i id="prog"></i></div>
</div>
<div class="card" id="result"></div>
<footer>
  В Asksis введите <kbd>code:XXXX</kbd> в омнибоксе или откройте <kbd>axis://youtube</kbd> и введите код в поле.<br>
  Проверка сервера: <span class="mono">/api/health</span> · API: <span class="mono">/api/reader</span>, <span class="mono">/api/search</span>, <span class="mono">/api/youtube/info</span>, <span class="mono">/api/stream/info</span>, <span class="mono">/ws/stream</span>
</footer>
</div>
<script>
const drop=document.getElementById('drop'),file=document.getElementById('file'),pick=document.getElementById('pick'),
 bar=document.getElementById('bar'),prog=document.getElementById('prog'),res=document.getElementById('result');
pick.onclick=()=>file.click(); drop.onclick=e=>{if(e.target===drop)file.click()};
['dragenter','dragover'].forEach(ev=>drop.addEventListener(ev,e=>{e.preventDefault();drop.classList.add('hover')}));
['dragleave','drop'].forEach(ev=>drop.addEventListener(ev,e=>{e.preventDefault();drop.classList.remove('hover')}));
drop.addEventListener('drop',e=>{if(e.dataTransfer.files.length)upload(e.dataTransfer.files[0])});
file.onchange=()=>{if(file.files.length)upload(file.files[0])};
function showErr(t){res.style.display='block';res.innerHTML='<b class="err">Ошибка:</b> '+t}
async function upload(f){
  res.style.display='none'; bar.style.display='block'; prog.style.width='0%'; pick.disabled=true;
  const fd=new FormData(); fd.append('file',f);
  try{
    const xhr=new XMLHttpRequest(); xhr.open('POST','/api/upload');
    xhr.upload.onprogress=e=>{if(e.lengthComputable)prog.style.width=Math.round(e.loaded/e.total*100)+'%'};
    xhr.onload=()=>{pick.disabled=false;bar.style.display='none';
      let d={}; try{d=JSON.parse(xhr.responseText||'{}')}catch(_){}
      if(xhr.status===200&&d.ok){res.style.display='block';res.innerHTML='<div>Видео готово! Введите код в Asksis:</div><div class="code">'+d.code+'</div><div class="mono">В омнибоксе: code:'+d.code+' · axis://youtube → поле кода</div><div class="mono">'+d.title+'</div>';}
      else showErr((d.error||d.detail||('HTTP '+xhr.status)));
    };
    xhr.onerror=()=>{pick.disabled=false;bar.style.display='none';showErr('Сеть недоступна')};
    xhr.send(fd);
  }catch(e){pick.disabled=false;bar.style.display='none';showErr(String(e))}
}
fetch('/api/health').then(r=>r.json()).then(d=>{if(d.limits)document.getElementById('maxmb').textContent=d.limits.max_upload_mb}).catch(()=>{});
</script></body></html>"""


@app.get("/", response_class=HTMLResponse)
def index():
    return HTMLResponse(UPLOAD_HTML)
