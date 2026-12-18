Папка для видео Axis («Видео» в Файлах, путь /videos).

Положите сюда файлы .mp4, .mkv, .webm, .avi, .mov, .m4v или .ts
(можно копировать прямо в эту папку на компьютере или через Файлы).

Сервер axis_media_server.py (start_server.bat) читает её автоматически:
  * WebSocket ws://127.0.0.1:8765 — поток JPEG+звук (вкладка Stream);
  * HTTP http://127.0.0.1:8080/api/videos — список видео и раздача /videos/<name>
    (вкладка Stream: библиотека HTTP; вкладка Displays: отправка URL на WATERFrAMES).

После запуска сервера видео появляются в приложении «Видео» (Video / Media Player).
Если httpUrl в axis/media.json не задан, HTTP-библиотека отключена и доступны
локальные файлы этой папки. При ошибке Domain not permitted разрешите домен
в computercraft-server.toml → http.rules.
