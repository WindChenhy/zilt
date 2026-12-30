---
layout: home

hero:
  name: Zilt
  text: "Zig + システム WebView クロスプラットフォームフレームワーク"
  tagline: "非 GC 単一バイナリ · 極小インストーラー · 厳密な ACL · 差分更新とロールバック · デスクトップ & モバイル"
  image:
    src: /logo.svg
    alt: "Zilt ロゴ"
  actions:
    - theme: brand
      text: "クイックスタート"
      link: /ja/guide/getting-started
    - theme: alt
      text: "プラットフォーム一覧"
      link: /ja/guide/platform-matrix
    - theme: alt
      text: "コミュニティに参加"
      link: https://github.com/WindChenhy/zilt/discussions

features:
  - icon: ⚡
    title: "極小サイズとネイティブ性能"
    details: "GC を持たない Zig バックエンドが OS の WebView（WebView2 / WKWebView / WebKitGTK）を直接駆動。v1.0.1 の Windows インストーラーは約 1.37 MB。"
  - icon: 🔒
    title: "デフォルトで厳密な ACL"
    details: "コマンド・イベント購読・イベント受信はすべて capability 許可リストで制御。Isolation Pattern、CSP、プラグインの実行時権限に対応。"
  - icon: 🔄
    title: "差分更新と自動ロールバック"
    details: "ed25519 署名と SHA-256 で検証するバイナリ差分パッチ、ヘルスチェック失敗時の自動ロールバックと自動再起動。GitHub Releases だけで無料配布可能。"
  - icon: 🖥️
    title: "5 プラットフォーム対応"
    details: "Windows / macOS / Linux（標準 GTK4）に加え iOS / Android。77 項目の独立機能を登録し、マルチウィンドウや子 WebView に対応。"
  - icon: 🧩
    title: "プラグイン基盤 v2"
    details: "プロセス外プラグインの監視管理、権限マトリクス、逆方向 RPC をサポート。10 個の公式プラグインを用意。"
  - icon: 🤖
    title: "Agent 時代のための設計"
    details: "MCP stdio サーバーと Agent ライフサイクルツール、コマンド内省、`zilt shot` スクリーンショット機能を内蔵。"
---

::: tip コミュニティとドキュメント
質問は [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) へどうぞ（英語での投稿も歓迎です）。[コミュニティガイド](/ja/community/) もご覧ください。
:::
