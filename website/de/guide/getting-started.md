# Schnellstart

Diese Anleitung führt dich von der Quellcode-Version zur ersten laufenden Zilt-Anwendung. Zilt-Projekte werden **autark (vendored)** erzeugt: Die Werkzeuge kopieren die Laufzeitquellen des Frameworks (`src/zilt`, `src/tools`) direkt in dein neues Projekt. Deine App lässt sich dadurch unabhängig bauen, ohne das Framework über Zigs Paketmanager nachzuladen.

## 1. Voraussetzungen

| Abhängigkeit | Version | Hinweise |
|---|---|---|
| Zig | **0.17.1** | Muss mit `minimum_zig_version` in `build.zig.zon` übereinstimmen (Zig 0.x ist nicht minor-kompatibel) |
| Windows | Windows 10/11 + WebView2 Runtime | `makensis` für NSIS-Installer erforderlich |
| macOS | Xcode Command Line Tools | Enthält das macOS-SDK und `codesign` (lokale Ad-hoc-Signatur kostenlos möglich) |
| Linux | Entwicklungspakete GTK4 + WebKitGTK 6.0 (Standard) | Unter Ubuntu/Debian: `libgtk-4-dev`, `libwebkitgtk-6.0-dev`, `pkg-config`. GTK3 legacy ebenfalls unterstützt |
| Frontend (optional) | Node.js 20+ | Das `vanilla`-Template benötigt keinen Node-Build |

## 2. Klonen und Umgebung prüfen

::: warning Aktueller Status der Projektgenerierung (ehrlicher Hinweis)
Das npm-Paket `create-zilt-app` für `npm create zilt-app` **ist noch nicht in der npm-Registry veröffentlicht** und schlägt fehl. Bitte nutze vorerst den Quellcode-Weg unten (eigenständige CLI-Binaries und eine npm-Veröffentlichung sind geplant).
:::

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build            # Baut Framework und zilt-CLI nach zig-out/bin/
zig build doctor     # Prüft Zig, WebView, GTK und Paketierungswerkzeuge
```

## 3. Neues Projekt erstellen

Der Generator liest `src/` und `templates/` aus dem Stammverzeichnis des `zilt`-Repositories. **Führe die Befehle daher im geklonten `zilt`-Ordner aus.**

### Variante A: `zilt new` (plattformübergreifend, inkl. macOS — empfohlen)

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t vanilla

# Windows (PowerShell oder CMD)
.\zig-out\bin\zilt.exe new ..\my-app -t vanilla
```

Optionen: `-t` (Template-Name), `-n` (Projektname), `--list` (alle Templates auflisten).

### Variante B: `zig build init` (nur Windows- / Linux-Hosts)

Auf macOS-Hosts gibt es `zig build init` nicht; nutze dort Variante A.

```sh
ZILT_INIT_TEMPLATE=vanilla ZILT_INIT_NAME=my-app zig build init
```

Es gibt 12 Templates: `vanilla`, `vue`, `react`, `svelte`, `solid`, `preact`, `htmx`, `angular` sowie die TypeScript-Varianten `vue-ts`, `react-ts`, `svelte-ts`, `preact-ts`.

## 4. Starten und Entwickeln

```sh
cd ../my-app
zig build dev         # Entwicklungsmodus (HMR / Reverse-Proxy)
zig build run         # Mit eingebetteten Assets ausführen
zig build gen         # TypeScript-Bindings und Capability-Manifest erzeugen
zig build test        # Tests ausführen
zig build pack        # Release-Paket für das aktuelle System erstellen
```

## 5. Nächste Schritte

- Fortgeschrittene Themen (derzeit auf Englisch): [Befehle und IPC](/de/guide/commands-ipc) (auf Englisch), [Sicherheit und ACL](/de/guide/security-acl) (auf Englisch), [Paketierung und Updates](/de/guide/packaging-updates) (auf Englisch).
- Auf Deutsch verfügbar: [Plattform-Matrix](/de/guide/platform-matrix) und [Community](/de/community/).
- Hilfe gesucht? Poste die Ausgabe von `zilt doctor` in [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a).
