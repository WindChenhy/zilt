# Plattform-Matrix und bekannte Grenzen

Zilt pflegt eine einzige maschinenlesbare Wahrheitsquelle für Fähigkeiten (`src/zilt/platform/interface.zig`) mit strengen CI-Regeln: **Implementiertes muss eingetragen sein, nicht Implementiertes darf nicht beworben werden.** Die Zahlen unten werden durch `zig build check-docs` gegen den Code geprüft.

In v1.0.1 sind insgesamt **77 eigenständige Fähigkeiten** definiert. So viele davon sind je Plattform umgesetzt:

| Plattform | Umgesetzt | WebView / native Basis |
|---|---|---|
| Windows | **63** | WebView2 (handgeschriebene COM-Bindings) + Win32 |
| Linux | **55** | GTK4 (Standard) / GTK3 legacy + WebKitGTK |
| macOS | **51** | WKWebView + Cocoa / AppKit |
| iOS | **30** | WKWebView + UIKit (inklusive iOS-exklusiver `data_partition` / `incognito`) |
| Android | **28** | Android System WebView + native Brücke |

> Die kleineren Zahlen unter Mobilbetriebssystemen liegen daran, dass Desktop-Konzepte wie ein System-Tray oder frei schwebende Fenster dort fehlen. Die vollständige Tabelle aller 77 Punkte steht in [ZILT.md §2](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md).

## Desktop-Stärken

- **Multi-Fenster**: Erzeugen/Schließen, Unterfenster, rahmenlos, Immer-im-Vordergrund, Vollbild, `window mask` (unter macOS per Layer-Alpha-Maske beschnitten, Klickfläche bleibt rechteckig) und gespeicherte Fenstergröße.
- **Sub-WebViews (`webviews.*`)**: Mehrere unabhängige WebViews in einem Fenster. Unter macOS öffnet `tray_attach_window` per Klick auf das Menüleisten-Icon ein angedocktes Fenster.
- **Tray und Menüs**: Tray im Menü- oder Attach-Modus, dynamische Kontextmenüs.
- **Systemintegration**: Datei-/Ordnerdialoge, Drag & Drop, Zwischenablage, globale Hotkeys, Autostart, Benachrichtigungen, Dateizuordnungen (alle 3 Desktop-Systeme) und Dateiüberwachung (`fs_watch`).

## Bekannte Grenzen (ehrliche Liste · v1.0.1)

| Punkt | Status |
|---|---|
| Proxy pro Fenster unter macOS (`per_window_proxy`) | **Nicht unterstützt.** WebKits `proxyConfigurations` ist nur als Swift-Overlay-API verfügbar, ohne instanziierbare Objective-C-Klasse. Steht in `must_not_have`. |
| Speicher-Isolation / Privatmodus pro Fenster unter Android | Von der Android-WebView-API nicht unterstützt |
| CDP (Chrome DevTools Protocol) | Vollständig nur unter Windows (WebView2). Liefert für Sub-WebViews unter macOS/Linux `NotSupported` |
| Virtuelle Eingaben `input.*` | Nur unter Windows implementiert |
| Nicht-nullkopierender binärer IPC | Unter macOS/Linux werden Binär-Frames als Base64-Textfragmente übertragen (kein Zero-Copy) |
| Delta-Updates des `.app`-Bundles | Signatur des ganzen Bundles erzwingt unter macOS vollständiges Staging (Delta-Updates der nackten Binärdatei sind möglich) |
| Tests auf echten Mobilgeräten | Kompilierung sowie Simulator-/Emulator-CI sind vorhanden, **Hardware-Tests sind jedoch ausgesetzt** (keine Testgeräte vorhanden) |
| Externes Sicherheitsaudit und Installersignaturen | Ein unabhängiges Drittanbieter-Audit ist noch nicht beauftragt; offizielle Release-Dateien sind weder zertifikatsigniert noch notarisiert |

Den ausführlichen, quellenbelegten Vergleich mit Tauri 2 und Wails 3 findest du in [COMPARISON_TAURI2_WAILS3.md](https://github.com/WindChenhy/zilt/blob/main/docs/COMPARISON_TAURI2_WAILS3.md).
