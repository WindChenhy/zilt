# クイックスタート

このガイドでは、ソースコードから最初の Zilt アプリを作成して実行する手順を説明します。Zilt が生成するプロジェクトは **vendored（ソース同梱）形式**です。スキャフォールドがフレームワークのランタイムソース（`src/zilt`、`src/tools`）を新規プロジェクトに直接コピーするため、Zig のパッケージマネージャーで外部からフレームワークを取得せずに独立してビルドできます。

## 1. 環境要件

| 依存項目 | バージョン | 補足 |
|---|---|---|
| Zig | **0.17.1** | `build.zig.zon` の `minimum_zig_version` と一致させてください。Zig 0.x はマイナー間で構文互換性がありません |
| Windows | Windows 10/11 + WebView2 Runtime | NSIS インストーラーには `makensis` が必要です |
| macOS | Xcode Command Line Tools | macOS SDK と `codesign`（ローカルでは無料の ad-hoc 署名が可能）を使用します |
| Linux | GTK4 + WebKitGTK 6.0 開発パッケージ（標準） | Ubuntu/Debian の例：`libgtk-4-dev`、`libwebkitgtk-6.0-dev`、`pkg-config`。GTK3 legacy も利用可能 |
| フロントエンド（任意） | Node.js 20+ | `vanilla` テンプレートは Node ビルド不要。Vue/React 系テンプレートは各 `package.json` に従います |

## 2. リポジトリの取得と環境チェック

::: warning 現在のスキャフォールド配布状況（正直なお知らせ）
`npm create zilt-app` に対応する npm パッケージは **まだ npm registry に公開されていない**ため、現時点では失敗します。以下のソースコード方式をご利用ください（独立した CLI バイナリ配布と npm 公開は次の計画です）。
:::

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build            # フレームワーク・ツール・zilt CLI を zig-out/bin/ にビルド
zig build doctor     # Zig / WebView / GTK / パッケージングツールの環境チェック
```

## 3. 新規プロジェクトの作成

スキャフォールドは `zilt` リポジトリ直下の `src/` と `templates/` を参照するため、**clone した `zilt` ディレクトリのルートで実行**してください。

### 方法 A：`zilt new`（全 OS 共通・macOS 推奨）

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t vanilla

# Windows（PowerShell または CMD）
.\zig-out\bin\zilt.exe new ..\my-app -t vanilla
```

主なオプション：

- `-t, --template <名前>`：フロントエンドテンプレート名
- `-n, --name <名前>`：プロジェクト名（英数字・`-`・`_`、既定値 `my-zilt-app`）
- `--list`：利用可能なテンプレート一覧を表示

### 方法 B：`zig build init`（Windows / Linux ホストのみ）

macOS ホストには `zig build init` が登録されていないため、方法 A をご利用ください。

```sh
ZILT_INIT_TEMPLATE=vanilla ZILT_INIT_NAME=my-app zig build init
```

利用可能な 12 種のテンプレート：`vanilla`、`vue`、`react`、`svelte`、`solid`、`preact`、`htmx`、`angular`、および TypeScript 版 `vue-ts`、`react-ts`、`svelte-ts`、`preact-ts`。

## 4. 実行と開発

```sh
cd ../my-app

zig build dev         # 開発モード（Windows は内蔵 zilt-dev、Linux / macOS は scripts/dev.sh）
zig build run         # 内蔵アセットで実行
zig build gen         # TypeScript バインディングと能力マニフェストを生成
zig build test        # テスト実行
zig build pack        # 現在の OS 向けリリースパッケージを生成
```

::: tip 初めての Zilt？
まず [学習ロードマップと基本概念](/ja/guide/learning-path) で全体像を掴みましょう。手を動かしたい方は [実践チュートリアル：最初の完全なアプリ](/ja/guide/first-app) へ。Vite 系テンプレートでは先に `cd frontend && npm install` と `zig build frontend` を実行してから `zig build run` します（vanilla / htmx は不要）。エラーが出たら [FAQ・トラブルシューティング](/ja/guide/faq) を確認してください。
:::

### 生成されるプロジェクト構成

```text
my-app/
├── build.zig / build.zig.zon   # ビルドスクリプト（vendored ソース込み）
├── src/
│   ├── main.zig                # zilt.Config と zilt.run のエントリーポイント
│   ├── commands.zig            # フロントエンドに公開する Zig 関数
│   ├── events.zig              # イベント定義
│   └── app_config.zig          # セキュリティ ACL・権限設定
├── frontend/                   # Web フロントエンド
└── zilt.config.json            # dev / beta / prod flavor の上書き設定
```

## 5. 次のステップ

- 全体像と学習順序：[学習ロードマップと基本概念](/ja/guide/learning-path)
- チュートリアルで 1 つのアプリを作る：[実践チュートリアル：最初の完全なアプリ](/ja/guide/first-app)
- 前後端連携：[コマンドと IPC](/ja/guide/commands-ipc)
- 権限の絞り込み：[セキュリティモデルと ACL](/ja/guide/security-acl)
- 配布と自動更新：[パッケージング・署名・更新](/ja/guide/packaging-updates)
- API・設定フィールド・イベント一覧：[API・設定チートシート](/ja/guide/api-cheatsheet)
- エラー対処：[FAQ・トラブルシューティング](/ja/guide/faq)
- 困ったときは：[Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) へ `zilt doctor` の出力を添えて投稿してください
