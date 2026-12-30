---
layout: home

hero:
  name: Zilt
  text: "Framework Zig + WebView del Sistema"
  tagline: "Binario único sin GC · Instaladores diminutos · ACL estrictas · Actualizaciones delta con reversión · Escritorio y Móvil"
  image:
    src: /logo.svg
    alt: "Logo de Zilt"
  actions:
    - theme: brand
      text: "Guía de inicio"
      link: /es/guide/getting-started
    - theme: alt
      text: "Matriz de plataformas"
      link: /es/guide/platform-matrix
    - theme: alt
      text: "Unirse a la comunidad"
      link: https://github.com/WindChenhy/zilt/discussions

features:
  - icon: ⚡
    title: "Huella mínima y velocidad nativa"
    details: "Backend en Zig sin pausas de GC que usa directamente el WebView del sistema (WebView2 / WKWebView / WebKitGTK). El instalador NSIS de Windows en v1.0.1 pesa solo ~1,37 MB."
  - icon: 🔒
    title: "ACL estrictas por defecto"
    details: "Comandos, suscripción y recepción de eventos controlados por listas de permisos capability. Incluye Isolation Pattern, CSP y permisos en tiempo de ejecución para plugins."
  - icon: 🔄
    title: "Actualizaciones delta y reversión"
    details: "Parches binarios verificados con ed25519 y SHA-256, reversión automática si falla la comprobación de salud y reinicio automático. Distribución gratuita con GitHub Releases."
  - icon: 🖥️
    title: "Cinco plataformas"
    details: "Windows, macOS, Linux (GTK4 por defecto), iOS y Android: 77 capacidades únicas registradas, ventanas múltiples y sub-WebViews."
  - icon: 🧩
    title: "Plataforma de plugins v2"
    details: "Plugins fuera de proceso supervisados, matrices de permisos, RPC inverso y 10 plugins oficiales."
  - icon: 🤖
    title: "Diseñado para la era de los agentes"
    details: "Servidor MCP stdio integrado, herramientas de ciclo de vida para agentes, introspección de comandos y capturas `zilt shot`."
---

::: tip Comunidad
Las preguntas son bienvenidas en español o inglés en [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a). Visita nuestro [Centro comunitario](/es/community/). Las guías avanzadas están disponibles por ahora en inglés.
:::
