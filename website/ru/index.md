---
layout: home

hero:
  name: Zilt
  text: "Фреймворк Zig + системный WebView"
  tagline: "Единый бинарник без сборки мусора · Крошечные установщики · Строгий ACL · Дельта-обновления с откатом · ПК и мобильные ОС"
  image:
    src: /logo.svg
    alt: "Логотип Zilt"
  actions:
    - theme: brand
      text: "Быстрый старт"
      link: /ru/guide/getting-started
    - theme: alt
      text: "Матрица платформ"
      link: /ru/guide/platform-matrix
    - theme: alt
      text: "Сообщество"
      link: https://github.com/WindChenhy/zilt/discussions

features:
  - icon: ⚡
    title: "Малый размер и скорость нативного кода"
    details: "Бэкенд на Zig без пауз сборщика мусора напрямую управляет системным WebView (WebView2 / WKWebView / WebKitGTK). Установщик Windows NSIS в v1.0.1 весит всего около 1,37 МБ."
  - icon: 🔒
    title: "Строгий ACL по умолчанию"
    details: "Команды, подписка и получение событий контролируются белыми списками capabilities. Поддерживаются Isolation Pattern, CSP и разрешения плагинов во время выполнения."
  - icon: 🔄
    title: "Дельта-обновления и откат"
    details: "Бинарные патчи с проверкой подписи ed25519 и SHA-256, автоматический возврат при сбое проверки работоспособности и авто-перезапуск. Бесплатная раздача через GitHub Releases."
  - icon: 🖥️
    title: "Пять платформ"
    details: "Windows, macOS, Linux (GTK4 по умолчанию), iOS и Android — 77 зарегистрированных независимых возможностей, мультиоконность и дочерние WebView."
  - icon: 🧩
    title: "Платформа плагинов v2"
    details: "Наблюдаемые внешние плагины в отдельных процессах, матрицы разрешений, обратный RPC и 10 официальных плагинов."
  - icon: 🤖
    title: "Создан для эпохи ИИ-агентов"
    details: "Встроенный MCP stdio-сервер, инструменты жизненного цикла агента, интроспекция команд и скриншоты `zilt shot`."
---

::: tip Сообщество
Вопросы на русском или английском языке приветствуются в [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a). Подробнее — в [разделе сообщества](/ru/community/). Углублённые руководства сейчас доступны на английском языке.
:::
