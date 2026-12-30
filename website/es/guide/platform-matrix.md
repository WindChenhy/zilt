# Matriz de plataformas y límites conocidos

Zilt mantiene una única fuente de verdad legible por máquina (`src/zilt/platform/interface.zig`) y exige en CI: **lo implementado debe registrarse y lo no implementado no puede anunciarse**. Las cifras están verificadas contra el código mediante `zig build check-docs`.

En v1.0.1 se definen **77 capacidades únicas**, con este número de capacidades implementadas por plataforma:

| Plataforma | Implementadas | Motor WebView / base nativa |
|---|---|---|
| Windows | **63** | WebView2 (enlaces COM escritos a mano) + Win32 |
| Linux | **55** | GTK4 (por defecto) / GTK3 legacy + WebKitGTK |
| macOS | **51** | WKWebView + Cocoa / AppKit |
| iOS | **30** | WKWebView + UIKit (incluye `data_partition` / `incognito` exclusivos de iOS) |
| Android | **28** | Android System WebView + puente nativo |

> Los recuentos móviles son menores porque los sistemas móviles carecen de conceptos de escritorio como la bandeja del sistema o ventanas flotantes arbitrarias. La tabla completa de 77 elementos está en [ZILT.md §2](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md).

## Puntos destacados de escritorio

- **Multi-ventana**: creación, sub-ventanas, sin marco, siempre encima, pantalla completa, `window mask` (en macOS recorte visual por capa alfa con área de clic rectangular) y geometría persistente.
- **Sub-WebViews (`webviews.*`)**: varias vistas WebView independientes en una ventana. En macOS, `tray_attach_window` convierte el clic del icono de bandeja en una ventana acoplada.
- **Bandeja y menús**: bandeja en modo menú o modo attach, menús contextuales dinámicos.
- **Integración del sistema**: diálogos de archivos, arrastrar y soltar, portapapeles, atajos globales, inicio automático, notificaciones, asociación de archivos y vigilancia de archivos (`fs_watch`).

## Límites conocidos (divulgación honesta · v1.0.1)

| Elemento | Estado |
|---|---|
| Proxy por ventana en macOS (`per_window_proxy`) | **No soportado.** `proxyConfigurations` de WebKit solo se expone vía Swift overlay sin clase ObjC construible. Registrado en `must_not_have`. |
| Aislamiento de almacenamiento / incógnito por ventana en Android | No disponible en la API de Android WebView |
| CDP (Chrome DevTools Protocol) | Completo solo en Windows (WebView2). En macOS/Linux devuelve `NotSupported` en sub-webviews |
| Entrada virtual `input.*` | Solo Windows |
| IPC binario sin copia cero | macOS/Linux envían tramas base64 en texto, no es copia cero |
| Actualizaciones delta del paquete `.app` | La firma del paquete completo exige staging completo en macOS (el binario simple sí admite delta) |
| Verificación en dispositivos físicos móviles | Hay compilación y CI en simuladores/emuladores, pero **la validación en hardware real está pospuesta** (sin dispositivos de prueba) |
| Auditoría externa y firma de instaladores | La auditoría externa independiente aún no se ha encargado; los binarios oficiales de Release no están firmados con certificado ni notarizados |

Para la comparación detallada con fuentes frente a Tauri 2 y Wails 3, consulta [COMPARISON_TAURI2_WAILS3.md](https://github.com/WindChenhy/zilt/blob/main/docs/COMPARISON_TAURI2_WAILS3.md).
