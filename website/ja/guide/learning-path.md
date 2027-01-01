# 学習ロードマップと基本概念

Zilt に初めて触れる方へ。このページでは数分で全体像（プロジェクトの中身、ビルドの流れ、押さえるべき概念）を整理し、「テンプレートを動かす」から「自分のアプリを公開する」までの最短ルートを提示します。詳しい実装は各ガイドへ進んでください。

## 1. Zilt とは（1 分でわかる概要）

Zilt は「フロントエンドをシステム WebView で動かし、バックエンドを Zig で書く」ための一式をオールインワンで提供します：

- **フロントエンド**：HTML / CSS / JS、または任意のフレームワーク（Vue / React / Svelte / Solid / Preact / Angular / Vanilla / HTMX のテンプレートあり）。
- **バックエンド**：Zig で単一バイナリにコンパイル。GC なし、ブラウザエンジンの同梱なし、**ローカル HTTP サーバーも起動しません**。
- **通信**：すべてシステム WebView のネイティブメッセージ経路（Windows WebView2 `postMessage`、macOS/iOS `WKScriptMessageHandler`、Linux WebKitGTK script message、Android `WebMessageListener`）を使用。ページ資産はカスタムスキーム（`https://zilt.app`・`zilt://app`）や `WebViewAssetLoader` を通じてバイナリに埋め込まれたリソースから直接配信されます。
- **機能**：ウィンドウ／マルチウィンドウ、IPC・イベント・ストリーム、capability ACL、スコープ付きファイルアクセス、SQLite / HTTP / WebSocket、トレイ／メニュー／グローバルホットキー／通知／ディープリンク、プラグインホスト、差分更新とロールバック、NSIS / MSI / MSIX / deb / rpm / AppImage / DMG / APK / AAB パッケージ、iOS / Android シェルプロジェクト、MCP と AI Agent 連携。

実行モデル（簡略図）：

```text
┌────────────────────── システム WebView（ページ + 注入される window.zilt ランタイム）──────────┐
│   frontend: invoke / emit / on / channel / store / fs / sql / http / window / tray / …       │
└───────────────────────────────────▲───────────────────────────┬───────────────────────────────┘
                        上り（JSON / バイナリ）        下り（イベント / 戻り値）
┌───────────────────────────────────┴───────────────────────────▼───────────────────────────────┐
│ Zig dispatch：組み込み（__zilt.*） → カスタムコマンド（src/commands.zig） → プラグイン（<p>.<c>）│
│   ├─ security.allowed：オリジン信頼 → deny リスト → capability ACL → リソース scope           │
│   └─ 各プラットフォームのネイティブ実装：window / fs / sql / http / tray / 通知 / updater …   │
└───────────────────────────────────────────────────────────────────────────────────────────────┘
```

5 プラットフォームは**同一のフロントエンドランタイム**と**同一の認可モデル**を共有し、各ターゲットはトランスポートとネイティブ実装だけを差し替えます。能力ごとの対応状況と既知の限界は [プラットフォーム能力と制限](/ja/guide/platform-matrix) を参照してください。

## 2. Zilt プロジェクトの中身

`zilt new` が生成するプロジェクトは **vendored（自己完結）方式**です。フレームワークのソースがプロジェクト内にコピーされるため、Zig パッケージのハッシュ取得が不要で、オフラインでもビルドできます。

```text
my-app/
├─ src/
│  ├─ main.zig          エントリ：Config（タイトル/サイズ/トレイ/メニュー/ホットキー/更新…）+ zilt.run
│  ├─ commands.zig      JS → Zig コマンド（pub fn が自動的にフロントエンドへ公開される）
│  ├─ events.zig        JS → Zig イベントハンドラ
│  ├─ app_config.zig    commands / events / assets + security（ACL ホワイトリスト）を組み立てる
│  ├─ project.zig       アプリ識別情報とフロントエンド設定：app_name / app_id / version / icon / frontend…
│  ├─ app_meta.zig      ビルド時に生成されるメタデータ（名前 / id / バージョン / flavor 等）
│  ├─ zilt/             同梱フレームワークソース（5 プラットフォームの実装を含む）
│  ├─ tools/            ビルド補助、バインディング生成、パッケージングツールのソース
│  └─ mobile_*.zig      モバイルライブラリのエントリ
├─ frontend/            フロントエンド（テンプレート。bindings/ は zig build gen の生成物）
├─ packages/            6 つの独立 Zig パッケージ（http / ws / sqlite / mysql / postgres / plugin-kit）
├─ build.zig            ビルドステップ：frontend / run / dev / gen / test / bundle / pack …
├─ zilt.config.json     flavor（dev / beta / prod）の継承定義
├─ zilt.dev.json / zilt.beta.json / zilt.prod.json   環境ごとの上書きファイル
└─ build.zig.zon        Zig 依存と minimum_zig_version（0.17.1 必須）
```

`zig build run` の裏側で起きていること：

1. `build.zig` が `src/project.zig` と flavor JSON を読み、アプリ識別情報（名前 / app_id / バージョン / アイコン）とフロントエンド設定を解決；
2. `frontend.dist` を走査し、内容アドレス方式の埋め込みアセット表（`zilt_assets`）を生成（アセットは最終的にバイナリへコンパイル）；
3. Zig バックエンドをコンパイルしフレームワークとリンク、成果物は `zig-out/bin/` へ；
4. 実行時に `window.zilt` ランタイム JS が注入され、ページは `window.zilt.invoke(...)` でバックエンドコマンドを呼び、バックエンドは `ctx.emit(...)` でイベントを送ります。

## 3. まず覚える 6 つの概念

| 概念 | ひとことで | 詳しく |
|---|---|---|
| Command / Event / Channel | 結果が要るときは `invoke`（Command）、通知・プッシュは `emit` / `on`（Event）、大量データやバイナリは `channel` | [コマンドと IPC](/ja/guide/commands-ipc) |
| 組み込み API `window.zilt.*` | Zig を書かずに JS から `store` / `fs` / `sql` / `http` / `ws` / `dialog` / `window` / `tray` / `menu` / `hotkey` / `notification` などを直接呼べる | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network)、[トレイ・メニュー・ホットキー・ディープリンク](/ja/guide/menus-tray-hotkeys) |
| Capability ACL と Scope | 既定は fail-closed。コマンド、イベント送受信、`fs` / `http` / `shell` のリソースをウィンドウとオリジン単位のホワイトリストで認可 | [セキュリティと ACL](/ja/guide/security-acl) |
| Flavor（dev / beta / prod） | 同じコードでアプリ名、App ID（データディレクトリを分離）、更新チャネル、ウィンドウ・セキュリティ設定を環境ごとに上書き | [クイックスタート](/ja/guide/getting-started) |
| パッケージングと更新 | Windows / Linux / macOS / モバイルのパッケージ群。更新は ed25519 署名検証 + 差分パッチ + ヘルスチェック失敗時の自動ロールバック | [パッケージングと更新](/ja/guide/packaging-updates) |
| プラグイン（プロセス外） | 独立した監視付きプロセス + manifest + 権限マトリクス + 逆方向 RPC。JS からは `<プラグイン名>.<コマンド名>` で呼び出す | [プラグイン](/ja/guide/plugins) |

初心者がつまずきやすい命名ルールが 2 つあります：

1. **カスタムコマンドの引数キーは camelCase → snake_case に自動変換されません**：Zig の構造体が `file_path` なら、JS も `{ file_path: '...' }` を渡します。両側とも `snake_case` で統一するのが安全です。
2. **動的メモリを返すときは `ctx.allocator` を使う**：`std.fmt.allocPrint(ctx.allocator, ...)` のように確保し、スタック上のバッファを返してはいけません。

## 4. 推奨学習ルート

### 4.1 7 ステップのメインルート（各ステップに検証可能な成果物）

| 段階 | 目標 | 読むページ | 確認方法 |
|---|---|---|---|
| 1. 準備 | Zig 0.17.1 と OS 依存を導入し、doctor をすべて通過 | [クイックスタート](/ja/guide/getting-started) §1 | `zig build doctor` |
| 2. 動かす | テンプレートからプロジェクトを作り最初のウィンドウを開く | [クイックスタート](/ja/guide/getting-started) §2 | `zilt new ...` → `zig build run` |
| 3. バックエンド | コマンド、戻り値、エラー、イベント、ストリーム | [コマンドと IPC](/ja/guide/commands-ipc) | `invoke('greet', { name: 'Zilt' })` |
| 4. 画面 | ページ、埋め込みアセット、TS バインディング、dev モード | **[実践チュートリアル：最初の完全なアプリ](/ja/guide/first-app)** | `zig build gen` |
| 5. データとシステム API | 設定保存、ファイル、SQLite、HTTP/WS、ダイアログ、サブプロセス、トレイ、ホットキー、通知 | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network)、[トレイ・メニュー・ホットキー・ディープリンク](/ja/guide/menus-tray-hotkeys) | 各章のコピペ例 |
| 6. セキュリティ強化 | `"*"` を明示的 capability に置き換え、scope・CSP・Isolation を設定 | [セキュリティと ACL](/ja/guide/security-acl) | 制限後もアプリが動作する |
| 7. 公開と発展 | アイコン、パッケージ、自動更新；マルチウィンドウ / プラグイン / モバイル / MCP | [パッケージングと更新](/ja/guide/packaging-updates)、[マルチウィンドウと子 WebView](/ja/guide/windows-webviews)、[プラグイン](/ja/guide/plugins)、[モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent) | `zig build bundle`（Windows）/ `zig build pack`（Linux） |

::: tip 最短で体験するなら
どこから始めるか迷ったら、**[実践チュートリアル：最初の完全なアプリ](/ja/guide/first-app)** に沿って Todo アプリをゼロから作りましょう。プロジェクト作成 → Zig コマンド → フロントエンド → トレイとホットキー → ACL の絞り込み → アイコン・バージョン → パッケージまで、動かせる完全なコードで進めます。
:::

### 4.2 バックグラウンド別の読み方

- **フロントエンド開発者**：クイックスタート → チュートリアル → データ保存・ファイル・ネットワーク → セキュリティと ACL。フレームワークテンプレート（Vue / React / Svelte…）はクイックスタート §2 で選べます。
- **Zig / バックエンド開発者**：学習ロードマップ（本ページ）→ コマンドと IPC → プラグイン → パッケージングと更新。
- **Tauri 2 / Wails 3 からの移行**：プラットフォーム能力と制限（項目別比較と既知の限界）→ コマンドと IPC → セキュリティと ACL → トレイ・メニュー・ホットキー・ディープリンク。
- **AI Agent 向けにツール面を用意したい**：[モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent) §2（`commands.zig` の関数が自動的に MCP ツールになります）。

## 5. 実コードを読める場所

- **アプリテンプレート**：リポジトリの `templates/` にある 12 種（`zilt new --list`：vanilla / htmx / vue / react / svelte / solid / preact / angular と TS 派生）および `templates/mobile/` のモバイルシェル。
- **プラグイン例**：`plugins/demo`（Zig：echo / fail / emit / ホスト fs / ホスト http / メニュー / 設定）と `plugins/pilot-store`（Node、自前の状態管理）。
- **公式プラグイン**：`plugins/official/` の公式プラグイン 30 個——外部依存なしの Node MCP プラグイン 10 個（github / llm / rss / backup / markdown / crypto / cron / archive / diff / upload）と純 Zig ネイティブバイナリプラグイン 20 個（vault / s3 / webhook / compress / excel / notes / image-info / data-convert / json-schema / template / mime / datetime / semver / dotenv / text-utils / path-tools / calculator / color / uuid / validate）。一覧は [公式プラグイン一覧](/ja/guide/official-plugins) を参照。
- **独立パッケージの利用例**：`examples/standalone-packages/`（デスクトップシェルなしで 6 つの独立 Zig パッケージだけを使う）。
- **完全マニュアル**：[docs/ZILT.md](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md)（アーキテクチャ、77 能力マトリクス、設定、設計判断、既知の限界）、[docs/PLUGIN_API.md](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md)（ソース生成のプラグイン API リファレンス）、[docs/WML.md](https://github.com/WindChenhy/zilt/blob/main/docs/WML.md)（`data-zilt-*` 宣言的バインディング仕様）。

## 6. 困ったときは

1. まず **[FAQ・トラブルシューティング](/ja/guide/faq)** を確認（環境、ビルド、IPC・権限、パッケージング・更新、モバイル）。
2. API 名・設定フィールド・イベント一覧は **[API・設定チートシート](/ja/guide/api-cheatsheet)** で検索。
3. 解決しない場合は `zilt doctor` の出力、バージョン情報、最小再現を添えて [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) へ（投稿テンプレートは [コミュニティガイド](/ja/community/)）。
