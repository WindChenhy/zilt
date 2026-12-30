# Comunidad de Zilt

La comunidad de Zilt vive íntegramente en **GitHub**: sin cuentas adicionales ni grupos de chat cerrados, y con todas las preguntas y respuestas útiles públicas y localizables mediante buscadores.

👉 **Foro comunitario**: [github.com/WindChenhy/zilt/discussions](https://github.com/WindChenhy/zilt/discussions)

Puedes escribir en **español** o **inglés**.

## 1. Categorías

| Categoría | Enlace | Contenido recomendado |
|---|---|---|
| 📣 Announcements | [Anuncios](https://github.com/WindChenhy/zilt/discussions/categories/announcements) | Notas de versión, cambios en la hoja de ruta y normas ([hilo de bienvenida](https://github.com/WindChenhy/zilt/discussions/1)) |
| 🙋 Q&A | [Preguntas](https://github.com/WindChenhy/zilt/discussions/categories/q-a) | Problemas de instalación, uso de la API y errores. Marca **Mark as answer** cuando se resuelva |
| 💡 Ideas | [Ideas](https://github.com/WindChenhy/zilt/discussions/categories/ideas) | Propuestas de funciones, diseño de API y RFCs abiertos |
| 🎨 Show and tell | [Muestra tu trabajo](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) | Enseña las aplicaciones que has creado con Zilt |
| 🗳️ Polls | [Encuestas](https://github.com/WindChenhy/zilt/discussions/categories/polls) | Votaciones sobre prioridades de plataformas o plugins |
| 💬 General | [General](https://github.com/WindChenhy/zilt/discussions/categories/general) | Presentaciones y conversación general |

## 2. Cómo obtener respuestas rápidas

Zilt lo mantiene actualmente una sola persona (desarrollo individual en su tiempo libre). Incluye siempre:

1. **Versión de Zig** (`zig version`, actualmente `0.17.1`) y **versión/commit de Zilt**.
2. **Sistema operativo anfitrión** y **plataforma de destino**.
3. **Salida completa de `zilt doctor`** (o `zig build doctor` dentro del repositorio).
4. **Reproducción mínima** (lo ideal es un repositorio pequeño de GitHub).
5. **Comportamiento esperado frente al real**, con el mensaje de error completo sin recortar.

## 3. Issues, seguridad y contribución

- **Errores confirmados**: [Nuevo Issue](https://github.com/WindChenhy/zilt/issues/new/choose) → formulario de Bug (etiqueta `bug` automática).
- **Nuevas funciones**: usa el formulario de Feature si está bien definida; si es una idea abierta, publícala antes en Ideas.
- **Vulnerabilidades**: **prohibido publicarlas abiertamente**. Repórtalas en [Private Security Advisories](https://github.com/WindChenhy/zilt/security/advisories/new).
- **Primeros pasos en código**: [issues `good first issue`](https://github.com/WindChenhy/zilt/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22).
- **Guía de contribución**: [CONTRIBUTING.md](https://github.com/WindChenhy/zilt/blob/main/CONTRIBUTING.md) · [ROADMAP.md](https://github.com/WindChenhy/zilt/blob/main/docs/ROADMAP.md).

## 4. Ayuda con la traducción

La web se genera con VitePress y su código está en `website/`. Usa el enlace **Edit this page on GitHub** al pie de cada página para corregir traducciones. Para añadir páginas avanzadas traducidas, crea `website/es/guide/<slug>.md` y sustituye en `website/.vitepress/config.mts` la entrada lateral `(English)` correspondiente por la ruta local. Al fusionarse en `main`, se publica automáticamente en unos 30 segundos.
