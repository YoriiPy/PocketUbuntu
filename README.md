# Pocket Ubuntu 2.0

Локальный Linux-подобный терминал + AI-агент для iOS (IPA, unsigned).

## Что внутри
- Терминал в стиле Ubuntu: вкладки, история, автодополнение, доп. клавиатура, темы, шрифт.
- Реальная файловая система песочницы приложения (Documents/PocketUbuntuRoot): файлы переживают перезапуск.
- Shell: пайпы `|`, редиректы `> >>`, цепочки `&& || ;`, glob `*`, `$HOME`, алиасы.
- Команды: ls cd pwd mkdir rm cp mv cat echo grep find chmod touch head tail wc sort uniq tree du df stat env export history sed awk base64 sha256sum seq test source nano и др.
- Файловый менеджер с редактором, созданием, удалением, ShareLink.
- AI-вкладка: локальный агент-планировщик обычными словами (папки, проекты, поиск, анализ), очередь задач, пауза/стоп, подтверждение опасных команд, память фактов, импорт текста/PDF/скриншотов (OCR Vision).
- BackgroundTasks + уведомления; состояние очереди сохраняется.
- Telegram-бот из 1.0 сохранён (команда `bot`, токен в Keychain).

## Честные ограничения iOS
- Это **не ВМ и не полный Ubuntu**, системного Linux shell на iOS нет.
- Python — встроенный поднабор (print, переменные, арифметика, for range), не CPython.
- git/apt/sqlite — lite-версии; apt не качает бинарники Ubuntu.
- Встроенной LLM уровня ChatGPT нет: локальный агент — детерминированный планировщик. Внешняя OpenAI-совместимая модель подключается в Настройках по желанию (по умолчанию выключена).
- Фон ограничен iOS: BackgroundTasks может отложить работу; задачи возобновляются.

## Сборка
GitHub Actions (macos-15) собирает unsigned IPA. Установка через LiveContainer / sideload-подпись.
