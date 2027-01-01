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
    details: "プロセス外プラグインの監視管理、権限マトリクス、逆方向 RPC をサポート。30 個の公式プラグイン（10 Node + 20 純 Zig ネイティブ）を用意。"
  - icon: 🤖
    title: "Agent 時代のための設計"
    details: "MCP stdio サーバーと Agent ライフサイクルツール、コマンド内省、`zilt shot` スクリーンショット機能を内蔵。"
---

## テンプレート別チュートリアル

| チュートリアル | テンプレート / フレームワーク | 作るもの |
|---|---|---|
| [ノートアプリ](/ja/guide/tutorial-notes) | Vanilla | 2 ペインのノートアプリ：ネイティブファイルダイアログで JSON 入出力、500ms デバウンス自動保存、文字数カウント |
| [TODO リスト（Vanilla）](/ja/guide/first-app) | Vanilla | トレイ常駐の TODO：コマンド/イベント、トレイメニュー、グローバルホットキー、ACL、パッケージング |
| [TODO リスト（React + TypeScript）](/ja/guide/tutorial-react-todo) | react-ts | 自動生成 TS 型バインディング、React 統合、`zig build dev` HMR |
| [チュートリアル一覧](/ja/guide/tutorials) | — | テンプレート / フレームワーク / アプリ種別から選ぶ |

## どこから始めるか

| 目的 | おすすめの入口 |
|---|---|
| Zilt を初めて知った | [学習ロードマップと基本概念](/ja/guide/learning-path)：10 分でプロジェクト構成と基本概念を整理し、7 ステップのルートを提示 |
| すぐにアプリを作りたい | [実践チュートリアル：最初の完全なアプリ](/ja/guide/first-app)：トレイ・ホットキー・ACL 強化・パッケージングを備えた Todo アプリをゼロから |
| API / 設定 / イベント / WML / ACL を調べたい | [API・設定チートシート](/ja/guide/api-cheatsheet) |
| エラーが出た、または対応プラットフォームを知りたい | [FAQ・トラブルシューティング](/ja/guide/faq)、[プラットフォーム能力と制限](/ja/guide/platform-matrix) |
| コミュニティに参加したい | [コミュニティガイド](/ja/community/)：質問、提案、作品紹介、翻訳、コントリビューション |

::: tip コミュニティとドキュメント
質問は [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) へどうぞ（英語での投稿も歓迎です）。[コミュニティガイド](/ja/community/) もご覧ください。
:::
