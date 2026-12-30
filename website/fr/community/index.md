# Communauté Zilt

La communauté Zilt vit entièrement sur **GitHub** : pas de compte supplémentaire ni de groupe de discussion fermé, et chaque question ou réponse utile reste publique et trouvable par les moteurs de recherche.

👉 **Place communautaire** : [github.com/WindChenhy/zilt/discussions](https://github.com/WindChenhy/zilt/discussions)

Vous pouvez poster en **français** ou en **anglais**.

## 1. Où publier ?

| Catégorie | Lien | Sujets adaptés |
|---|---|---|
| 📣 Announcements | [Annonces](https://github.com/WindChenhy/zilt/discussions/categories/announcements) | Notes de version, feuille de route, règles ([message de bienvenue](https://github.com/WindChenhy/zilt/discussions/1)) |
| 🙋 Q&A | [Questions](https://github.com/WindChenhy/zilt/discussions/categories/q-a) | Installation, utilisation de l'API, erreurs. Cliquez sur **Mark as answer** une fois résolu |
| 💡 Ideas | [Idées](https://github.com/WindChenhy/zilt/discussions/categories/ideas) | Nouvelles fonctionnalités, conception d'API, discussions RFC |
| 🎨 Show and tell | [Vos créations](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) | Présentez vos applications faites avec Zilt (captures et liens bienvenus) |
| 🗳️ Polls | [Sondages](https://github.com/WindChenhy/zilt/discussions/categories/polls) | Votes de la communauté sur les priorités |
| 💬 General | [Général](https://github.com/WindChenhy/zilt/discussions/categories/general) | Présentations et discussions diverses |

## 2. Pour obtenir une réponse rapide

Zilt est actuellement maintenu par une seule personne (sur son temps libre). Plus vos informations sont complètes, plus la résolution est rapide. Merci d'indiquer :

1. **Version de Zig** (`zig version`, actuellement `0.17.1`) et **version / commit de Zilt**.
2. **Système hôte** (ex. Windows 11 x64, macOS 15 arm64, Ubuntu 24.04) et **plateforme cible**.
3. **Sortie complète de `zilt doctor`** (ou `zig build doctor` à la racine du dépôt).
4. **Exemple minimal de reproduction** (idéalement un petit dépôt GitHub dédié).
5. **Comportement attendu vs comportement obtenu**, avec le message d'erreur intégral non tronqué.

## 3. Issues, sécurité et contribution

- **Bugs confirmés** : [Nouvelle issue](https://github.com/WindChenhy/zilt/issues/new/choose) → formulaire Bug (étiquette `bug` automatique).
- **Nouvelles fonctionnalités** : formulaire Feature si le périmètre est précis ; discutez d'abord sur Ideas sinon.
- **Vulnérabilités de sécurité** : **ne jamais publier en public**. Utilisez les [Security Advisories privés](https://github.com/WindChenhy/zilt/security/advisories/new).
- **Bonnes premières contributions** : [label `good first issue`](https://github.com/WindChenhy/zilt/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22).
- **Guide de contribution** : [CONTRIBUTING.md](https://github.com/WindChenhy/zilt/blob/main/CONTRIBUTING.md) · [ROADMAP.md](https://github.com/WindChenhy/zilt/blob/main/docs/ROADMAP.md).

## 4. Aider à la traduction

Ce site est généré avec VitePress et ses sources se trouvent dans `website/`. Cliquez sur **Edit this page on GitHub** en bas de page pour corriger une traduction. Pour ajouter une page avancée traduite, créez `website/fr/guide/<slug>.md` puis remplacez dans `website/.vitepress/config.mts` l'entrée de barre latérale `(English)` correspondante par le lien local. Une fois fusionné dans `main`, le site est redéployé automatiquement en une trentaine de secondes.
