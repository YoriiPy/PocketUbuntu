# Pocket Ubuntu 4.0.1 🐧

Локальный Linux-терминал для iPhone (iOS 17+, unsigned IPA, установка через
LiveContainer / sideload). Версия 4.0.1 — настоящее ядро Linux: вкладка **Linux** запускает Alpine
Linux aarch64 в QEMU (dual TCI без JIT / JIT через StikDebug legacy.js),
serial shell, apk с настоящими ELF внутри гостя, NAT, SSH 127.0.0.1:2222,
диск 2 ГБ с сохранением. Плюс настоящие git, Python и интернет в терминале.

## ✅ Что настоящее

- **Git — настоящий libgit2** (тот же движок, что в GitHub Desktop):
  `git clone https://github.com/user/repo`, `init`, `status`, `add`,
  `commit`, `log`, `diff`, `branch`, `checkout/switch`, `remote`,
  `fetch`, `pull` (fast-forward), `push`, `config`, `tag`, `stash`,
  `reset`, `restore`, `show`, `rev-parse`. HTTPS + SSH-транспорт
  (libssh2). Приватный push: `export GITHUB_TOKEN=...` — токен не
  пишется в `.git/config`.
- **Python — настоящий CPython 3.13** (BeeWare Python-Apple-support,
  `Python.xcframework` + stdlib в бандле): `python3 --version`,
  `python3 -c "..."`, `python3 файл.py`, `python3 -m pip ...`.
  Встроены модули `sqlite3`, `ssl`, `socket`, `hashlib`, `json` и др.
- **Интернет — настоящий**: `curl` (`-I -i -o -O -H -d -X -u -f`),
  `wget`, `ping` (TCP-проба :443, ICMP в песочнице iOS недоступен),
  `nslookup`, `host`, `dig` (DNS-over-HTTPS), `nc хост порт`.
- **pip — настоящий PyPI**: `pip install requests` ставит чистые
  (pure-python) wheel в `~/.local/lib/python3.13/site-packages`.
  Пакеты с нативным кодом (numpy и т.п.) на iOS не соберутся.
- **apk — настоящий репозиторий Alpine** v3.21 aarch64:
  `apk update`, `apk search`, `apk add` скачивает и распаковывает
  пакет в `~/alpine-root`. ELF-бинарники внутри на iOS не запустятся
  без виртуальной машины — скрипты и данные на месте.
- **apt** честно показывает настоящий индекс Ubuntu ports, но .deb
  на iOS не запустится (нет ядра Linux и glibc).
- **sqlite3** — настоящий SQL через CPython `sqlite3`.
- **Архивы**: `unzip`, `tar xzf`, `gunzip`, `jq`.
- Файловая система — реальная, `Documents/PocketUbuntuRoot`, переживает
  перезапуск. Shell: пайпы, редиректы, `&& || ;`, glob, алиасы, env.
  Команды выполняются вне главного потока — UI не замерзает на сети.
- Терминал: 5 тем, вкладки, история, автодополнение, доп. клавиатура.
- Локальный AI-агент: «склонируй https://github.com/...», «установи
  requests», «скачай https://...», папки/проекты/поиск, очередь задач,
  подтверждение опасных команд, память. Это детерминированный
  планировщик, не встроенная LLM; внешняя OpenAI-совместимая модель
  подключается в Настройках по желанию.
- Telegram-бот: long-polling, пока приложение открыто, токен в Keychain.

## ⚠️ Честные потолки iOS

- Это **не виртуальная машина и не ядро Linux**. Ubuntu-бинарники,
  `apt install` с запуском программ, `fork/exec` чужих ELF на iOS
  невозможны для обычного приложения.
- Настоящее ядро Linux на iPhone — отдельный режим **LinovaVM**
  (QEMU aarch64 + Alpine + XFCE, dual JIT/TCI). Команда `linux`
  в терминале объясняет режимы. Слияние QEMU в PocketUbuntu пока не
  сделано: первый кадр/XFCE LinovaVM на устройстве ещё не подтверждён,
  а IPA вырос бы примерно до 55 МБ.
- `ssh`/`scp` как отдельный клиент в эту сборку не встроен; git по
  SSH-транспорту работает через libssh2.
- Фон iOS замораживает приложение: бот и долгие задачи живут, пока
  экран открыт (BackgroundTasks — только короткие окна).
- Python: C-расширения из `lib-dynload` не подгружаются (ограничение
  подписи iOS), работают встроенные в CPython модули и чистый Python.

## Сборка

GitHub Actions (`macos-26`): скачивает CPython 3.13 iOS support
(BeeWare, релиз `3.13-b10`), собирает unsigned IPA. Зависимость
libgit2 — SwiftPM `danielctull-forks/swift-libgit2` (trait `libssh2`).

Bundle ID `com.pocket.ubuntu` — обновление поверх сохраняет данные.
