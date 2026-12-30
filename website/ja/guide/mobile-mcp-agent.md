# モバイル開発・MCP / AI エージェント連携・デバッグ

Zilt の特徴的な 3 つの領域——**iOS / Android のネイティブ殻と API**、**MCP を使って AI エージェントにアプリを直接操作させる仕組み**、**デバッグ・自動化ツール**——を実践的に解説します。

## 1. モバイル開発（iOS / Android）

### 1.1 必要ツールチェーンと正直な制限

- **Android**：Android SDK + **NDK r27** + **JDK 17** が必要です（`zilt mobile doctor` で確認できます）。
- **iOS**：**macOS + 完全な Xcode** が必要です（`zig build mobile-ios-lib` で任意 OS 上のライブラリ交叉コンパイルチェックは可能ですが、署名済み実機パッケージには Mac が必要）。
- **保存領域の差異**：iOS はウィンドウごとの `partition`（`data_partition`）と `incognito` をサポートしますが、**Android WebView にはウィンドウ別データ領域の API がありません**。能力数は iOS 30 / Android 28、共通対等集合は 28 項です。
- **実機検証の保留**：シミュレータ／エミュレータ CI の証跡はありますが、**実機検証は現在保留中**です。配布前には必ず実機で確認してください。

### 1.2 `zilt mobile` コマンド一覧（CLI のヘルプ原文に準拠）

```sh
# 1) 既存プロジェクト直下にネイティブ殻を生成
zilt mobile init --platform android -d . -n "My App"
zilt mobile init --platform ios -d . -n "My App"
# 生成物：
#   iOS     → ios/（Info.plist / main.m / build.sh / project.yml）
#   Android → android/ Gradle プロジェクト（MainActivity / Bridge / WebViewAssetLoader）
# これらのディレクトリは生成物として .gitignore に含まれるため、各自 init で再生成します

# 2) 環境チェック
zilt mobile doctor --platform android

# 3) ビルド
zilt mobile build --platform android            # debug = assembleDebug
zilt mobile build --platform android --release  # release = bundleRelease（APK ではなく AAB が出力される！）
zilt mobile build --platform android --arch arm64
# iOS は debug が simulator モード、--release が device（実機）モードの ios/build.sh を呼び出す

# 4) ビルド → インストール → 起動 → ログストリーム まで一括実行
zilt mobile run --platform android
zilt mobile run --platform android --device <デバイスID>
zilt mobile run --platform android --dev-url http://10.0.2.2:5173  # エミュレータからホストの Vite に接続
zilt mobile run --platform android --no-build   # ビルドを省略して直接インストール起動
zilt mobile run --platform android --dry-run    # 実行せずに実行予定コマンドだけ表示
```

`--platform` は `-p` に短縮できます。`init` は `-d`（出力先）、`-n`（アプリ名）、`--force`（上書き）も使えます。

### 1.3 モバイル専用フロントエンド API（`window.zilt.mobile.*`）

OS のシステムダイアログや権限確認を伴うため、Zilt はこれらを **`requestId` で対応付けたイベントベースの `Promise`** に統一ラップしています。`await` するだけで結果を受け取れます。

| API | 説明と戻り値 |
|---|---|
| `mobile.share(opts)` | OS の共有シートを表示 |
| `mobile.haptic(style)` | 触覚フィードバック（`style` 既定値 `'medium'`） |
| `mobile.pick({ kind, multiple, mimeTypes })` | ドキュメント／画像ピッカー（`kind: 'document' \| 'image'`，`multiple` は document のみ保証）。戻り値 `{ ok, cancelled, files: [{ name, mime, size, path }], error? }` |
| `mobile.save({ path, suggestedName, mimeType })` | システムの「保存先を選ぶ」。`path` は**アプリのサンドボックス内に既にあるファイル**のパス必須。戻り値 `{ ok, cancelled, path, error? }` |
| `mobile.pickFolder()` | フォルダ選択 → `{ ok, cancelled, path, uri, error? }` |
| `mobile.location(opts)` | 位置情報取得。成功 `{ ok: true, latitude, longitude, accuracy, ... }` / 失敗 `{ ok: false, requestId, error }` |
| `mobile.biometric.available()` | 生体認証の対応状況を取得する Promise |
| `mobile.biometric.authenticate(reason, { allowDeviceCredential })` | 生体認証を実行。`allowDeviceCredential: true` で端末パスコードへのフォールバックを許可。結果 `{ ok, requestId, ... }` |
| `mobile.dialog.message(text, { title, okText })` | ネイティブ通知ダイアログ（UIAlertController / AlertDialog） |
| `mobile.dialog.confirm(text, { title, okText, cancelText, destructive })` | 確認ダイアログ（`destructive` で赤色の破壊的操作スタイル） |
| `mobile.dialog.ask(text, { title, defaultValue, placeholder, required, maxLength, trim })` | テキスト入力ダイアログ。入力内容は結果の `value` フィールドに入る |

ダイアログ系の戻り値は共通で `{ requestId, ok, action, confirmed, cancelled, value, error }` です。

```js
// 画像を 1 枚選ぶ
const picked = await window.zilt.mobile.pick({ kind: 'image', multiple: false });
if (picked.ok && !picked.cancelled && picked.files.length > 0) {
  const f = picked.files[0];
  console.log(f.name, f.mime, f.size, f.path);
}
```

### 1.4 バーコード／QR、NFC、プッシュ通知、ネイティブプラグイン

```js
// バーコード／QR スキャン（モーダルスキャン画面 → Promise）
const scan = await window.zilt.barcode.scan({ formats: ['qr', 'ean13'] }); // 空配列で既定形式
if (scan.ok) console.log(scan.value, scan.format);

// NFC NDEF 読み書き（ハードウェア必須。エミュレータ等では NfcUnavailable）
const nfc = await window.zilt.nfc.read();
await window.zilt.nfc.write({ records: [{ tnf: 1, type: 'T', id: '', payload: '...' }] });

// リモートプッシュ登録（APNs / FCM）
await window.zilt.push.register({ foreground: 'banner' }); // 'banner' | 'none'
const offPush = window.zilt.on('pushNotification', (p) => {
  // p.kind: 'registration'（登録結果）| 'token'（トークン更新）| 'message'（着信プッシュ）
  if (p.kind === 'message') console.log('プッシュ受信：', p);
});

// ネイティブ側に登録したプラグインの呼び出し
const list = await window.zilt.nativePlugins.list();
const result = await window.zilt.nativePlugins.invoke('pluginName', 'commandName', { foo: 1 });
```

デスクトップ OS 上で `window.zilt.mobile.*` を呼ぶと `MobileNotAvailable` が返ります。

## 2. MCP と AI エージェントからアプリを直接操作

Zilt の大きな差別化ポイントは、**MCP サーバーを別途書かなくても、`src/commands.zig` の `pub fn` がそのまま MCP ツールになる**ことです。

### 2.1 仕組み（`src/zilt/mcp.zig`）

- `tools/list` はコンパイル時の `Commands` メタデータから展開されます：ツール名は Zig の関数名、`inputSchema` は Zig の引数構造体から自動生成された JSON Schema です。
- `tools/call` は **`tools_allowlist`（ツール許可リスト）**の確認を経て、フロントエンドの `invoke` と**同じ `ipc.dispatch(Commands, ...)` ディスパッチャー**を通って実行されます。ホワイトリスト外のツール呼び出しは `ToolNotAllowed: <名前>` を返します。

### 2.2 `zilt mcp` を stdio で起動

`zilt mcp [app]` は環境変数 `ZILT_HEADLESS=1 ZILT_MCP_STDIO=1` を注入してアプリを子プロセスとして直接起動し、stdin/stdout/stderr をそのまま引き継ぎます。**余計な TCP ポートを開かず、中間ブリッジプロセスも不要**です。

```sh
zilt mcp ./zig-out/bin/my-app.exe

# 環境変数でデフォルトアプリを指定することも可能（引数省略時は同じディレクトリの zilt-app）
ZILT_MCP_APP=/path/to/my-app zilt mcp

# Agent 専用サブモード
zilt mcp agent
```

### 2.3 MCP クライアント（Claude Desktop / Cursor 等）との接続

MCP クライアントの設定ファイル（例：`claude_desktop_config.json`）に以下を追記します：

```json
{
  "mcpServers": {
    "my-zilt-app": {
      "command": "/path/to/zilt",
      "args": ["mcp", "/path/to/your/zig-out/bin/zilt-app"],
      "env": {
        "ZILT_MCP_APP": "/path/to/your/zig-out/bin/zilt-app"
      }
    }
  }
}
```

クライアントを再起動すれば、AI モデルが `searchFiles({ query })` や `createDocument({ title, body })` のようなあなたのコマンドをツールとして直接呼び出せます。引数名をわかりやすくし、フラットな構造体にしておくと AI がより正確に呼び出せます。

## 3. デバッグと自動化ツール

### `zilt shot`：CLI からアプリを起動してスクリーンショット

```sh
zilt shot ./zig-out/bin/zilt-app.exe -o shot.png --settle 800 --timeout 10000
```

`--settle` は画面描画やデータ取得を待つ時間（ミリ秒）、`--timeout` は処理全体のタイムアウトです（Windows で最も実装が進んでいます。他 OS の対応状況は CLI ヘルプとプラットフォームマトリクスを参照）。

### DevTools・スクリプト実行・ログ

- **DevTools を開く**：`await window.zilt.webview.devtools()`。Linux では `closeDevtools()` や `getDevtoolsState()` も使えます（Windows の `closeDevtools` は未サポートエラーを返します）。
- **JS の実行**：`await window.zilt.eval('1 + 2')` で現在の WebView でスクリプトを実行し結果を Promise で受け取ります。
- **ログ**：フロントエンドからは `window.zilt.log('info', 'メッセージ')`、Zig 側からは `zilt.log.print("[tag] {s}", .{msg})` を使います。問題報告時は `zilt doctor --json` の出力を添えるとスムーズです。
