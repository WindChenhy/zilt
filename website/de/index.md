---
layout: home

hero:
  name: Zilt
  text: "Zig + System-WebView Framework"
  tagline: "GC-freie Einzeldatei · Winzige Installer · Strikte ACLs · Delta-Updates mit Rollback · Desktop & Mobil"
  image:
    src: /logo.svg
    alt: "Zilt Logo"
  actions:
    - theme: brand
      text: "Schnellstart"
      link: /de/guide/getting-started
    - theme: alt
      text: "Plattform-Matrix"
      link: /de/guide/platform-matrix
    - theme: alt
      text: "Community beitreten"
      link: https://github.com/WindChenhy/zilt/discussions

features:
  - icon: ⚡
    title: "Winzige Größe, native Geschwindigkeit"
    details: "Zig-Backend ohne GC-Pausen, das direkt das System-WebView (WebView2 / WKWebView / WebKitGTK) steuert. Der NSIS-Installer in v1.0.1 ist nur ca. 1,37 MB groß."
  - icon: 🔒
    title: "Strikte ACLs standardmäßig"
    details: "Befehle sowie Event-Abonnements und -Empfang werden über Capability-Listen freigegeben. Isolation Pattern, CSP und Plugin-Laufzeitberechtigungen inklusive."
  - icon: 🔄
    title: "Delta-Updates und Rollback"
    details: "Binärpatches mit ed25519-Signatur und SHA-256-Prüfung, automatischer Rollback bei fehlerhafter Zustandsprüfung und Auto-Neustart. Kostenlos über GitHub Releases nutzbar."
  - icon: 🖥️
    title: "Fünf Plattformen"
    details: "Windows, macOS, Linux (standardmäßig GTK4), iOS und Android — 77 erfasste Einzel-Fähigkeiten, Multi-Fenster und Sub-WebViews."
  - icon: 🧩
    title: "Plugin-Plattform v2"
    details: "Überwachte Plugins in eigenen Prozessen, Berechtigungsmatrizen, Reverse-RPC und 10 offizielle Plugins."
  - icon: 🤖
    title: "Gebaut für das Zeitalter der KI-Agenten"
    details: "Integrierter MCP-stdio-Server, Agent-Lifecycle-Werkzeuge, Befehlsintrospektion und `zilt shot`-Screenshots."
---

::: tip Community
Fragen auf Deutsch oder Englisch sind in [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) willkommen. Mehr dazu im [Community-Bereich](/de/community/). Die fortgeschrittenen Handbücher gibt es derzeit auf Englisch.
:::
