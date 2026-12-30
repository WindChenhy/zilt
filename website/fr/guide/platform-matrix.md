# Matrice des plateformes et limites connues

Zilt s'appuie sur une source unique et lisible par machine (`src/zilt/platform/interface.zig`) avec une règle CI stricte : **toute fonctionnalité implémentée doit être enregistrée, et aucune fonctionnalité non implémentée ne peut être revendiquée**. Les chiffres ci-dessous sont vérifiés par `zig build check-docs`.

En v1.0.1, **77 capacités distinctes** sont définies, avec les nombres de capacités implémentées suivants :

| Plateforme | Implémentées | Moteur WebView / base native |
|---|---|---|
| Windows | **63** | WebView2 (liaisons COM écrites à la main) + Win32 |
| Linux | **55** | GTK4 (par défaut) / GTK3 legacy + WebKitGTK |
| macOS | **51** | WKWebView + Cocoa / AppKit |
| iOS | **30** | WKWebView + UIKit (inclut `data_partition` et `incognito` propres à iOS) |
| Android | **28** | Android System WebView + pont natif |

> Le nombre plus faible sur mobile s'explique par l'absence de concepts de bureau comme la zone de notification ou les fenêtres flottantes arbitraires. Le tableau complet des 77 capacités se trouve dans [ZILT.md §2](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md).

## Points forts sur ordinateur

- **Multi-fenêtres** : création, fenêtres enfants, sans bordure, toujours au premier plan, plein écran, `window mask` (sur macOS, masque alpha de calque avec zone de clic rectangulaire) et géométrie persistante.
- **Sous-WebViews (`webviews.*`)** : plusieurs vues WebView indépendantes dans une fenêtre. Sur macOS, `tray_attach_window` transforme le clic sur l'icône de barre des menus en fenêtre attachée.
- **Zone de notification et menus** : tray en mode menu ou mode attach, menus contextuels dynamiques.
- **Intégration système** : boîtes de dialogue fichiers, glisser-déposer, presse-papiers, raccourcis globaux, démarrage automatique, notifications, associations de fichiers et surveillance de fichiers (`fs_watch`).

## Limites connues (liste honnête · v1.0.1)

| Élément | État |
|---|---|
| Proxy par fenêtre sur macOS (`per_window_proxy`) | **Non supporté.** `proxyConfigurations` de WebKit n'est exposé que via une surcouche Swift sans classe Objective-C instanciable. Inscrit dans `must_not_have`. |
| Isolation du stockage / mode privé par fenêtre sous Android | Non fourni par l'API Android WebView |
| CDP (Chrome DevTools Protocol) | Complet sous Windows uniquement (WebView2). Renvoie `NotSupported` pour les sous-WebViews sous macOS/Linux |
| Saisie virtuelle `input.*` | Implémentée sous Windows uniquement |
| IPC binaire non « zéro copie » | Sur macOS/Linux, les trames binaires sont envoyées en texte base64 découpé (pas de zéro copie) |
| Mises à jour delta du bundle `.app` | La signature du bundle complet impose un staging complet sur macOS (delta possible sur le binaire seul) |
| Validation sur appareils mobiles physiques | Compilation et CI sur simulateurs/émulateurs vérifiées, mais **les tests sur appareils réels sont reportés** (aucun appareil disponible) |
| Audit externe et signature des installateurs | Aucun audit externe indépendant n'a encore été commandé ; les binaires Release officiels ne sont pas signés par certificat ni notariés |

La comparaison détaillée et sourcée face à Tauri 2 et Wails 3 se trouve dans [COMPARISON_TAURI2_WAILS3.md](https://github.com/WindChenhy/zilt/blob/main/docs/COMPARISON_TAURI2_WAILS3.md).
