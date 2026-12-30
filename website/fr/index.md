---
layout: home

hero:
  name: Zilt
  text: "Framework Zig + WebView Système"
  tagline: "Binaire unique sans GC · Installateurs minuscules · ACL strictes · Mises à jour différentielles et rollback · Bureau & Mobile"
  image:
    src: /logo.svg
    alt: "Logo Zilt"
  actions:
    - theme: brand
      text: "Démarrage rapide"
      link: /fr/guide/getting-started
    - theme: alt
      text: "Matrice des plateformes"
      link: /fr/guide/platform-matrix
    - theme: alt
      text: "Rejoindre la communauté"
      link: https://github.com/WindChenhy/zilt/discussions

features:
  - icon: ⚡
    title: "Poids minimal et performances natives"
    details: "Backend en Zig sans pause de ramasse-miettes pilotant directement le WebView de l'OS (WebView2 / WKWebView / WebKitGTK). L'installateur Windows NSIS de la v1.0.1 ne pèse qu'environ 1,37 Mo."
  - icon: 🔒
    title: "ACL strictes par défaut"
    details: "Commandes, abonnements et réception d'événements filtrés par listes blanches de capacités. Isolation Pattern, CSP et permissions de plugins à l'exécution."
  - icon: 🔄
    title: "Mises à jour différentielles et rollback"
    details: "Correctifs binaires vérifiés par signature ed25519 et SHA-256, retour automatique à la version précédente en cas d'échec, redémarrage automatique. Compatible gratuitement avec GitHub Releases."
  - icon: 🖥️
    title: "Cinq plateformes"
    details: "Windows, macOS, Linux (GTK4 par défaut), iOS et Android — 77 capacités distinctes, multi-fenêtres et sous-WebViews."
  - icon: 🧩
    title: "Plateforme de plugins v2"
    details: "Plugins supervisés hors processus, matrices de permissions, RPC inverse et 10 plugins officiels."
  - icon: 🤖
    title: "Pensé pour l'ère des agents IA"
    details: "Serveur MCP stdio intégré, outils de cycle de vie d'agent, introspection des commandes et captures `zilt shot`."
---

::: tip Communauté
Les questions en français ou en anglais sont les bienvenues sur [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a). Consultez notre [Espace communauté](/fr/community/). Les guides avancés sont actuellement proposés en anglais.
:::
