# Matriz de plataformas e limites conhecidos

Zilt mantém uma única fonte da verdade legível por máquina (`src/zilt/platform/interface.zig`) com regras rígidas de CI: **o que está implementado deve ser registrado, e o que não está implementado não pode ser anunciado.** Os números abaixo são conferidos contra o código por `zig build check-docs`.

Na v1.0.1 existem **77 capacidades únicas** definidas. A quantidade implementada em cada sistema é:

| Plataforma | Implementadas | Motor WebView / base nativa |
|---|---|---|
| Windows | **63** | WebView2 (ligações COM feitas à mão) + Win32 |
| Linux | **55** | GTK4 (padrão) / GTK3 legacy + WebKitGTK |
| macOS | **51** | WKWebView + Cocoa / AppKit |
| iOS | **30** | WKWebView + UIKit (inclui `data_partition` e `incognito` exclusivos do iOS) |
| Android | **28** | Android System WebView + ponte nativa |

> Os números menores no mobile refletem a ausência de conceitos de desktop como bandeja do sistema ou janelas flutuantes arbitrárias. A tabela completa das 77 capacidades está em [ZILT.md §2](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md).

## Destaques no desktop

- **Multi-janela**: criar, janelas filhas, sem bordas, sempre no topo, tela cheia, `window mask` (no macOS usa máscara alfa de camada com área de clique retangular) e posição persistente.
- **Sub-WebViews (`webviews.*`)**: várias WebViews independentes em uma janela. No macOS, `tray_attach_window` abre uma janela acoplada ao clicar no ícone da barra de menus.
- **Bandeja e menus**: bandeja nos modos menu ou attach, menus de contexto dinâmicos.
- **Integração com o sistema**: diálogos de arquivo/pasta, arrastar e soltar, área de transferência, atalhos globais, início automático, notificações, associação de arquivos (nos 3 desktops) e monitoramento de arquivos (`fs_watch`).

## Limites conhecidos (lista honesta · v1.0.1)

| Item | Situação |
|---|---|
| Proxy por janela no macOS (`per_window_proxy`) | **Não suportado.** O `proxyConfigurations` do WebKit só existe via Swift overlay, sem classe Objective-C instanciável. Está em `must_not_have`. |
| Isolamento de armazenamento / modo anônimo por janela no Android | Não suportado pela API do Android WebView |
| CDP (Chrome DevTools Protocol) | Completo apenas no Windows (WebView2). Retorna `NotSupported` para sub-WebViews no macOS/Linux |
| Entrada virtual `input.*` | Implementado apenas no Windows |
| IPC binário sem cópia zero | No macOS/Linux os quadros binários são enviados como texto base64 dividido (não é cópia zero) |
| Atualizações delta do pacote `.app` | A assinatura do pacote inteiro exige staging completo no macOS (binário único aceita delta) |
| Testes em aparelhos físicos móveis | Há compilação e CI em simuladores/emuladores, mas **testes em aparelhos reais estão adiados** (sem dispositivos de teste) |
| Auditoria externa e assinatura de instaladores | Auditoria externa independente ainda não foi contratada; os pacotes oficiais de Release não têm assinatura de certificado nem notarização |

A comparação detalhada e com fontes em relação a Tauri 2 e Wails 3 está em [COMPARISON_TAURI2_WAILS3.md](https://github.com/WindChenhy/zilt/blob/main/docs/COMPARISON_TAURI2_WAILS3.md).
