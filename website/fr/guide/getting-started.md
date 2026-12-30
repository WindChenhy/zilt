# Démarrage rapide

Ce guide vous accompagne pour créer et lancer votre première application Zilt à partir des sources. Les projets Zilt fonctionnent en **mode autonome (vendored)** : l'outil copie les sources du moteur (`src/zilt`, `src/tools`) directement dans votre projet. Votre application se compile donc de façon indépendante, sans télécharger le framework via le gestionnaire de paquets Zig.

## 1. Prérequis

| Dépendance | Version | Détails |
|---|---|---|
| Zig | **0.17.1** | Doit correspondre à `minimum_zig_version` dans `build.zig.zon` (Zig 0.x n'est pas compatible entre versions mineures) |
| Windows | Windows 10/11 + WebView2 Runtime | `makensis` est nécessaire pour NSIS |
| macOS | Xcode Command Line Tools | Fournit le SDK macOS et `codesign` (signature ad-hoc locale gratuite) |
| Linux | Paquets de développement GTK4 + WebKitGTK 6.0 (par défaut) | Sous Ubuntu/Debian : `libgtk-4-dev`, `libwebkitgtk-6.0-dev`, `pkg-config`. GTK3 legacy aussi supporté |
| Frontend (optionnel) | Node.js 20+ | Le modèle `vanilla` ne nécessite pas de build Node |

## 2. Cloner et vérifier l'environnement

::: warning Statut actuel de publication (transparence)
Le paquet npm `create-zilt-app` appelé par `npm create zilt-app` **n'est pas encore publié sur npm registry** et échouera. Utilisez la méthode depuis les sources ci-dessous (la publication d'un exécutable CLI indépendant et sur npm est prévue).
:::

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build            # Compile le framework et la CLI zilt dans zig-out/bin/
zig build doctor     # Vérifie Zig, WebView, GTK et les outils de packaging
```

## 3. Créer un nouveau projet

L'outil lit `src/` et `templates/` à la racine du dépôt `zilt` : **exécutez donc ces commandes à la racine du dossier `zilt` cloné**.

### Option A : `zilt new` (multiplateforme, macOS inclus — recommandé)

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t vanilla

# Windows (PowerShell ou CMD)
.\zig-out\bin\zilt.exe new ..\my-app -t vanilla
```

Options courantes : `-t` (modèle), `-n` (nom du projet), `--list` (lister tous les modèles).

### Option B : `zig build init` (hôtes Windows / Linux uniquement)

Non disponible sur hôte macOS ; utilisez l'option A.

```sh
ZILT_INIT_TEMPLATE=vanilla ZILT_INIT_NAME=my-app zig build init
```

12 modèles disponibles : `vanilla`, `vue`, `react`, `svelte`, `solid`, `preact`, `htmx`, `angular`, ainsi que les variantes TypeScript `vue-ts`, `react-ts`, `svelte-ts`, `preact-ts`.

## 4. Lancer et développer

```sh
cd ../my-app
zig build dev         # Mode développement (HMR / reverse proxy)
zig build run         # Exécution avec ressources embarquées
zig build gen         # Génère les bindings TypeScript et le manifeste de capacités
zig build test        # Exécute les tests
zig build pack        # Génère les paquets pour la plateforme courante
```

## 5. Étapes suivantes

- Guides avancés (pour l'instant en anglais) : [Commandes et IPC](/fr/guide/commands-ipc) (en anglais), [Sécurité et ACL](/fr/guide/security-acl) (en anglais), [Packaging et mises à jour](/fr/guide/packaging-updates) (en anglais).
- Disponibles en français : [Matrice des plateformes](/fr/guide/platform-matrix) et [Communauté](/fr/community/).
- Besoin d'aide ? Collez la sortie de `zilt doctor` sur [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a).
