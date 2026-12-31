# API・設定チートシート

このページは「名前を調べる」ためのリファレンスです：`window.zilt` のトップレベル API 索引、`Config` のよく使うフィールド、CLI サブコマンド、ACL / Scope 構文、WML 属性、イベント一覧。各 API の完全な引数と動くサンプルはリンク先のガイドにあります。

::: info バージョン基準
本ページは **Zilt 1.0.1** のソースと [API 凍結リスト](https://github.com/WindChenhy/zilt/blob/main/docs/API_FREEZE.md) に基づきます（1.x では削除・改名・既存セマンティクスの変更なし）。より詳細な引数・戻り値はソースと生成される TypeScript バインディングを参照してください。
:::

## 1. `window.zilt` トップレベル API マップ（1.0 凍結 46 項目）

### 1.1 通信・ランタイム・ライフサイクル

| API | 要点 / 主なメソッド | 詳細 |
|---|---|---|
| `invoke(method, args)` | バックエンドコマンドや組み込み機能を呼ぶ Promise。引数キーは `snake_case` のまま | [コマンドと IPC](/ja/guide/commands-ipc) |
| `emit(name, payload)` | フロントエンド → バックエンドのイベント（fire-and-forget）。`events.zig` で受信 | [コマンドと IPC](/ja/guide/commands-ipc) |
| `on(name, cb)` | バックエンドイベントを購読。解除関数 `off()` を返す | [コマンドと IPC](/ja/guide/commands-ipc) |
| `channel.create(opts)` | ストリームチャネル `{ id, send, close }`。`maxInFlight` によるバックプレッシャーとバイナリフレーム対応 | [コマンドと IPC](/ja/guide/commands-ipc) |
| `commands.metadata()` | 実行時コマンドメタデータ（TS codegen と同源。組み込みルート名の確認に便利） | [コマンドと IPC](/ja/guide/commands-ipc) |
| `app.quit(code?)` / `app.restart()` | 終了 / 再起動 | — |
| `eval(script)` | 現在の WebView で JS を実行して結果を返す | [モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent) |
| `version` | ランタイムのバージョン文字列（プロパティ） | — |
| `log(level, msg)` | フロントエンドログをフレームワークログへ出力 | [モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent) |
| `startDragging()` / `drag.start(files)` | ウィンドウをドラッグ / ファイルをドラッグ開始 | — |
| `binary.request(size)` | 共有バイナリバッファを要求（Windows は SharedBuffer） | — |
| `services.{list,status,start,stop}` | headless/server のサービスセッション管理 | — |
| `inspector.*` | ページ内要素インスペクタ（`open/close/active/report/inspect/pick`） | [モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent) |
| `wml.*` | 宣言的 HTML バインディング制御（`window.zilt.wml.enable()`） | [コマンドと IPC](/ja/guide/commands-ipc) |

### 1.2 ウィンドウと WebView

| API | 主なメソッド（長い一覧はグループの目安。正確なシグネチャはガイド参照） | 詳細 |
|---|---|---|
| `window.*` | `create(opts)`、`list()`、`state(id?)`、`close/show/hide/focus/destroy(id?)`、`minimize/maximize/restore/toggleMaximize/center(id?)`、`fullscreen(enabled,id?)`、`fullscreenOnMonitor(index,id?)`、`setSimpleFullscreen(enabled,id?)`、`setSize/setPosition/setTitle/setIcon/setScreen(id?)`、`setMinMax/setTheme/setButtonState(opts,id?)`、`setDecorations/setResizable/setAlwaysOnTop/alwaysOnTop/setAlwaysOnBottom/skipTaskbar/setAllWorkspaces/setShadow/setFocusable/setEnabled/setContentProtected/setIgnoreCursorEvents/setCursor/setCursorVisible/setCursorGrab/setCursorPosition(id?)`、`startDragging/startResizeDragging(id?)`、`reparent(newParentId,id?)` | [マルチウィンドウと子 WebView](/ja/guide/windows-webviews) |
| `webview.*` | `reload/stop/back/forward/history`、`zoom/getZoom`、`devtools/closeDevtools/getDevtoolsState`、`loadHTML`、`print`、`printToPdf`（Win）、`setUserAgent`、`clearStorage/getCookies/clearCookies`、`find`、`onNewWindow(handler)`、`cdp/captureScreenshot/setExtraHeaders`（Win）、`cancelDownload/settingsProbe` | [マルチウィンドウと子 WebView](/ja/guide/windows-webviews) |
| `webviews.*` | `create`、`remove`、`navigate`、`setBounds`、`focus`、`list`、`reparent`、`setUserAgent`、`setBrowserAccelerators`、`cdp`、`eval`（子 WebView、デスクトップ 3 プラットフォーム） | [マルチウィンドウと子 WebView](/ja/guide/windows-webviews) |
| `windowState.*` | `get()`、`save()`（ウィンドウ状態の永続化） | [マルチウィンドウと子 WebView](/ja/guide/windows-webviews) |

### 1.3 データ・ネットワーク・システム連携

| API | 主なメソッド | 詳細 |
|---|---|---|
| `store.*` | `get(key)`、`set(key, value)`（値を文字列化）、`remove(key)`、`keys()`、`all()` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `fs.*` | `read/write/append/exists/remove/mkdir/removeDir/readDir/stat/rename/copy/roots`、`watch/unwatch`、`readStream`（既定 scope=`appData`、ACL scope 必須） | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `sql.*` | `query(db, sql, params?, engine?)`、`execute(...)`、`migrate(db, version, statements, engine?)`（既定 `sqlite`、`mysql` / `postgresql` に切替可） | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `http.*` | `request(opts)`、`stream(opts, onChunk)`、`upload(opts)`、`uploadResumable(opts)` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `ws.*` | `connect(url, opts?)` → id、`send(id, data)`、`close(id, code?, reason?)`、`on(id, cb)` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `dialog.*` | `openFile`、`pickFiles`、`saveFile`、`pickFolder`、`messageBox`（デスクトップは同期モーダル。モバイルは `mobile.dialog.*` / `mobile.pick`） | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `clipboard.*` | `read(format?)`、`writeText(text)`、`writeHtml(html)`、`writeFiles(files)` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `notification.*` | `show(opts)`、`update(opts)`、`status()`、`schedule(opts)` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `process.*` | `spawn({ id, argv, path? })`、`kill(id, signal?)`、`list()`、`on(id, cb)`（`shell:` scope 必須） | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `system.*` | `info('all'\|'os'\|'monitors')`、`os()`、`monitors()`、`cursorPosition()`、`adminRestart(argv?)` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `shell.*` / `opener.*` | `openUrl`、`openPath`、`reveal`（`external_links` ポリシーの対象） | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `autostart.*` | `query()`、`enable(args?)`、`disable()`、`toggle()` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `appearance.apply(opts)` | ウィンドウ外観（例：`cornerPreference`） | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `taskbar.*` | `progress`、`clearProgress`、`overlay`、`clearOverlay`、`tooltip`、`flash`、`badge`、`badgeCount` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| `path.*` | `join`、`dirname`、`basename`、`extname`、`normalize`（すべて Promise） | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |

### 1.4 デスクトップ統合・セキュリティ・エコシステム

| API | 主なメソッド | 詳細 |
|---|---|---|
| `menu.*` | `list()`、`add(opts)`、`set(path, opts)`、`remove(path)`、`popup(x, y)` / `show_menu(x, y)` | [トレイ・メニュー・ホットキー・ディープリンク](/ja/guide/menus-tray-hotkeys) |
| `tray.*` | `setTooltip(text)`、`setIcon(icon)`、`setDarkIcon(icon)`、`setClick(...)` | [トレイ・メニュー・ホットキー・ディープリンク](/ja/guide/menus-tray-hotkeys) |
| `hotkey.*` | `register(id, accel)`、`unregister(id)`、`list()`（実行時グローバルホットキー登録） | [トレイ・メニュー・ホットキー・ディープリンク](/ja/guide/menus-tray-hotkeys) |
| `acl.*` | `list()`、`grant(kind, pattern)`、`revoke(kind, pattern)`（実行時許可は `<appData>/acl.json` に永続化） | [セキュリティと ACL](/ja/guide/security-acl) |
| `plugins.*` | `status()`、`restart(name)`、`settings(name)`、`setSetting(name, key, value)`、`permissions.{list,respond,grant,revoke}` | [プラグイン](/ja/guide/plugins) |
| `updater.*` | `info()`、`check()`。更新イベント `updateInfo` / `updateStaged` / `updaterFailed` | [パッケージングと更新](/ja/guide/packaging-updates) |

### 1.5 モバイル専用（デスクトップでは `MobileNotAvailable` を返す）

| API | 主なメソッド | 詳細 |
|---|---|---|
| `mobile.*` | `share`、`haptic`、`pick`、`save`、`pickFolder`、`location`、`biometric.{available,authenticate}`、`dialog.{message,confirm,ask}` | [モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent) |
| `barcode.scan(opts)` | カメラでバーコード/QR を読み取り（Promise） | [モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent) |
| `nfc.{read,write}` | NFC NDEF の読み書き（ハードウェアなしは `NfcUnavailable`） | [モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent) |
| `push.register(opts)` | APNs / FCM 登録（結果は `pushNotification` イベント） | [モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent) |
| `nativePlugins.{list,invoke}` | iOS / Android ネイティブ側のプラグイン呼び出し | [モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent) |

## 2. `Config`（`src/main.zig`）のよく使うフィールド

| フィールド | 説明 | 詳細 |
|---|---|---|
| `title` / `width` / `height` / `x` / `y` / `url` | メインウィンドウのタイトル、初期サイズ・位置、入口 URL（埋め込み既定 `https://zilt.app/index.html`） | [マルチウィンドウと子 WebView](/ja/guide/windows-webviews) |
| `resizable` / `decorations` / `titlebar_overlay` | リサイズ可否、ネイティブ枠、オーバーレイタイトルバー（`data-zilt-drag-region` 併用） | [マルチウィンドウと子 WebView](/ja/guide/windows-webviews) |
| `transparent` / `vibrancy`（macOS）/ `background_color` | 透明背景、すりガラス素材、WebView 既定背景色（`0xRRGGBB`） | [マルチウィンドウと子 WebView](/ja/guide/windows-webviews) |
| `always_on_top` / `skip_taskbar` / `min_width` / `min_height` / `max_width` / `max_height` | 最前面、タスクバー非表示、サイズ上下限 | [マルチウィンドウと子 WebView](/ja/guide/windows-webviews) |
| `close_requested_event` | 閉じる操作で先に `windowCloseRequested` を送り、フロントエンド確認後に閉じる | [マルチウィンドウと子 WebView](/ja/guide/windows-webviews) |
| `state_key` / `persist_window_state` | `label` 単位で位置・サイズ・最大化・全画面を永続化 | [マルチウィンドウと子 WebView](/ja/guide/windows-webviews) |
| `icon` | ウィンドウ/トレイ/実行ファイルの既定アイコン（`null` = 内蔵） | [クイックスタート](/ja/guide/getting-started) |
| `tray` / `close_to_tray` | トレイ（`tooltip` / `icon` / `menu` / `attach_window`）、閉じたらトレイへ | [トレイ・メニュー・ホットキー・ディープリンク](/ja/guide/menus-tray-hotkeys) |
| `menu` / `hotkeys` | ネイティブメニューバー（`MenuItem`）、コンパイル時グローバルホットキー | [トレイ・メニュー・ホットキー・ディープリンク](/ja/guide/menus-tray-hotkeys) |
| `deep_link` / `single_instance` / `single_instance_key` | プロトコル・ファイル関連付け（`scheme` / `file_ext` / `register`）、単一インスタンス保護と HMAC 鍵 | [トレイ・メニュー・ホットキー・ディープリンク](/ja/guide/menus-tray-hotkeys) |
| `security` | `csp` / `headers` / `navigation_origins` / `external_links` / `capabilities` / `deny_commands` / `deny_events` / `freeze_prototype` 等 | [セキュリティと ACL](/ja/guide/security-acl) |
| `isolation` | Isolation Pattern（`{ .key_hex = "<64 hex>" }`） | [セキュリティと ACL](/ja/guide/security-acl) |
| `plugins` / `plugin_sandbox` / `plugin_permissions` | プラグインソース、サンドボックス政策（`.auto` / `.strict` / `.off`）、権限政策（`.allow` / `.prompt` / `.deny`） | [プラグイン](/ja/guide/plugins) |
| `update` | `manifest_url` / `public_key_hex` / `current_version` / `exe_name` / `channel` / `github_repo` / `auto_restart` / `check_interval_min` | [パッケージングと更新](/ja/guide/packaging-updates) |
| `store_encrypted` | 暗号化 `store`（Windows DPAPI。Linux の平文保存の境界はデータガイド参照） | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |

> Flavor 上書き：`zilt.dev.json` / `zilt.beta.json` / `zilt.prod.json` と `zilt.config.json` の `flavors` でビルド時に `app_name` / `app_id` / `update_channel` / `window` / `security` を上書きできます。`zig build -Dflavor=prod` または `zilt build --flavor prod` で選択（[クイックスタート](/ja/guide/getting-started)）。

## 3. CLI サブコマンド（1.0 凍結 14 項目）

| サブコマンド | 概要 |
|---|---|
| `version` | バージョンを表示 |
| `help` | ヘルプ（`-h` / `--help`） |
| `doctor` | 環境自己診断。`--json` は機械可読、`--gtk=gtk3` は GTK3 legacy を確認 |
| `info` | 現在のプロジェクト設定の要約を表示 |
| `new <dir> [-t テンプレート] [-n 名前]` | 自己完結プロジェクトを生成。`--list` で全テンプレート（フレームワークリポジトリのルートで実行） |
| `build [--flavor dev\|beta\|prod] [--config extra.json]` | `zig build` のラッパー。flavor/設定とビルド引数を転送 |
| `upgrade [dir]` | プロジェクト内の vendored フレームワークを更新。`--check` は差分のみ、`--framework-root <path>` でソース指定 |
| `icon <in.png> [-o out.ico] [--sizes 16,32,48,256]` | PNG を複数サイズの `.ico` に変換 |
| `shot [app] [-o out.png] [--settle ms] [--timeout ms]` | アプリを起動してスクリーンショット（Windows / macOS / Linux デスクトップ） |
| `mcp [app]` | MCP stdio でアプリを起動（`zilt mcp agent` は Agent モード） |
| `plugin ...` | プラグインの雛形/管理（`zilt plugin new ...`、`publish`、`registry ...`） |
| `mobile ...` | モバイルシェルとビルド：`mobile init/doctor/build/run`（`--platform ios\|android`） |
| `npm-pack` | `@zilt/runtime` npm パッケージを作成 |
| `self-update` | CLI の自己更新（`--manifest --pubkey [--github] [--channel]`） |

## 4. ACL と Scope クイックリファレンス

### 4.1 `Capability` フィールド（`src/app_config.zig` の `security.capabilities`）

| フィールド | 意味 |
|---|---|
| `name` | capability 名（調査用） |
| `windows` | 適用するウィンドウ `label` の一覧（メインは既定で `"main"`） |
| `local` | ローカルアプリオリジンに適用するか（既定 `true`） |
| `remote_origins` | 追加で許可するリモートオリジン |
| `commands` | 許可するコマンド名。カスタムは関数名、組み込みは内部ルート名（`__zilt.store` 等） |
| `events` | フロントエンドが `emit` できるイベント |
| `receive_events` | フロントエンドが `on` で購読できるイベント |
| `scopes` | リソース許可リスト：`fs:` / `http:` / `shell:` |

### 4.2 Scope 構文

| 種別 | 例 | 説明 |
|---|---|---|
| ファイルシステム | `fs:appData/**`、`fs:documents/*.md` | ルート：`appData` / `appConfig` / `appCache` / `documents` / `downloads` / `desktop` / `pictures` / `videos` / `home` / `temp` / `exe` |
| HTTP | `http:https://api.example.com/*` | URL 前置ワイルドカード |
| サブプロセス | `shell:git` | 実行ファイル名/パターン |

いずれかの capability に空でない `scopes` があるか、実行時許可が存在すると、`fs` / `http` / `shell` は scope 強制モードになります。コンパイル時の `scopes` と実行時の `acl.grant` は和集合、`deny_commands` / `deny_events` はすべての許可に優先します。

## 5. WML 宣言的属性（6 項目、`docs/WML.md`）

| 属性 | 効果 |
|---|---|
| `data-zilt-wml` | `<html>` で WML を有効化（`window.zilt.wml.enable()` と同等） |
| `data-zilt-event="myEvent"` | クリックで `emit('myEvent', { id, value, checked })` |
| `data-zilt-window="close"` | ウィンドウ操作：`close / minimize / maximize / restore / center / hide / show / focus / unmaximize / toggleMaximize / fullscreen / unfullscreen` |
| `data-zilt-target-window="2"` | `data-zilt-window` の対象を数値ウィンドウ id で指定 |
| `data-zilt-openurl="https://..."` | `shell.openUrl` を呼ぶ（`external_links` ポリシーの対象） |
| `data-zilt-confirm="実行しますか？"` | 先にネイティブ確認。キャンセルなら一連の動作を行わない |

実行順序は固定：**confirm → event → openurl → window**。イベント委譲なので動的に挿入した DOM でも自動的に有効になります。

## 6. 主なイベント一覧

購読は `window.zilt.on(name, cb)`（解除関数を返す）。受信には capability の `receive_events` ホワイトリストへの登録が必要です。

| 分類 | イベント名（payload は各ガイド参照） |
|---|---|
| メニュー / トレイ / ホットキー / ディープリンク | `menu`、`trayClick`、`trayHover`、`trayMenu`、`hotkey`、`deepLink` |
| ウィンドウ | `windowCloseRequested`、`windowFocus`、`windowBlur`、`windowMoved`、`windowResized`、`windowDestroyed`、`windowThemeChanged`、`windowScaleFactorChanged`、`windowKeyBinding` |
| データ / ネットワーク | `fsEvent`、`fsChunk`、`httpChunk`、`httpUploadProgress`、`wsEvent`、`processEvent`、`dropFiles`、`clipboardChanged` |
| 更新 | `updateInfo`、`updateStaged`、`updaterFailed` |
| WebView | `webview.new_window`、`webviewEval`、`webviewCdp`、`webviewsCdp`、`webviewPdf` |
| モバイル | `pushNotification`、`mobileDialog`、`mobilePick`、`mobileBarcode`、`mobileNfc`、`mobileLocation`、`mobileBiometric`、`nativePluginResult` |

> バックエンドからの送信：`ctx.emit(name, payload)` / `ctx.emitNull(name)` / `ctx.emitTo(window_id, name, payload)` / `ctx.emitJsonTo(window_id, name, json)` — 詳細は [コマンドと IPC](/ja/guide/commands-ipc)。

## 7. 「〜したい」→ どこを見るか

| やりたいこと | 使うもの | ガイド |
|---|---|---|
| ユーザー設定・小さなデータを保存 | `window.zilt.store` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| ファイル読み書き・ファイル選択ダイアログ | `window.zilt.fs` + `dialog.openFile` / `pickFiles` / `saveFile` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| ローカル DB・マイグレーション | `window.zilt.sql` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| API 呼び出し・ダウンロード/アップロード | `window.zilt.http`（ネイティブスタック、CORS なし） | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| リアルタイム通信 | `window.zilt.ws` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| フレームレスなタイトルバー / マルチウィンドウ / 埋め込み Web ペイン | `window.create` / `webviews.create` / `data-zilt-drag-region` | [マルチウィンドウと子 WebView](/ja/guide/windows-webviews) |
| トレイアイコン / メニュー / グローバルホットキー / ディープリンク | `Config.tray` / `Config.menu` / `Config.hotkeys` / `Config.deep_link` | [トレイ・メニュー・ホットキー・ディープリンク](/ja/guide/menus-tray-hotkeys) |
| 通知 / タスクバー進捗 / 自動起動 | `window.zilt.notification` / `taskbar` / `autostart` | [データ保存・ファイル・ネットワーク](/ja/guide/data-storage-network) |
| 権限プロンプト / 実行時許可 | `window.zilt.acl` + `security.capabilities` | [セキュリティと ACL](/ja/guide/security-acl) |
| AI Agent にアプリ機能を公開 | `src/commands.zig` に `pub fn` → `zilt mcp` | [モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent) |
| サードパーティプラグインを呼ぶ | `window.zilt.invoke('<プラグイン名>.<コマンド名>', args)` | [プラグイン](/ja/guide/plugins) |
| 自動更新 / 差分パッチ / ロールバック | `Config.update` + 3 つの更新イベント + `zilt-keygen` / `zilt-sign` / `zilt-diff` | [パッケージングと更新](/ja/guide/packaging-updates) |
| インストーラを作る | `zig build bundle`（Win）/ `zig build pack`（Linux） | [パッケージングと更新](/ja/guide/packaging-updates) |
