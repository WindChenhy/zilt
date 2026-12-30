# マルチウィンドウ・子 WebView・外観の実践

Zilt は通常のウィンドウに加えて、**フレームレスの自前タイトルバー、オーバーレイタイトルバー、トレイからのポップアップ小窓、複数の子 WebView を埋め込む分栏レイアウト**（VS Code の分割プレビューや Electron BrowserView のような構造）を実現できます。

## 1. メインウィンドウの初期設定（`zilt.Config`）

`src/main.zig` の `Config` に次のフィールドを設定します：

| フィールド | 既定値 | 説明 |
|---|---|---|
| `title` / `width` / `height` | `"Zilt App"` / `900` / `640` | 初期タイトルとサイズ |
| `x` / `y` | `null`（OS 既定） | 初期画面位置 |
| `resizable` / `decorations` | `true` / `true` | リサイズ可否・ネイティブ枠とタイトルバーの有無 |
| `titlebar_overlay` | `false` | **オーバーレイタイトルバー**：客户域がウィンドウ全体を占有。`data-zilt-drag-region` と組み合わせてドラッグ移動し、四辺はリサイズ可能 |
| `transparent` | `false` | WebView 背景の透明化（透明 CSS と組み合わせ） |
| `vibrancy` | `null`（macOS のみ） | マテリアル指定：`.sidebar`、`.hud`、`.window` |
| `background_color` | `null`（白） | 初期背景色 `0xRRGGBB`。ダークアプリは暗色にして起動時の白フラッシュを防ぐ |
| `always_on_top` / `skip_taskbar` | `false` | 常に手前 / タスクバー非表示 |
| `min_width` / `min_height` / `max_width` / `max_height` | `null` | サイズ制限（px） |
| `close_requested_event` | `false` | 閉じる前に `windowCloseRequested` イベントを発行し、即時クローズせず確認させる |
| `state_key` / `persist_window_state` | `null` / `false` | 位置・サイズ・最大化・全画面を `label` ごとに保存 |

## 2. 実行時にウィンドウを作成（`window.zilt.window.create`）

```js
const win = await window.zilt.window.create({
  label: 'editor-1',                  // ウィンドウ label（ACL の windows や保存キーに使われる）
  title: 'ドキュメント編集',
  width: 800,
  height: 600,
  url: 'https://zilt.app/second.html', // 完全 URL；省略時はメイン URL
  parent: 1,
  modal: false,
  resizable: true,
  maximized: false,
  always_on_top: false,                // 下記の命名規則に注意
  partition: 'workspace-a',           // Cookie/localStorage 等を隔離するパーティション
  titlebarOverlay: false,
  stateKey: 'editor-main',
  hideOnFocusLost: false,              // フォーカスが外れたら隠す（トレイポップアップ向け）
});
```

### `create` オプションの命名規則（重要）

- JS ラッパーが **camelCase から自動変換するのは次のフィールドだけ**です：`userAgent`、`stateKey`、`closeRequested`、`titlebarOverlay`、`backgroundColor`、`hideOnFocusLost`、`hideOnEscape`、`preventOverflow`、`titlebarDoubleClick`、`moveDebounceMs`、`keyBindings`、`dragDrop`、`dragSource`。
- **それ以外のフィールドは `WindowOptions` の snake_case 名で直接渡してください**（例：`always_on_top`、`min_width`、`max_height`、`skip_taskbar`、`partition`）。
- Zig 側からは `ctx.newWindow(opts)`（`zilt.ipc.WindowOptions` 型、全て snake_case）を呼びます。戻り値は新ウィンドウの `u32` id。

## 3. ウィンドウ操作 API（`window.zilt.window.*`）

`create` 以外のメソッドは最後の **`id` 引数を省略すると現在のウィンドウ**を操作します。

| 分類 | メソッド（`id` 省略 = 現在のウィンドウ） |
|---|---|
| 照会 | `list()`、`state(id)` |
| 表示とフォーカス | `show(id)`、`hide(id)`、`focus(id)`、`close(id)`、`destroy(id)`（即時破棄）、`app.quit()`（アプリ全体終了） |
| サイズ・位置 | `setSize(w, h, id)`、`setPosition(x, y, id)`、`center(id)`、`setMinMax({ minWidth, minHeight, maxWidth, maxHeight }, id)` |
| 最大化・全画面 | `maximize(id)`、`minimize(id)`、`restore(id)`、`toggleMaximize(id)`、`fullscreen(enabled, id)`、`fullscreenOnMonitor(index, id)`、`setSimpleFullscreen(enabled, id)` |
| 画面・外観 | `setScreen(index, id)`、`setTitle(text, id)`、`setIcon(path, id)`、`setTheme({ dark, captionColor, textColor, borderColor }, id)` |
| 枠と挙動 | `setDecorations(on, id)`、`setResizable(on, id)`、`setButtonState({ closable, minimizable, maximizable }, id)`、`startDragging(id)`、`startResizeDragging(edge, id)` |
| レイヤーとタスクバー | `alwaysOnTop(on, id)`、`setAlwaysOnBottom(on, id)`、`skipTaskbar(on, id)`、`setAllWorkspaces(on, id)`（Linux） |
| 高度な制御 | `setShadow(on, id)`、`setFocusable(on, id)`、`setEnabled(on, id)`、`setContentProtected(on, id)`（スクリーンショット防止保護）、`setIgnoreCursorEvents(ignore, id)`（クリック透過）、`setCursor(kind, id)`、`reparent(newParentId, id)` |

### フレームレス自前タイトルバーの完全レシピ

**手順 1**：`Config` で設定：

```zig
.decorations = false,          // または .titlebar_overlay = true（四辺のリサイズを残す）
.background_color = 0x16191f,
```

**手順 2**：ドラッグ領域に **`data-zilt-drag-region`** を付け、ボタンから `window.zilt.window.*` を呼びます：

```html
<style>
  .titlebar { display: flex; align-items: center; height: 38px; background: #1e222a; color: #e5e7eb; user-select: none; }
  .titlebar .drag-space { flex: 1; height: 100%; }
  .titlebar button { height: 38px; width: 46px; border: 0; background: transparent; color: inherit; cursor: pointer; }
  .titlebar button:hover { background: rgba(255,255,255,0.1); }
</style>

<div class="titlebar">
  <div class="drag-space" data-zilt-drag-region style="-webkit-app-region: drag;"></div>
  <button onclick="window.zilt.window.minimize()">—</button>
  <button onclick="window.zilt.window.toggleMaximize()">□</button>
  <button onclick="window.zilt.window.close()">×</button>
</div>
```

WML を有効化すれば JS なしで `<button data-zilt-window="minimize">—</button>` と書くこともできます（[コマンドと IPC](/ja/guide/commands-ipc) 参照）。

## 4. 閉じる前の確認ダイアログ

1. `Config.close_requested_event = true`（または `window.create({ closeRequested: true })`）を設定。
2. フロントエンドで `windowCloseRequested` を受け取り、確認後に明示的に閉じます：

```js
window.zilt.on('windowCloseRequested', async () => {
  const r = await window.zilt.dialog.messageBox({
    caption: '終了の確認',
    text: 'このウィンドウを閉じますか？',
    kind: 'question',
    buttons: 'ok_cancel',
  });
  if (r === 'ok') await window.zilt.window.close();
});
```

## 5. 子 WebView の埋め込み（`webviews.*`）

`window.zilt.webviews` は、ウィンドウ内に HTML の iframe ではなく**独立したネイティブ WebView ビュー**を配置します：

```js
const sub = await window.zilt.webviews.create({
  x: 300, y: 60, width: 600, height: 400,
  url: 'https://example.com',
  partition: 'login',        // 独立した Cookie/localStorage/IndexedDB。同名 partition は環境を共有
});

// レイアウト変更時は自分で setBounds を呼んで位置を合わせる
await window.zilt.webviews.setBounds(sub.id, 400, 60, 500, 300);

await window.zilt.webviews.navigate(sub.id, 'https://example.com/docs');
await window.zilt.webviews.focus(sub.id);
const title = await window.zilt.webviews.eval(sub.id, 'document.title'); // Promise

const all = await window.zilt.webviews.list();
await window.zilt.webviews.reparent(sub.id, 1);
await window.zilt.webviews.remove(sub.id);
```

その他のメソッド：`setUserAgent(id, ua)`、`setBrowserAccelerators(id, on)`、`cdp(id, method, params)`（独立 CDP セッション、`webviewsCdp` イベント——**Windows のみ**）。

### 使う前に知っておくべき 4 つの境界

1. **非同期の初期化**：`create` は直ちに `{ id }` を返し、WebView controller は後から初期化されます。それまえの `navigate` はフレームワーク側でキューに入ります。
2. **イベントの届く範囲**：子 webview 内からの `invoke` は動作しますが、バックエンドの **`ctx.emit` イベントは主にメインページへブロードキャスト**されます。子ビューへデータを送るには `webviews.eval` で DOM イベントを発火させるか、子側から `invoke` で取りに来る形が確実です。
3. **ネイティブの重なりと寿命**：子 WebView は HTML の上に重なるネイティブサーフェスのため、**下にある HTML のボタンはクリックできなくなります**。レイアウト変更時に `setBounds` を同期し、ページを離れるときは `remove` で片付けてください。
4. **CDP の制限**：子 webview の CDP は **Windows（WebView2）のみ**対応で、macOS / Linux では `NotSupported` を返します。

## 6. メイン WebView の実行時操作と `onNewWindow` ポリシー

```js
await window.zilt.webview.reload();
await window.zilt.webview.zoom(1.2);
await window.zilt.webview.loadHTML('<h1>Hello</h1>');
await window.zilt.webview.devtools();       // DevTools を開く
await window.zilt.webview.setUserAgent('MyApp/1.0');
await window.zilt.webview.clearStorage();
```

### 新規ウィンドウ要求の制御：`webview.onNewWindow`

ページ内の `window.open` や `target="_blank"` の扱いを制御します（`Config.webview` の新規ウィンドウ hook モードと併用）：

```js
// 戻り値（または Promise）: 'deny' | 'external' | 'new_window' | 'allow'
// 未設定・例外・未知の値はすべて安全側に倒れて 'deny' になります
const off = window.zilt.webview.onNewWindow(({ url, isUserInitiated }) => {
  if (!isUserInitiated) return 'deny';
  if (url.startsWith('https://docs.myapp.com/')) return 'new_window';
  if (url.startsWith('https://')) return 'external';
  return 'deny';
});
// off() で解除
```

### CDP 専用機能（Windows のみ）

`window.zilt.webview.cdp(method, params)` は WebView2 の CDP 全機能への出入り口です。それを使った `captureScreenshot(opts)`（`data:image/...;base64,...` を返す）と `setExtraHeaders(headers)` も**CDP が必要なため Windows 専用**です。`printToPdf(path)` も現在 Windows 実装のみ（Linux は `PdfNotSupported`）。
