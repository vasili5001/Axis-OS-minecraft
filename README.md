# Axis OS 1.1 (minecraft)

**Axis OS** — кастомная операционная система для компьютеров **CC: Tweaked** (Minecraft).
Работает в трёх режимах:

- **GPU-режим** (`gpuBackend`) — тёмная тема, оранжевый акцент, скругления и пиксельные спрайты;
- **обычные мониторы и терминалы** (`termBackend`), включая широкие мониторы;
- **Pocket Computer** — компактная вёрстка 26×20 без обрезки элементов.

В состав входят: **Asksis** (браузер и навигатор: Wikipedia, Reader, YouTube/аудио-потоки, Rednet Web, погода, офлайн-инструменты и Dino), Chess (движок AxisFish, игра по модему, PGN-партии), **Axion** (оригинальная игра с падающими блоками: стакан 10×18, три цветовых режима Accent / White / Palette, рекорд в `/axis/data/axion.cfg`), PhotoCraft с печатью на `printer`, Player (видео и музыка), **Redstone Persistence** (автосохранение и восстановление выходов всех 6 сторон редстоуна, analog + bundled), Store, Minions, Chat, файловый менеджер, Notes, настройки и другие приложения. Экран загрузки — шестиугольный индикатор (гексагон) вокруг логотипа `</>`.

В `termBackend` и Pocket Computer (ISO-8859-1) весь текст проходит через `axis/core/term_text.lua`: кириллица автоматически транслитерируется в читаемый ASCII, Unicode-символы заменяются безопасными аналогами; в GPU-режиме настоящая кириллица выводится штатным шрифтом. Шахматные фигуры в termBackend/Pocket — 1-символьные ASCII (`K Q R B N P` белые, `k q r b n p` чёрные).

Вставка текста разделена: **Ctrl+V** вставляет внутренний буфер обмена Axis OS (то, что скопировано внутри ОС через Ctrl+C/X), **Ctrl+Shift+V** — реальный системный буфер Windows/Linux через событие `paste`; авто-событие `paste` от клиента после Ctrl+V игнорируется. Текст очищается от `\r`/`\0`, в однострочных полях `\n` заменяется пробелом, лимит вставки — 1024 символа.

> **Asksis Server** (компаньон-бэкенд для Reader / YouTube-потоков / загрузки видео / веб-поиска) лежит в `tools/asksis_server/` и **не устанавливается** на компьютер Minecraft (`install.lua` пропускает `tools/`). Инструкция: `tools/asksis_server/README.md`. Пользовательские данные Asksis (`/axis/asksis/`, `/notes/`) ограничены 48 KB и создаются на самом компьютере.

## Быстрая установка в Minecraft (CC: Tweaked)

Включите компьютер в игре и выполните в оболочке CraftOS:

**Полная установка:**

```
wget run https://raw.githubusercontent.com/vasili5001/Axis-OS-minecraft/main/install.lua
```

**Облегчённая установка** (если мало места на диске — без `videos/` и `media/`):

```
wget run https://raw.githubusercontent.com/vasili5001/Axis-OS-minecraft/main/install.lua --lite
```

**Обновление с сохранением настроек и пользовательских файлов:**

```
wget run https://raw.githubusercontent.com/vasili5001/Axis-OS-minecraft/main/install.lua --keep-data
```

Флаги можно комбинировать: `... install.lua --lite --keep-data`. Справка: `... install.lua --help`.

**Скачать архивом (ZIP):**
https://github.com/vasili5001/Axis-OS-minecraft/archive/refs/heads/main.zip

## Требования

- **HTTP включён** в конфиге CC: Tweaked: в `computercraft-server.toml` (папка `serverconfig` мира или `config` для одиночной игры) должно быть `http.enabled = true`. Если заданы ограничения `http.rules`, разрешите `api.github.com` и `raw.githubusercontent.com`.
- **Репозиторий `Public`** — установка без токена. Если репозиторий `Private`, установщик при запуске попросит GitHub-токен: ввод скрыт (`read("*")`), токен передаётся только в заголовке `Authorization: Bearer ...`, хранится в памяти и **никогда не записывается на диск**.

## Что делает установщик

- Получает дерево файлов через GitHub API (`/repos/vasili5001/Axis-OS-minecraft/git/trees/main?recursive=1`) и скачивает каждый файл в бинарном режиме с `raw.githubusercontent.com`, корректно кодируя сегменты пути (пробелы, `+`, спецсимволы, кириллица).
- Создаёт недостающие папки, проверяет свободное место (`fs.getFreeSpace("/")`) и пропускает не помещающиеся файлы с понятным сообщением, не прерывая установку.
- Пропускает служебные пути репозитория: `.git*`, `README.md`, `LICENSE*`, `tools/`, `__pycache__/`, `*.pyc`, сам `install.lua`.
- Показывает прогресс и итог (`скачано / пропущено / ошибок`). При ошибках (HTTP выключен, 404/401/403, лимит запросов GitHub API, сбой записи) выводит причину и **не** перезагружает компьютер. Без ошибок предлагает перезагрузку: `Enter` — перезагрузить, `n` — остаться в CraftOS.
- `--lite` — не скачивает `videos/` и `media/` (экономия ~14,85 МБ).
- `--keep-data` — не перезаписывает существующие пользовательские файлы: `axis/config.json`, `axis/apps.json`, `axis/media.json`, `axis/config.cfg`, `axis/chess.cfg`, `axis/locale.json`, `axis/chat_*.json`, `images/player_frame.pcimg`, `downloads/`, `apps/`, `media/`, `.trash/`.

## Размер и лимит диска

| Вариант | Файлов | Размер |
|---|---:|---:|
| Полная установка | 55 | ~16,99 МБ (16,21 МиБ) |
| `--lite` (без `videos/` и `media/`) | 52 | ~2,15 МБ (2,05 МиБ) |

Стандартный лимит компьютера в CC: Tweaked — **1 000 000 байт** (`computer_space_limit = 1000000` в `computercraft-server.toml`). Полная установка в него не помещается (основной объём — два демо-видео по ~7,4 МБ в `videos/` и `media/`, `startup.lua` ~0,77 МиБ и модули `axis/` ~1,24 МиБ, включая Asksis ~0,29 МиБ, Axion ~0,03 МиБ и Redstone Persistence ~0,02 МиБ). Для `--lite` (~2,15 МБ) также увеличьте `computer_space_limit` — например, до `2300000` (для полной установки нужно ~17–18 МБ).

## Структура

- `startup.lua` — точка входа ОС; `axis/` — модули и приложения; `axis/apps/asksis*.lua` — браузер Asksis; `axis/axion.lua` — игра Axion; `axis/core/redstone_state.lua` — Redstone Persistence; `axis/core/term_text.lua` — ASCII-транслит для termBackend/Pocket; `images/`, `media/`, `videos/`, `store/` — ресурсы, медиа и демо-приложения Store.
- Redstone Persistence хранит состояние в `/axis/data/redstone_state.tbl` (~350 байт): все 6 сторон (`analog` 0..15 и `bundled` 0..65535), `autoRestore`/`restoreBundled`, `inSide`/`outSide`. Выходы восстанавливаются при старте, сохраняются при изменениях (debounce 0.2 с) и перед `reboot`/`shutdown`. Аварийный сброс в AXIS SHELL: `rsreset` (обнулить все выходы) или `rsreset off` (обнулить и отключить авто-восстановление); статус — `rsstate`.
- `tools/asksis_server/` — серверный скелет FastAPI (не устанавливается на CC), `tools/rednet_site_example.lua` — пример rednet-сайта (`rednet://ID/`).
- PGN-партии Chess сохраняются в `/downloads/chess/` (хранится до 15 файлов), открываются в Notes и видны в файловом менеджере.
- Пользовательские настройки и данные создаются на компьютере при работе ОС и не входят в репозиторий (`*.cfg`, `axis/locale.json`, `axis/chat_*.json`, `downloads/`, `apps/`, `.trash/` и др. — см. `.gitignore`).

## Лицензия и обратная связь

Исходники распространяются как есть; замечания и предложения — через Issues репозитория `vasili5001/Axis-OS-minecraft`.
