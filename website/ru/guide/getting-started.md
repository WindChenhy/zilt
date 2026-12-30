# Быстрый старт

В этом руководстве вы создадите и запустите первое приложение на Zilt из исходного кода. Проекты Zilt создаются в **автономном (vendored) формате**: генератор копирует исходники фреймворка (`src/zilt`, `src/tools`) прямо в новый каталог проекта. Поэтому ваше приложение собирается самостоятельно и не скачивает фреймворк через пакетный менеджер Zig.

## 1. Требования к окружению

| Зависимость | Версия | Примечания |
|---|---|---|
| Zig | **0.17.1** | Должна совпадать с `minimum_zig_version` в `build.zig.zon` (в Zig 0.x минорные версии несовместимы по синтаксису) |
| Windows | Windows 10/11 + WebView2 Runtime | Для NSIS нужен `makensis` |
| macOS | Xcode Command Line Tools | Даёт macOS SDK и `codesign` (локально доступна бесплатная ad-hoc подпись) |
| Linux | Пакеты разработки GTK4 + WebKitGTK 6.0 (по умолчанию) | В Ubuntu/Debian: `libgtk-4-dev`, `libwebkitgtk-6.0-dev`, `pkg-config`. Также поддерживается GTK3 legacy |
| Фронтенд (по желанию) | Node.js 20+ | Шаблону `vanilla` сборка через Node не нужна |

## 2. Получение кода и проверка среды

::: warning Текущий способ распространения шаблонов (честное предупреждение)
Пакет npm `create-zilt-app` для команды `npm create zilt-app` **ещё не опубликован в npm registry**, поэтому команда завершится ошибкой. Используйте приведённый ниже способ из исходников (сборка отдельного CLI и публикация в npm запланированы).
:::

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build            # Собирает фреймворк и CLI zilt в zig-out/bin/
zig build doctor     # Проверяет Zig, WebView, GTK и инструменты упаковки
```

## 3. Создание нового проекта

Генератор читает `src/` и `templates/` из корня репозитория `zilt`, поэтому **запускайте команды из корня клонированного каталога `zilt`**.

### Способ А: `zilt new` (для всех ОС, включая macOS — рекомендуется)

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t vanilla

# Windows (PowerShell или CMD)
.\zig-out\bin\zilt.exe new ..\my-app -t vanilla
```

Основные флаги: `-t` (шаблон), `-n` (имя проекта), `--list` (показать все шаблоны).

### Способ Б: `zig build init` (только хосты Windows / Linux)

На macOS шаг `zig build init` не зарегистрирован — используйте способ А.

```sh
ZILT_INIT_TEMPLATE=vanilla ZILT_INIT_NAME=my-app zig build init
```

Доступны 12 шаблонов: `vanilla`, `vue`, `react`, `svelte`, `solid`, `preact`, `htmx`, `angular` и их TypeScript-варианты `vue-ts`, `react-ts`, `svelte-ts`, `preact-ts`.

## 4. Запуск и разработка

```sh
cd ../my-app
zig build dev         # Режим разработки (HMR / обратное проксирование)
zig build run         # Запуск со встроенными ресурсами
zig build gen         # Генерация TypeScript-привязок и манифеста возможностей
zig build test        # Запуск тестов
zig build pack        # Сборка пакета для текущей платформы
```

## 5. Что дальше

- Углублённые руководства (пока на английском): [Команды и IPC](/ru/guide/commands-ipc) (на английском), [Безопасность и ACL](/ru/guide/security-acl) (на английском), [Упаковка и обновления](/ru/guide/packaging-updates) (на английском).
- Доступно на русском: [Матрица платформ](/ru/guide/platform-matrix) и [Сообщество](/ru/community/).
- Нужна помощь? Приложите вывод `zilt doctor` и задайте вопрос в [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a).
