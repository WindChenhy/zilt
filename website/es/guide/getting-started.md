# Guía de inicio

Esta guía te lleva a crear y ejecutar tu primera aplicación Zilt desde el código fuente. Zilt genera proyectos **autocontenidos (modo vendored)**: copia el código del motor (`src/zilt`, `src/tools`) directamente dentro de tu proyecto, de modo que compila de forma independiente sin descargar el framework desde el gestor de paquetes de Zig.

## 1. Requisitos previos

| Dependencia | Versión | Notas |
|---|---|---|
| Zig | **0.17.1** | Debe coincidir con `minimum_zig_version` en `build.zig.zon` (Zig 0.x rompe compatibilidad entre versiones menores) |
| Windows | Windows 10/11 + WebView2 Runtime | NSIS requiere `makensis` |
| macOS | Xcode Command Line Tools | Incluye el SDK de macOS y `codesign` (firma ad-hoc local gratuita) |
| Linux | Paquetes de desarrollo GTK4 + WebKitGTK 6.0 (por defecto) | En Ubuntu/Debian: `libgtk-4-dev`, `libwebkitgtk-6.0-dev`, `pkg-config`. También admite GTK3 legacy |
| Frontend (opcional) | Node.js 20+ | La plantilla `vanilla` no requiere compilación con Node |

## 2. Clonar y comprobar el entorno

::: warning Estado actual de publicación (nota honesta)
El paquete npm de `npm create zilt-app` **todavía no está publicado en npm registry** y fallará. Usa el flujo desde código fuente de abajo (la CLI precompilada independiente y npm están previstos a continuación).
:::

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build            # Compila el framework y la CLI zilt en zig-out/bin/
zig build doctor     # Verifica Zig, WebView, GTK y herramientas de empaquetado
```

## 3. Crear un proyecto nuevo

El generador lee `src/` y `templates/` de la raíz del repositorio `zilt`, por lo que debes **ejecutarlo dentro del directorio `zilt` clonado**.

### Opción A: `zilt new` (multiplataforma, incluye macOS — recomendada)

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t vanilla

# Windows (PowerShell o CMD)
.\zig-out\bin\zilt.exe new ..\my-app -t vanilla
```

Opciones útiles: `-t` (plantilla), `-n` (nombre del proyecto), `--list` (lista todas las plantillas).

### Opción B: `zig build init` (solo hosts Windows / Linux)

En macOS no está registrado `zig build init`; usa la opción A.

```sh
ZILT_INIT_TEMPLATE=vanilla ZILT_INIT_NAME=my-app zig build init
```

Hay 12 plantillas disponibles: `vanilla`, `vue`, `react`, `svelte`, `solid`, `preact`, `htmx`, `angular` y variantes TypeScript `vue-ts`, `react-ts`, `svelte-ts`, `preact-ts`.

## 4. Ejecutar y desarrollar

```sh
cd ../my-app
zig build dev         # Modo desarrollo (HMR / proxy inverso)
zig build run         # Ejecutar con recursos embebidos
zig build gen         # Generar bindings TypeScript y manifiesto de capacidades
zig build test        # Ejecutar pruebas
zig build pack        # Empaquetar para la plataforma actual
```

## 5. Siguientes pasos

- Guías avanzadas (disponibles en inglés por ahora): [Comandos e IPC](/es/guide/commands-ipc) (en inglés), [Seguridad y ACL](/es/guide/security-acl) (en inglés), [Empaquetado y actualizaciones](/es/guide/packaging-updates) (en inglés).
- En español: [Matriz de plataformas](/es/guide/platform-matrix) y [Comunidad](/es/community/).
- ¿Dudas? Publica la salida de `zilt doctor` en [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a).
