# FAQ・トラブルシューティング

エラーが出たら、まず **`zilt doctor`（フレームワークリポジトリ内では `zig build doctor`）で環境を自己診断**し、このページの段階別チェックを確認してください。該当しない場合はページ末尾のテンプレートで [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) へ投稿してください。

## 1. 環境とインストール

### Q1. `zig build` でバージョン不一致 / 構文エラーになる

Zilt 1.0.1 は **Zig 0.17.1** が必要です（`build.zig.zon` の `minimum_zig_version`）。Zig 0.x はマイナー間で構文非互換があるため、`zig version` を確認して 0.17.1 に切り替えてください。

### Q2. Linux ビルドで `pkg-config` エラー、または GTK / WebKitGTK が見つからない

既定のバックエンドは **GTK4 + WebKitGTK 6.0** です。Debian / Ubuntu では：

```sh
sudo apt install pkg-config libgtk-4-dev libwebkitgtk-6.0-dev libx11-dev libxext-dev
```

- **GTK3 legacy** を使う場合は `-Dgtk=gtk3` を付けて `libgtk-3-dev libwebkit2gtk-4.1-dev` を導入；
- 不足しているパッケージ名はエラーメッセージに直接表示されます（`build.zig` の `pkg-config` 検出）；
- Linux の初回ビルドは約 1 分かかることがあります（ビルド時の `translate-c` で GTK ヘッダを変換）。2 回目以降はキャッシュされ、これは正常です。

### Q3. Windows で WebView2 や `makensis` が足りない

- 実行には **WebView2 Runtime** が必要です（Win11 は標準搭載、Win10 は別途インストールが必要な場合あり）；
- NSIS インストーラの作成には `makensis` が `PATH` にある必要があります（`zilt doctor` が確認）；
- WebView2 の配布モードは環境変数 `ZILT_WEBVIEW2_MODE`（`download / embed / offline / skip`）で制御できます。詳細は [プラットフォーム能力と制限](/ja/guide/platform-matrix)。

### Q4. macOS で SDK / `codesign` が無いと言われる、または `zig build init` が使えない

まず `xcode-select --install` を実行してください。macOS では `zig build init` はプレースホルダのため、**プロジェクト作成は必ず `zilt new`** を使ってください（[クイックスタート §2](/ja/guide/getting-started)）。

### Q5. `npm create zilt-app` が 404 を返す

`create-zilt-app` は**まだ npm registry に公開されていません**。クローンしたフレームワークリポジトリ内で CLI をビルドし `zilt new` を使ってください（[クイックスタート §2](/ja/guide/getting-started)）。Windows / Linux ホストでは `ZILT_INIT_TEMPLATE=... zig build init` も利用できます。

## 2. プロジェクト作成と日々の開発

### Q6. `zilt new` がテンプレート不足 / `SourceMissing` で失敗する

`zilt new` は**カレントディレクトリ**から `src/zilt`・`src/tools`・`packages`・`templates/` を読みます。必ずクローンした **zilt フレームワークリポジトリのルート**で実行してください。

### Q7. `zig build run` で真っ白 / 404 / フロントエンドの変更が反映されない

順番に確認：

1. **`frontend.dist` は正しいか**：`src/project.zig` の `frontend.dist` が実際のビルド成果物を指している必要があります。Vite 系テンプレートは `frontend/dist`（先に `cd frontend && npm install && npm run build`、または `zig build frontend`）；`vanilla` テンプレートは `dist` が `frontend/` そのもの。
2. **アセットはビルド時に埋め込まれる**：フロントエンドを編集したら `zig build run` を再実行（または `zig build frontend` 後に実行）。ウィンドウの再読み込みだけでは更新されません。
3. ビルドログに `[zilt] 前端 dist 遍历失败：资产表为空——先运行 zig build frontend` が出る場合、`frontend.dist` ディレクトリが存在しないかパスが誤っています。
4. ページが外部 URL や許可外のオリジンへ遷移する場合は `security.navigation_origins` / `external_links`（既定 `.deny`）を確認。

### Q8. `zig build dev` がエラーになる、または dev サーバーがタイムアウトする

- `zig build dev` は Windows / Linux / macOS の 3 デスクトップホストすべてに対応：Windows は内蔵の `zilt-dev`、Linux / macOS はスキャフォールドがプロジェクトへコピーする `scripts/dev.sh`（POSIX）が編成します（スクリプトが無い場合は再スキャフォールドするか、フレームワークリポジトリの `scripts/dev.sh` をプロジェクトの `scripts/` へコピー）。フレームワークリポジトリ自体も同様です。
- `dev` は `frontend.dev_command`（既定 `npm run dev`）を起動し `frontend.dev_url`（既定 `http://localhost:5173`）を `wait_timeout_secs`（既定 90 秒）まで待ちます。ポートが使用中なら `dev_url` を変更するかプロセスを終了。Linux / macOS では `bash` が必要です（macOS は標準搭載。ポート探索は `/dev/tcp` 優先、使えない場合は `nc -z` にフォールバック）。
- フロントエンドが同一オリジンの Cookie / Service Worker に依存する場合は `frontend.dev_proxy = true`（アプリ自身のオリジンを保持し、バックエンドがアプリ scheme のリクエストを dev サーバーへ転送）。
- `vanilla` / `htmx` テンプレートは dev サーバーなし（`dev_command` / `dev_url` が `null`）。`zig build dev` は現在のアセットでそのまま実行するだけなので、通常は `zig build run` で OK。

### Q9. `src/project.zig` を変更しても反映されない / アプリ名・アイコンが変わらない

編集したのがフレームワークリポジトリ側ではなく**生成プロジェクトのルート**配下の `src/project.zig` か確認してください。また flavor ファイルによる上書きも確認：`zilt.config.json` の `flavors` と `zilt.<flavor>.json` は `project.zig` の基本値より優先されます。変更後は `zig build run` / 再パッケージ。

### Q10. 初回ビルドが遅い、キャッシュが大きい

`.zig-cache`・`.zilt-cache-assets`・`.zilt-out` はビルドキャッシュ／成果物で、削除して再ビルドしても問題ありません。Linux 初回の `translate-c` が遅いのは想定内です。

## 3. IPC・イベント・権限

### Q11. `invoke` で引数不足 / `undefined` になる

カスタムコマンドの引数キーは **camelCase → snake_case に自動変換されません**：Zig のフィールドが `file_path` なら JS も `{ file_path: '...' }` を渡します。Zig 側の構造体とフロントエンドの JSON を両方 `snake_case` に統一するのがおすすめです。`window.create` など一部の組み込み API だけが明示的にマッピングしています（詳細は [マルチウィンドウと子 WebView](/ja/guide/windows-webviews)）。

### Q12. コマンドが返す文字列が文字化け / 空になる

動的文字列・スライスは `ctx.allocator` で確保してください（例：`std.fmt.allocPrint(ctx.allocator, ...)`）。関数のスタックバッファを返してはいけません。また JSON 構造体のフィールド名がフロントエンドの参照キーと一致しているか確認してください。

### Q13. フロントエンド呼び出しで `PermissionDenied` / コマンド拒否

Zilt は既定で **fail-closed** です。明示的に認可されていないコマンド・イベント・リソースは拒否されます。`src/app_config.zig` / `src/main.zig` の `security` を確認：

1. `.commands` にカスタムコマンド名が入っているか。フロントエンドが使う組み込み機能の内部ルート（`__zilt.store` / `__zilt.fs` / `__zilt.window` / `__zilt.dialog` 等）も `.commands` を消費します — 不明なら `await window.zilt.commands.metadata()` で確認；
2. `.receive_events` に `on` で購読するイベント（`menu`・`hotkey`・`updateInfo` 等）が入っているか；
3. フロントエンドから `emit` するイベントが `.events` にあり、`events.zig` に同名の `pub fn` があるか；
4. ファイル / HTTP / サブプロセスにはリソース `scopes`（`fs:documents/**`、`http:https://api.example.com/*`、`shell:git`）または実行時の `window.zilt.acl.grant(...)` が必要；
5. `deny_commands` / `deny_events` は最優先です。誤設定がないか確認。

### Q14. イベントが届かない（`menu` / `hotkey` / `updateInfo` 等）

- 購読するイベントが `.receive_events` に入っているか；
- バックエンドは `ctx.emit`（ブロードキャスト）か `ctx.emitTo(window_id, ...)`（特定ウィンドウのみ）か。マルチウィンドウでは対象のラベル / id が正しいか確認；
- ページ初期化時に `window.zilt.on(...)` を登録する。コールドスタートの `deepLink` はページのナビゲーション完了後に配信されるため取りこぼしません；
- Zig では構造体をそのまま `ctx.emit` へ渡せばよく、手動シリアライズは不要（事前エンコード済み JSON は `ctx.emitJsonTo`）。

### Q15. `window.zilt` が `undefined` になる

`window.zilt` は Zilt アプリが**読み込むページ**（埋め込みアセットまたは設定した `dev_url`）にのみ注入されます。通常のブラウザで `frontend/index.html` を直接開いたり別オリジンへアクセスしてもランタイムはありません。デバッグはアプリ内の `window.zilt.webview.devtools()` を使用してください。

## 4. パッケージング・署名・更新

### Q16. インストーラ / アプリが SmartScreen や Gatekeeper にブロックされる

公式 Release は**商用署名証明書を設定していません**：Windows の `setup.exe` は未署名、macOS の `.app` は ad-hoc 署名で Developer ID 署名も公証もなし。ローカル検証では「詳細情報 → 実行」/「このまま開く」を使用し、一般配布では自前の証明書と公証を設定してください（[パッケージングと更新 §2](/ja/guide/packaging-updates)）。各 Release には `SHA256SUMS.txt` と `release-manifest.json` が付属し、`shasum -a 256 -c SHA256SUMS.txt` で検証できます。

### Q17. 更新チェック / ダウンロードが失敗する、署名検証に通らない

- マニフェストの `signature` は `Config.update.public_key_hex` と対になる ed25519 秘密鍵で署名されている必要があります（`zilt-keygen` で生成、`zilt-sign` で署名）。`sha256` は更新パッケージと一致している必要があります；
- GitHub Releases モード（`github_repo = "owner/repo"`）は Release 添付の **`zilt-manifest.json`** を実際のマニフェストとして読みます；
- フロントエンドで `updateInfo` / `updateStaged` / `updaterFailed` を監視。`updaterFailed.payload.stage` で `"check"` / `"download"` / `"stage"` とエラー内容がわかります；
- `channel = "beta"` は stable と beta の両方を受け付けます。スキップしたバージョンは `skipped.json` に保存されます。

### Q18. macOS の更新が差分にならない / サイズが大きい理由

macOS は `.app` バンドル全体が署名されており、一部ファイルを置き換えると署名が壊れるため、バンドル更新は**フル staging** になります。裸の実行ファイルは差分対応です。Windows / Linux は差分パッチ + ヘルスチェック失敗時の自動ロールバックに対応しています。

### Q19. 更新後に起動に失敗したらロールバックされる？

はい。更新は staged 領域へダウンロード／適用・検証され、ヘルスチェックに失敗すると自動で旧バージョンへ戻ります。`auto_restart` の macOS では独立したヘルパーが新バイナリを起動し、新プロセスが非 0 で終了すると旧バージョンを復元します。

## 5. プラットフォーム能力の境界

### Q20. `window.zilt.mobile.*` が `MobileNotAvailable` を返す

`mobile.*`・`barcode`・`nfc`・`push`・`nativePlugins` などはモバイル専用です。デスクトップでは成功を偽らず、明示的なエラーを返します。全体像は [プラットフォーム能力と制限](/ja/guide/platform-matrix)。

### Q21. CDP / `captureScreenshot` / `printToPdf` が使えない

- `webview.cdp`・`captureScreenshot`・`setExtraHeaders`・`printToPdf` と Agent 仮想入力 `input.*` は **Windows のみ実装**；
- クロスプラットフォームのスクリーンショットは CLI の `zilt shot` を利用（Windows / macOS / Linux デスクトップすべて実装済み、v1.0.1-h）；
- macOS はウィンドウ単位プロキシ未対応（`per_window_proxy` は `must_not_have` 登録）。子 WebView の CDP は macOS / Linux で `NotSupported`；
- Linux の子 WebView ブラウザアクセラレータは記録のみ。`ws` は 4 プラットフォーム、`http` は 5 プラットフォームで利用可能。macOS にストリーミング channel はなし（バイナリ IPC はフレーム化でゼロコピーではない）。

### Q22. モバイルのスキャン / NFC / プッシュが失敗する

- `barcode.scan` はカメラなし・未許可でエラー。`nfc.read` / `write` はハードウェアなしで `NfcUnavailable`。`push.register` は APNs / FCM 未設定やシミュレータで明確なエラーコードを返します；
- iOS / Android はコンパイルチェックとシミュレータ／エミュレータ CI の証跡がありますが、**実機検証は全体として先送り**されています。リリース前に必ず実機で確認してください。

### Q23. プラグインの権限が拒否される / MCP が `ToolNotAllowed` を返す

- プラグイン manifest の `permissions` はあくまで「申請」：最終判断は `Config.plugin_permissions`（既定 `.allow` / `.prompt` / `.deny`）とユーザーの実行時許可で決まり、**deny が優先**されます。第三者プラグインには `.prompt` を推奨。CI / headless は環境変数 `ZILT_PLUGIN_PERMISSIONS` で上書き可能；
- `plugin_sandbox = .strict` はプラットフォームのサンドボックス能力が不足すると**ロード自体を拒否**します（`.auto` はベストエフォート）；
- MCP ツール呼び出しはツール単位の `tools_allowlist` で制限され、対象外は `ToolNotAllowed: <名前>` を返します。仕様どおりの動作です — [モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent) に従って許可リストを設定してください。

## 6. モバイルツールチェーン

### Q24. Android ビルドが失敗する

**JDK 17 + Android SDK + NDK r27** が必要です。まず `zilt mobile doctor --platform android` で不足を確認してください。`zilt mobile build --platform android --release` が生成するのは **AAB（bundleRelease）** で APK ではない点に注意。

### Q25. iOS シミュレータで Keychain のアサーション警告が出る

iOS シミュレータの ad-hoc 署名は Keychain entitlement と taskgated 検証を同時に満たせないため、該当アサーションは警告に降格されています（既知の制限）。実機での挙動は実機検証を優先してください。

## 7. このページに無い問題の相談方法

1. `zilt doctor` / `zilt doctor --json`（またはフレームワークリポジトリ内の `zig build doctor`）を実行し、出力全文を保存；
2. `zig version`、Zilt のバージョン / commit、ホスト OS とターゲットプラットフォームを用意；
3. **最小再現**（可能なら最小の GitHub リポジトリ、または削ぎ落としたコマンド / 設定 / コード）+ 完全なエラーテキスト + 期待値と実値；
4. [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) へ投稿し、解決したら **Mark as answer** を付ける。確認済みのバグは [Issue フォーム](https://github.com/WindChenhy/zilt/issues/new/choose) へ。**セキュリティ脆弱性は絶対に公開しないでください** — [非公開セキュリティアドバイザリ](https://github.com/WindChenhy/zilt/security/advisories/new) を利用してください。

> 便利なデバッグ手段：`await window.zilt.webview.devtools()` で DevTools を開く。`zilt shot <exe> -o shot.png` でスクリーンショット確認。`window.zilt.log('info', '...')` とフレームワークログ `zilt.log`。`zilt info` でプロジェクト設定の要約。
