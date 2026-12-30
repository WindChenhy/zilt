# トレイ・メニュー・グローバルショートカット・ディープリンク・単一インスタンス

デスクトップらしい体験——トレイ常駐、ネイティブメニューバー、アプリ非アクティブ時も効くグローバルホットキー、`myapp://` スキームやファイル関連付けでの起動——を設定と API 両方の方法で使いこなします。

## 1. システムトレイと「トレイ付随ポップアップ」

### 方法 A：通常のメニュー型トレイ

`Config` に次のように記述します：

```zig
.tray = .{
    .tooltip = "My Tool",
    .icon = "/tray.ico",
    .menu = &.{
        .{ .label = "ウィンドウを表示", .id = "show-main" },
        .{ .label = "-" }, // "-" は区切り線
        .{ .label = "終了", .id = "quit-app", .accel = "Ctrl+Q" },
    },
},
.close_to_tray = true, // 閉じるボタンで終了せずトレイに隠す
```

メニュークリックは**メニューバーでもトレイメニューでも同じ `'menu'` イベント**で届くため、`e.id` で処理を分けます：

```js
window.zilt.on('menu', (e) => {
  if (e.id === 'show-main') {
    window.zilt.window.show();
    window.zilt.window.focus();
  } else if (e.id === 'quit-app') {
    window.zilt.app.quit(0);
  }
});
```

```js
// 実行時にトレイのツールチップやアイコンを変更
await window.zilt.tray.setTooltip('待機中');
await window.zilt.tray.setIcon('/tray-busy.ico');
await window.zilt.tray.setDarkIcon('/tray-dark.ico'); // ダークテーマ用アイコン（null で解除）
```

### 方法 B：付随ウィンドウ型トレイ（`attach_window`）

`tray.attach_window` にウィンドウの `label` を指定すると、**左クリックでそのウィンドウの表示/非表示をトグルし、右クリックで `tray.menu` を開きます**。ポップアップらしく失焦で自動的に閉じる小窓を作る例：

```js
await window.zilt.window.create({
  label: 'tray-popup',
  title: '',
  width: 360,
  height: 480,
  decorations: false,
  skip_taskbar: true,
  resizable: false,
  hideOnFocusLost: true,   // フォーカスを失ったら自動で隠す
  visible: false,
});
```

macOS では attach モードで `NSStatusItem.menu` を使わず（使うと左クリックがメニューに吸われるため）、ボタン側で `trayAttachAction:`（左クリックのトグル）と `popUpStatusItemMenu:`（右クリックのメニュー表示）を実装しています。

## 2. ネイティブメニュー（`menu`）

### 静的メニューバーと `MenuItem` の注意点

```zig
.menu = &.{
    .{ .label = "ファイル", .items = &.{
        .{ .label = "新規作成", .id = "file.new", .accel = "Ctrl+N" },
        .{ .label = "開く…", .id = "file.open", .accel = "Ctrl+O" },
        .{ .label = "-" },
        .{ .label = "終了", .id = "file.quit" },
    } },
    .{ .label = "編集", .items = &.{
        // 注意：role を指定した項目には必ず id も付けること！
        // id がないとメニュー ID がリーフ順の位置ずれを起こします。
        .{ .label = "取り消す", .id = "edit.undo", .role = "undo", .accel = "Ctrl+Z" },
        .{ .label = "コピー", .id = "edit.copy", .role = "copy", .accel = "Ctrl+C" },
        .{ .label = "貼り付ける", .id = "edit.paste", .role = "paste", .accel = "Ctrl+V" },
    } },
},
```

| フィールド | 説明 |
|---|---|
| `label` | 表示文字列。`"-"` でセパレータ |
| `id` | 葉項目の識別子。クリック時の `'menu'` イベントの `e.id` に渡る。**`role` がある場合は必須** |
| `items` | 非空なら子メニュー |
| `accel` | 例 `"Ctrl+N"`。右寄り表示だけでなく **ACCEL キーボードテーブルにも登録され実際に反応する** |
| `role` | 標準編集機能：`undo / redo / cut / copy / paste / delete / select_all` |
| `icon` | 左側の `.ico` パス（16×16 表示） |

### 動的メニューとポップアップ

```js
const list = await window.zilt.menu.list();
await window.zilt.menu.add({ label: '追加項目', id: 'cmd.custom' });
await window.zilt.menu.set('追加項目', { label: '名称変更' });
await window.zilt.menu.remove('追加項目');

// 右クリックメニューなどを座標指定でポップアップ（別名 show_menu(x, y)）
// ポップアップの項目をクリックしても同じ 'menu' イベントが発生します
window.addEventListener('contextmenu', (e) => {
  // e.preventDefault();
  // window.zilt.menu.popup(e.screenX, e.screenY);
});
```

## 3. グローバルホットキー（`hotkey`）

アプリがフォーカスされていなくても反応します。

### コンパイル時固定（`Config.hotkeys`）

`key` はコンパイル時に検証され、`"A"-"Z"`、`"0"-"9"`、`"F1"-"F12"` のみ使えます：

```zig
.hotkeys = &.{
    .{ .id = "quick-search", .key = "K", .ctrl = true, .shift = true },
},
```

```js
window.zilt.on('hotkey', (e) => {
  if (e.id === 'quick-search') openSearchModal();
});
```

### 実行時登録（設定画面でユーザーが変更できる形）

```js
try {
  await window.zilt.hotkey.register('my-paste', 'Ctrl+Alt+V');
  const all = await window.zilt.hotkey.list(); // [{ id, accel }]（衝突状況の確認用）
} catch (err) {
  console.error('ショートカットが他のアプリに使われています：', err);
}

window.zilt.on('hotkey', (e) => {
  if (e.id === 'my-paste') doCustomPaste();
});
// 解除：window.zilt.hotkey.unregister('my-paste');
```

## 4. ディープリンク（`myapp://`）とファイル関連付け

`HKCU` に登録するため **管理者権限は不要**です（Windows）：

```zig
.deep_link = .{
    .scheme = "myapp",
    .register = true,
    .file_ext = ".myapp",
},
```

プロトコル URL 起動もファイルダブルクリック起動も、フロントエンドの **`deepLink`** イベントで受け取れます：

```js
window.zilt.on('deepLink', (p) => {
  // p の形（組み込み TS 型と完全に一致）：
  // {
  //   url?: string,
  //   files: string[],
  //   parsed?: { positional: string[], flags: { key: string, value: string | null }[], subcommand: string | null }
  // }
  if (p.files?.length) openFilesInEditor(p.files);
  console.log(p.url, p);
});
```

コールドスタート時のパラメータは**ページのナビゲーション完了後に発行**されるため、初期化時に `on('deepLink', ...)` を登録しておけば取りこぼしません。

## 5. 単一インスタンス保護

```zig
.single_instance = true,
.single_instance_key = "<64 文字の hex キー>", // 任意指定（32 バイト）
```

- 2 つ目のインスタンスを起動すると、**起動引数が既存の 1 つ目のインスタンスへ転送され、2 つ目は終了コード 5 で即座に終了します**。
- 転送された引数は 1 つ目のインスタンスの **`deepLink` イベント**として `parsed` 付きで届きます（例：既存ウィンドウで新しいタブとしてファイルを開く）。
- `single_instance_key`（64 文字 hex = 32 バイト鍵）を設定すると、転送データは `{n,s,p}` 形式の密封構造（HMAC-SHA256 による認証）にアップグレードされ、**外部プロセスからの平文の偽造メッセージは拒否されます**。
