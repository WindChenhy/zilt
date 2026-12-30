# Começo rápido

Este guia mostra como criar e executar sua primeira aplicação Zilt a partir do código-fonte. Os projetos Zilt são gerados de forma **autocontida (modo vendored)**: o gerador copia os fontes do motor (`src/zilt`, `src/tools`) direto para dentro do seu projeto. Assim, seu app compila de maneira independente, sem baixar o framework pelo gerenciador de pacotes do Zig.

## 1. Pré-requisitos

| Dependência | Versão | Observações |
|---|---|---|
| Zig | **0.17.1** | Precisa corresponder a `minimum_zig_version` em `build.zig.zon` (Zig 0.x quebra compatibilidade entre versões menores) |
| Windows | Windows 10/11 + WebView2 Runtime | NSIS exige `makensis` |
| macOS | Xcode Command Line Tools | Fornece o SDK do macOS e o `codesign` (assinatura ad-hoc local é gratuita) |
| Linux | Pacotes de desenvolvimento GTK4 + WebKitGTK 6.0 (padrão) | No Ubuntu/Debian: `libgtk-4-dev`, `libwebkitgtk-6.0-dev`, `pkg-config`. Também aceita GTK3 legacy |
| Frontend (opcional) | Node.js 20+ | O modelo `vanilla` não exige compilação com Node |

## 2. Clonar e verificar o ambiente

::: warning Status atual de distribuição (aviso transparente)
O pacote npm `create-zilt-app` de `npm create zilt-app` **ainda não foi publicado no npm registry** e vai falhar. Por enquanto, use o fluxo a partir do código-fonte abaixo (um CLI pré-compilado separado e a publicação no npm estão planejados).
:::

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build            # Compila o framework e a CLI zilt em zig-out/bin/
zig build doctor     # Verifica Zig, WebView, GTK e ferramentas de empacotamento
```

## 3. Criar um novo projeto

O gerador lê `src/` e `templates/` da raiz do repositório `zilt`, portanto **execute os comandos dentro da pasta `zilt` clonada**.

### Opção A: `zilt new` (multiplataforma, inclui macOS — recomendado)

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t vanilla

# Windows (PowerShell ou CMD)
.\zig-out\bin\zilt.exe new ..\my-app -t vanilla
```

Opções úteis: `-t` (modelo), `-n` (nome do projeto), `--list` (lista todos os modelos).

### Opção B: `zig build init` (apenas hosts Windows / Linux)

No macOS não há o passo `zig build init`; use a opção A.

```sh
ZILT_INIT_TEMPLATE=vanilla ZILT_INIT_NAME=my-app zig build init
```

São 12 modelos disponíveis: `vanilla`, `vue`, `react`, `svelte`, `solid`, `preact`, `htmx`, `angular` e as variantes TypeScript `vue-ts`, `react-ts`, `svelte-ts`, `preact-ts`.

## 4. Executar e desenvolver

```sh
cd ../my-app
zig build dev         # Modo de desenvolvimento (HMR / proxy reverso)
zig build run         # Executa com recursos embutidos
zig build gen         # Gera bindings TypeScript e manifesto de capacidades
zig build test        # Executa os testes
zig build pack        # Empacota para a plataforma atual
```

## 5. Próximos passos

- Guias avançados (por enquanto em inglês): [Comandos e IPC](/pt/guide/commands-ipc) (em inglês), [Segurança e ACL](/pt/guide/security-acl) (em inglês), [Empacotamento e atualizações](/pt/guide/packaging-updates) (em inglês).
- Em português: [Matriz de plataformas](/pt/guide/platform-matrix) e [Comunidade](/pt/community/).
- Ficou com dúvida? Publique a saída de `zilt doctor` em [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a).
