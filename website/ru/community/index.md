# Сообщество Zilt

Сообщество Zilt целиком живёт на **GitHub**: не нужно заводить дополнительные учётные записи или вступать в закрытые чаты, а все полезные вопросы и ответы остаются публичными и находятся поисковиками.

👉 **Площадка сообщества**: [github.com/WindChenhy/zilt/discussions](https://github.com/WindChenhy/zilt/discussions)

Писать можно на **русском** или **английском** языке.

## 1. Разделы

| Раздел | Ссылка | Что туда писать |
|---|---|---|
| 📣 Announcements | [Объявления](https://github.com/WindChenhy/zilt/discussions/categories/announcements) | Примечания к релизам, изменения дорожной карты, правила ([приветственная тема](https://github.com/WindChenhy/zilt/discussions/1)) |
| 🙋 Q&A | [Вопросы и ответы](https://github.com/WindChenhy/zilt/discussions/categories/q-a) | Установка окружения, работа с API, ошибки. После решения нажимайте **Mark as answer** |
| 💡 Ideas | [Идеи](https://github.com/WindChenhy/zilt/discussions/categories/ideas) | Идеи функций, обсуждение дизайна API и открытые RFC |
| 🎨 Show and tell | [Покажи своё](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) | Покажите приложения, созданные на Zilt (скриншоты и ссылки приветствуются) |
| 🗳️ Polls | [Опросы](https://github.com/WindChenhy/zilt/discussions/categories/polls) | Голосования сообщества о приоритетах разработки |
| 💬 General | [Общее](https://github.com/WindChenhy/zilt/discussions/categories/general) | Знакомство и свободное общение |

## 2. Как получить быстрый ответ

Сейчас проект поддерживает один разработчик (solo, в свободное время). Чем полнее описание, тем быстрее находится решение. Укажите, пожалуйста:

1. **Версию Zig** (`zig version`, сейчас `0.17.1`) и **версию / коммит Zilt**.
2. **ОС, на которой собираете**, и **целевую платформу**.
3. **Полный вывод `zilt doctor`** (внутри репозитория — `zig build doctor`).
4. **Минимальный пример воспроизведения** (лучше всего — ссылка на небольшой репозиторий на GitHub).
5. **Ожидаемое и фактическое поведение** с полным текстом ошибки без сокращений.

## 3. Issues, безопасность и участие

- **Подтверждённые ошибки**: [Новый Issue](https://github.com/WindChenhy/zilt/issues/new/choose) → форма Bug (метка `bug` ставится автоматически).
- **Новые функции**: форма Feature для чётко сформулированных задач; неоформленные мысли сначала обсуждайте в Ideas.
- **Уязвимости безопасности**: **никогда не публикуйте открыто.** Сообщайте через [приватные Security Advisories](https://github.com/WindChenhy/zilt/security/advisories/new).
- **Простые задачи для старта**: [метка `good first issue`](https://github.com/WindChenhy/zilt/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22).
- **Руководство для участников**: [CONTRIBUTING.md](https://github.com/WindChenhy/zilt/blob/main/CONTRIBUTING.md) · [ROADMAP.md](https://github.com/WindChenhy/zilt/blob/main/docs/ROADMAP.md).

## 4. Помочь с переводом

Сайт собран на VitePress, его исходники лежат в каталоге `website/`. По ссылке **Edit this page on GitHub** внизу страницы можно исправить перевод. Чтобы добавить перевод углублённой страницы, создайте файл `website/ru/guide/<slug>.md` и в `website/.vitepress/config.mts` замените для русского раздела соответствующую строку бокового меню с пометкой `(English)` на локальную ссылку. После слияния в `main` сайт публикуется автоматически примерно за 30 секунд.
