# Comunidade do Zilt

A comunidade do Zilt está inteiramente no **GitHub**: sem contas extras, sem grupos fechados de mensagens, e todas as perguntas e respostas úteis ficam públicas e pesquisáveis.

👉 **Fórum da comunidade**: [github.com/WindChenhy/zilt/discussions](https://github.com/WindChenhy/zilt/discussions)

Você pode escrever em **português** ou em **inglês**.

## 1. Onde publicar

| Categoria | Link | Conteúdo ideal |
|---|---|---|
| 📣 Announcements | [Anúncios](https://github.com/WindChenhy/zilt/discussions/categories/announcements) | Notas de versão, mudanças no roteiro e regras (comece pelo [tópico de boas-vindas](https://github.com/WindChenhy/zilt/discussions/1)) |
| 🙋 Q&A | [Perguntas](https://github.com/WindChenhy/zilt/discussions/categories/q-a) | Configuração do ambiente, uso da API e erros. Clique em **Mark as answer** ao resolver |
| 💡 Ideas | [Ideias](https://github.com/WindChenhy/zilt/discussions/categories/ideas) | Sugestões de recursos, discussão de API e RFCs abertos |
| 🎨 Show and tell | [Mostre seus apps](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) | Mostre o que você fez com o Zilt (capturas e links são bem-vindos) |
| 🗳️ Polls | [Votações](https://github.com/WindChenhy/zilt/discussions/categories/polls) | Enquetes da comunidade sobre prioridades |
| 💬 General | [Geral](https://github.com/WindChenhy/zilt/discussions/categories/general) | Apresentações e conversas diversas |

## 2. Como conseguir respostas mais rápidas

O Zilt é mantido hoje por uma única pessoa (desenvolvedor solo, no tempo livre). Relatórios completos resolvem muito mais depressa. Inclua:

1. **Versão do Zig** (`zig version`, atualmente `0.17.1`) e **versão / commit do Zilt**.
2. **Sistema operacional de origem** e **plataforma de destino**.
3. **Saída completa de `zilt doctor`** (ou `zig build doctor` na raiz do repositório).
4. **Reprodução mínima** (o ideal é um repositório pequeno no GitHub).
5. **Comportamento esperado vs. real**, com a mensagem de erro inteira sem cortes.

## 3. Issues, segurança e contribuição

- **Bugs confirmados**: [Nova issue](https://github.com/WindChenhy/zilt/issues/new/choose) → formulário de Bug (recebe o rótulo `bug` sozinho).
- **Novos recursos**: use o formulário de Feature se estiver bem definido; ideias vagas vão primeiro para Ideas.
- **Vulnerabilidades**: **nunca publique abertamente.** Reporte pelos [Security Advisories privados](https://github.com/WindChenhy/zilt/security/advisories/new).
- **Primeiras contribuições**: [issues com `good first issue`](https://github.com/WindChenhy/zilt/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22).
- **Guia de contribuição**: [CONTRIBUTING.md](https://github.com/WindChenhy/zilt/blob/main/CONTRIBUTING.md) · [ROADMAP.md](https://github.com/WindChenhy/zilt/blob/main/docs/ROADMAP.md).

## 4. Ajudar na tradução

Este site usa VitePress e fica na pasta `website/`. Clique em **Edit this page on GitHub** no rodapé de qualquer página para corrigir traduções. Para adicionar páginas avançadas traduzidas, crie `website/pt/guide/<slug>.md` e troque, em `website/.vitepress/config.mts`, a entrada lateral `(English)` correspondente pelo link local. Ao ser mesclado na `main`, o site é publicado automaticamente em cerca de 30 segundos.
