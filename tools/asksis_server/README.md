# Asksis Server (companion backend)

MVP-бэкенд для встроенного браузера **Asksis** (Axis OS / CC: Tweaked). Не устанавливается на компьютер Minecraft:
`install.lua` пропускает `tools/`, а `.gitignore` исключает рабочие данные сервера.

## Что умеет

| Эндпоинт | Назначение |
|---|---|
| `GET /` | тёмная HTML-страница загрузки видео (drag-and-drop, `#ff5000`), выдаёт 4-значный код (`K7M2`) |
| `GET /api/health` | статус, наличие `ffmpeg` / `yt-dlp`, лимиты |
| `GET /api/reader?url=...` | Reader Mode: HTML → **Asksis Page JSON**; строгая SSRF-защита (DNS + проверка каждого redirect) |
| `GET /api/search?q=...&lang=ru` | веб-поиск (fallback — Wikipedia API) |
| `GET /api/youtube/info?id=<11 симв.>` | метаданные YouTube через `yt-dlp` (без cookies), кэш, коды ошибок `blocked/too_long/live/unavailable/rate_limited/busy` |
| `WS /ws/stream?id=...&mode=gpu|term|pocket&w=&h=&fps=&audio=` | поток: JSON-сообщения `meta`, `chunk` (palette-кадры + `.dfpwm` base64), `end`/`error` |
| `GET /api/stream/info?...` + `GET /api/stream/chunk?id=<streamId>&index=N` | резервный порционный HTTP-режим (если `websocketAsync` недоступен) |
| `POST /api/upload` | загрузка `.mp4/.webm/.gif` → конвертация `ffmpeg` → 4-значный код (TTL 24 ч) |
| `GET /api/catalog` | список демо-роликов из `catalog/` |

### Формат потока (`asksis-stream-v1`)

- Кадры: `{"t":"frame","ts":ms,"seq":n,"fmt":"palette","w":72,"h":40,"rows":["0f..", ...]}`
  где каждый символ `0-9a-f` — индекс цвета палитры CC (16 цветов). Для `term/pocket` сервер сразу масштабирует кадр под размеры экрана.
- Звук: `{"t":"audio","ts":ms,"codec":"dfpwm","data":"<base64 .dfpwm 48kHz mono>"}` — клиент декодирует через `cc.audio.dfpwm` и играет через `speaker.playAudio`.
- Чанки по 1 секунде: `{"t":"chunk","index":N,"items":[...],"last":bool}`.
- Клиент (Axis OS) синхронизирует видео и звук по `os.epoch("utc")` с входным буфером 1 с в ОЗУ; на диск Minecraft ничего не пишется.

## Быстрый запуск на Ubuntu VPS

```bash
sudo apt update
sudo apt install -y ffmpeg python3-venv python3-pip curl
# ffmpeg должен быть с поддержкой dfpwm и libx264 (в Ubuntu 22.04+ есть)
ffmpeg -encoders 2>/dev/null | grep -E "dfpwm|libx264"

cd tools/asksis_server
cp .env.example .env
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt
uvicorn app:app --host 0.0.0.0 --port 8080
```

Проверка: `curl http://127.0.0.1:8080/api/health` — должны быть `"ffmpeg": true, "yt_dlp": true`.

### Docker / docker-compose

```bash
cp .env.example .env
docker compose up -d --build
docker compose logs -f asksis
```

`docker-compose.yml` публикует порт только на `127.0.0.1:8080` — наружу ставьте reverse proxy с HTTPS/WSS.

## HTTPS / WSS (обязательно для Minecraft)

CC: Tweaked требует HTTPS для `http.request`/`websocketAsync`. Варианты:

1. **Caddy** (проще всего, авто-сертификат):
   ```
   asksis.example.com {
       reverse_proxy 127.0.0.1:8080
   }
   ```
   В Asksis: `axis://settings` → `BACKEND_URL = https://asksis.example.com`
2. **nginx**: proxy_pass `http://127.0.0.1:8080` с `proxy_http_version 1.1; proxy_set_header Upgrade $http_upgrade; proxy_set_header Connection "upgrade";` для `/ws/stream`.
3. **Cloudflare Tunnel**: `cloudflared tunnel --url http://127.0.0.1:8080` (WebSocket поддерживается).

## yt-dlp: проверка и обновление

YouTube часто меняет защиту — обновляйте `yt-dlp`:

```bash
pip install -U yt-dlp
# или в Docker:
docker compose exec -T asksis pip install -U yt-dlp
```

Диагностика на VPS (без cookies!):

```bash
yt-dlp -F "https://www.youtube.com/watch?v=dQw4w9WgXcQ" | head -20
```

Если видите `Sign in to confirm you're not a bot` / `HTTP Error 403` с IP сервера — это блокировка YouTube. Asksis покажет карточку с объяснением и предложит код загруженного видео (`code:K7M2`) или локальный `/media` в Axis Player. Загрузить своё видео можно на главной странице сервера (`/`).

## Лимиты (`.env`)

| Переменная | По умолчанию | Смысл |
|---|---:|---|
| `MAX_VIDEO_SECONDS` | 360 | максимальная длительность ролика/загрузки |
| `MAX_UPLOAD_MB` | 40 | максимальный размер загружаемого файла |
| `MAX_CONCURRENT_JOBS` | 1 | одновременно yt-dlp/ffmpeg задач |
| `RATE_LIMIT_PER_MIN` | 120 | запросов к `/api/*` с одного IP в минуту |
| `CACHE_TTL_HOURS` | 24 | срок жизни кэша метаданных |
| `CACHE_MAX_MB` | 500 | лимит размера кэша/потоков |
| `UPLOAD_TTL_HOURS` | 24 | автоудаление загруженных видео |
| `STREAM_TTL_HOURS` | 2 | автоудаление подготовленных потоков |

## Безопасность

- `/api/reader` разрешает только `http/https`, резолвит DNS и блокирует приватные/loopback/link-local/служебные IPv4/IPv6, проверяет **каждый redirect** вручную; лимит размера HTML и таймаут.
- `yt-dlp` запускается без личных cookies и без playlist.
- Загрузки проверяются по расширению и размеру, конвертируются в отдельной папке с TTL.
- Для локальной отладки можно `ALLOW_PRIVATE_URLS=1`, но **никогда** не включайте это на публичном VPS.

## Структура

- `app.py` — FastAPI-роуты, WebSocket-поток, HTML-страница загрузки.
- `config.py` — переменные окружения и лимиты.
- `security.py` — SSRF-защита, безопасная загрузка URL, rate limiter.
- `models.py` — белый список блоков Asksis Page JSON.
- `reader.py` — Reader Mode (BeautifulSoup с fallback на html.parser), поиск.
- `youtube.py` — `yt-dlp` метаданные/поток, кэш, коды ошибок.
- `uploader.py` — коды загрузок, конвертация, TTL, каталог.
- `streaming.py` — palette-кадры, `.dfpwm`-аудио, чанки, очистка кэша.
