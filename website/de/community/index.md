# Zilt Community

Die Zilt-Community lebt vollständig auf **GitHub**: keine zusätzlichen Konten, keine geschlossenen Chatgruppen und jede hilfreiche Frage und Antwort bleibt öffentlich und über Suchmaschinen auffindbar.

👉 **Community-Forum**: [github.com/WindChenhy/zilt/discussions](https://github.com/WindChenhy/zilt/discussions)

Du kannst auf **Deutsch** oder **Englisch** posten.

## 1. Kategorien

| Kategorie | Link | Passende Inhalte |
|---|---|---|
| 📣 Announcements | [Ankündigungen](https://github.com/WindChenhy/zilt/discussions/categories/announcements) | Release-Notes, Roadmap-Änderungen, Regeln ([Willkommens-Thread](https://github.com/WindChenhy/zilt/discussions/1)) |
| 🙋 Q&A | [Fragen & Antworten](https://github.com/WindChenhy/zilt/discussions/categories/q-a) | Einrichtung, API-Nutzung, Fehler. Nach der Lösung auf **Mark as answer** klicken |
| 💡 Ideas | [Ideen](https://github.com/WindChenhy/zilt/discussions/categories/ideas) | Feature-Ideen, API-Design-Diskussionen, RFCs |
| 🎨 Show and tell | [Projekte zeigen](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) | Stell deine mit Zilt gebauten Apps vor (Screenshots und Links willkommen) |
| 🗳️ Polls | [Umfragen](https://github.com/WindChenhy/zilt/discussions/categories/polls) | Abstimmungen zu Prioritäten und Zukunftsthemen |
| 💬 General | [Allgemein](https://github.com/WindChenhy/zilt/discussions/categories/general) | Vorstellung und lockere Gespräche |

## 2. So bekommst du schnelle Hilfe

Zilt wird derzeit von einer einzigen Person in der Freizeit gepflegt (Solo-Maintainer). Mit vollständigen Angaben lässt sich viel schneller helfen. Bitte gib immer an:

1. **Zig-Version** (`zig version`, aktuell `0.17.1`) und **Zilt-Version / Commit**.
2. **Host-System** und **Zielplattform**.
3. **Vollständige Ausgabe von `zilt doctor`** (im Repo auch `zig build doctor`).
4. **Minimales Reproduktionsbeispiel** (am besten ein kleines GitHub-Repo).
5. **Erwartetes vs. tatsächliches Verhalten** mit ungekürzter Fehlermeldung.

## 3. Issues, Sicherheit und Mitarbeit

- **Bestätigte Bugs**: [Neues Issue](https://github.com/WindChenhy/zilt/issues/new/choose) → Bug-Formular (automatisches Label `bug`).
- **Features**: Feature-Formular für klar umrissene Vorschläge, offene Ideen zuerst in Ideas diskutieren.
- **Sicherheitslücken**: **Niemals öffentlich posten.** Melde sie über die [privaten Security Advisories](https://github.com/WindChenhy/zilt/security/advisories/new).
- **Einstieg**: [Issues mit Label `good first issue`](https://github.com/WindChenhy/zilt/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22).
- **Mitmach-Regeln**: [CONTRIBUTING.md](https://github.com/WindChenhy/zilt/blob/main/CONTRIBUTING.md) · [ROADMAP.md](https://github.com/WindChenhy/zilt/blob/main/docs/ROADMAP.md).

## 4. Bei der Übersetzung helfen

Diese Webseite wird mit VitePress gebaut und liegt im Ordner `website/`. Über **Edit this page on GitHub** am Seitenende kannst du Übersetzungen direkt verbessern. Für neue fortgeschrittene Übersetzungsseiten lege `website/de/guide/<slug>.md` an und ersetze in `website/.vitepress/config.mts` im deutschen Sidebar-Eintrag den `(English)`-Verweis durch den lokalen Pfad. Nach dem Merge in `main` geht die Änderung innerhalb von ca. 30 Sekunden automatisch live.
