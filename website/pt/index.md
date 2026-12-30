---
layout: home

hero:
  name: Zilt
  text: "Framework Zig + WebView do Sistema"
  tagline: "Binário único sem GC · Instaladores minúsculos · ACL rigorosa · Atualizações delta com reversão · Desktop e Mobile"
  image:
    src: /logo.svg
    alt: "Logo do Zilt"
  actions:
    - theme: brand
      text: "Começo rápido"
      link: /pt/guide/getting-started
    - theme: alt
      text: "Matriz de plataformas"
      link: /pt/guide/platform-matrix
    - theme: alt
      text: "Entrar na comunidade"
      link: https://github.com/WindChenhy/zilt/discussions

features:
  - icon: ⚡
    title: "Tamanho mínimo e desempenho nativo"
    details: "Backend em Zig sem pausas de coleta de lixo que usa diretamente o WebView do sistema (WebView2 / WKWebView / WebKitGTK). O instalador NSIS do Windows na v1.0.1 tem apenas ~1,37 MB."
  - icon: 🔒
    title: "ACL rigorosa por padrão"
    details: "Comandos, inscrição e recebimento de eventos controlados por listas de capacidades permitidas. Inclui Isolation Pattern, CSP e permissões de plugins em tempo de execução."
  - icon: 🔄
    title: "Atualizações delta e reversão"
    details: "Patches binários verificados com assinatura ed25519 e SHA-256, reversão automática quando a verificação de saúde falha e reinício automático. Funciona gratuitamente com GitHub Releases."
  - icon: 🖥️
    title: "Cinco plataformas"
    details: "Windows, macOS, Linux (GTK4 por padrão), iOS e Android — 77 capacidades únicas registradas, multi-janela e sub-WebViews."
  - icon: 🧩
    title: "Plataforma de plugins v2"
    details: "Plugins fora de processo supervisionados, matrizes de permissão, RPC reverso e 10 plugins oficiais."
  - icon: 🤖
    title: "Feito para a era dos agentes de IA"
    details: "Servidor MCP stdio embutido, ferramentas de ciclo de vida de agente, introspecção de comandos e capturas de tela `zilt shot`."
---

::: tip Comunidade
Perguntas em português ou inglês são bem-vindas em [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a). Veja nosso [Espaço da comunidade](/pt/community/). Os guias avançados estão disponíveis por enquanto em inglês.
:::
