# データ保存・ファイル・ネットワーク API の実践

自分で Zig のバインディングを書かなくても、`window.zilt.*` からシステム標準の機能をすぐ呼べます（許可されるかどうかは [ACL](/ja/guide/security-acl) で制御）。**すべて非同期の `Promise` を返すので必ず `await` してください。**

## 1. キー値ストア：`store`

設定値などを `store.json` に保存します。

```js
await window.zilt.store.set('theme', 'dark'); // value は String(value) に変換される！
await window.zilt.store.set('config', JSON.stringify({ fontSize: 14 })); // オブジェクトは自分で JSON 化

const theme = await window.zilt.store.get('theme');
const cfg = JSON.parse((await window.zilt.store.get('config')) ?? '{}');
const keys = await window.zilt.store.keys();
await window.zilt.store.remove('theme');
```

::: warning 暗号化のプラットフォーム差
`Config.store_encrypted = true` を設定すると **Windows では DPAPI（現在のユーザー範囲）で暗号化**されます（`dpapi:` プレフィックス付き）。**Linux には DPAPI がないため平文保存になります**（ソースに明記された制限）。機密情報を Linux の平文 store にそのまま入れないでください。
:::

## 2. スコープ付きファイルシステム：`fs`

すべてのメソッドに省略可能な `scope` 引数があり、**省略時は `'appData'`（アプリ私有データ領域）** になります。

| scope | 対象ディレクトリ |
|---|---|
| `'appData'`（既定） | アプリデータ直下（Windows は `%LOCALAPPDATA%\<app_id>` など） |
| `'appConfig'` / `'appCache'` | 設定 / キャッシュ領域 |
| `'documents'` / `'downloads'` / `'desktop'` | ユーザーのドキュメント / ダウンロード / デスクトップ |
| `'pictures'` / `'videos'` / `'home'` / `'temp'` | ピクチャ / ビデオ / ホーム / 一時ディレクトリ |
| `'exe'` | 実行ファイルのあるディレクトリ |

私有領域以外を使うには `scopes` に `"fs:documents/**"` のような規則を書くか、実行時に `window.zilt.acl.grant('fs', 'documents/**')` で許可を与えます。

### 戻り値とエンコード（`fs_shared.zig` の実装準拠）

```js
await window.zilt.fs.write('notes/a.txt', 'こんにちは Zilt'); // 文字列バイトをそのまま書き込み、成功で true（上限 32 MiB）

const text = await window.zilt.fs.read('notes/a.txt');        // 中身の文字列がそのまま返る！（既定 32 MiB まで）

await window.zilt.fs.append('notes/a.txt', '\n追記');
const ok = await window.zilt.fs.exists('notes/a.txt');         // true / false
const entries = await window.zilt.fs.readDir('notes');          // [{ name, dir, size }] 配列
const info = await window.zilt.fs.stat('notes/a.txt');
await window.zilt.fs.mkdir('backup');
await window.zilt.fs.rename('notes/a.txt', 'notes/b.txt');
await window.zilt.fs.copy('notes/b.txt', 'backup/b-copy.txt'); // コピー元・コピー先それぞれ ACL 検証
await window.zilt.fs.remove('notes/b.txt');
await window.zilt.fs.removeDir('backup');

const roots = await window.zilt.fs.roots(); // { appData: "...", documents: "...", ... } 各領域の実パス

await window.zilt.fs.write('todo.md', '# やること', 'documents'); // scope 指定（要 scopes ACL）
```

大きなバイナリを扱う場合は、`readStream`（`fsChunk` イベントで base64 分块受信、既定 64 KiB/塊）や `watch`（`fsEvent` 通知）を使うか、Zig の `commands.zig` に `std.Io` のストリームコピー処理を書くのが確実です。

## 3. データベース：`sql`（SQLite 標準搭載、MySQL/PostgreSQL も可）

```js
const db = 'app.db'; // SQLite ファイルパス（リモート DB のときは接続 DSN）

await window.zilt.sql.migrate(db, 1, [
  `CREATE TABLE IF NOT EXISTS notes (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     title TEXT NOT NULL,
     body TEXT NOT NULL
   )`,
]); // SQLite では成功後に PRAGMA user_version = 1 が設定される

await window.zilt.sql.execute(db, 'INSERT INTO notes (title, body) VALUES (?, ?)', ['メモ', 'パラメータ化で安全']);
const rows = await window.zilt.sql.query(db, 'SELECT id, title FROM notes ORDER BY id DESC LIMIT ?', [10]);
```

引数マッピング：`number` → int/real、`string` → text、`null` → 空値。明示する場合は `{ int: 1 }` / `{ real: 1.5 }` / `{ text: 'x' }` も使えます。リモート DB は第 4 引数 `engine` に `'mysql'` / `'postgresql'`（`'postgres'` も可）を渡し、第 1 引数に DSN（例 `'mysql://user:pass@host:3306/db'`）を指定します。

## 4. HTTP 通信：`http`（CORS を気にしないバックエンド経由）

### 通常のリクエスト

```js
const res = await window.zilt.http.request({
  url: 'https://api.example.com/items',
  method: 'POST',
  headers: { 'Content-Type': 'application/json', Authorization: 'Bearer xxx' }, // 'K: V\n' 文字列でも可
  body: JSON.stringify({ name: 'demo' }),
  timeout_ms: 15000,           // 既定 30000ms
  followRedirects: true,       // 既定 true
  // proxy: 'http://127.0.0.1:7890',
  // insecureTls: false,       // 自己署名証明書の検証無視はテスト専用！本番では絶対に true にしないこと
});
const data = JSON.parse(res.body); // { status, body } が返る
```

URL は `scopes` の `"http:https://api.example.com/*"` のように許可されている必要があります。

### ストリームダウンロードとアップロード

```js
// ダウンロード（塊ごとのコールバック付き）
const { status, bytes, chunks } = await window.zilt.http.stream(
  { url: 'https://example.com/big.bin', timeout_ms: 120000 },
  (chunkBytes, seq) => { /* chunkBytes は Uint8Array */ }
); // 最終的に { status, bytes: Uint8Array, chunks } を返す

// multipart/form-data アップロード（強制 POST）
await window.zilt.http.upload({
  url: 'https://api.example.com/upload',
  parts: [
    { name: 'title', data: 'hello' },
    // バイナリ部分は base64 文字列 + encoding: 'base64' を明示する
    // { name: 'file', filename: 'a.png', contentType: 'image/png', encoding: 'base64', data: base64Str },
  ],
  onProgress: (written, total) => console.log(written, total),
});

// レジューム可能な分割アップロード（PATCH + Upload-Offset、状態を appData に保存）
try {
  await window.zilt.http.uploadResumable({
    url: 'https://upload.example.com/tus/123',
    path: '/absolute/path/to/big.mp4', // ローカルの絶対パス（fs scope チェック対象）
    chunkSize: 64 * 1024,
    onProgress: (written, total) => console.log(written, total),
  });
} catch (e) {
  // 中断時もエラーオブジェクトに保存済み offset が入り、次回はそこから再開する
  console.error('中断位置 offset =', e.offset);
}
```

::: info 進捗表示の OS 差
Windows では約 **10Hz 間引きの実バイト進捗**が届きますが、Linux（libsoup3）にはバイト単位の進捗 API がないため **0 / total の 2 フレーム**だけになります。
:::

## 5. WebSocket：`ws`

```js
const id = await window.zilt.ws.connect('wss://echo.websocket.org', {});

const off = window.zilt.ws.on(id, (evt) => {
  // wsEvent 経由で届き、evt.kind は 'open' | 'message' | 'close' | 'error'
  if (evt.kind === 'message') console.log('受信：', evt);
  if (evt.kind === 'close') off();
});

await window.zilt.ws.send(id, 'hello');
await window.zilt.ws.close(id, 1000, 'bye');
```

## 6. ネイティブダイアログ：`window.zilt.dialog`

```js
// ファイル選択：キャンセルなら null、選べばパス文字列
const path = await window.zilt.dialog.openFile({
  title: '画像を選択',
  filters: [{ name: '画像', pattern: '*.png;*.jpg' }], // name と pattern
});

const files = await window.zilt.dialog.pickFiles({ title: '複数選択' });

// 名前を付けて保存：`default_name` はスネークケースで書く（camelCase 変換されない！）
const saveTo = await window.zilt.dialog.saveFile({ title: '書き出し', default_name: 'export.json' });

const dir = await window.zilt.dialog.pickFolder({ title: 'フォルダ選択' });

// メッセージボックス：'ok' | 'cancel' | 'yes' | 'no' が返る
const answer = await window.zilt.dialog.messageBox({
  caption: '削除の確認',
  text: '本当に削除しますか？',
  kind: 'warning',     // 'info' | 'warning' | 'error' | 'question'
  buttons: 'yes_no',   // 'ok' | 'ok_cancel' | 'yes_no'
});
```

## 7. 子プロセス・システム情報・OS 連携

### 子プロセス `process`

```js
// spawn({ id, argv, path })：id は自分で一意な正数を指定する（省略すると 0 になり複数起動で衝突するため）
// 作業ディレクトリを表すフィールド名は実装（builtin.zig）では `path` です
await window.zilt.process.spawn({ id: 1001, argv: ['git', 'status', '--short'], path: '/path/to/repo' });

const offProc = window.zilt.process.on(1001, (evt) => {
  console.log('子プロセスのイベント：', evt); // stdout/stderr/終了イベントが processEvent として届く
});

await window.zilt.process.kill(1001, 1);
```

子プロセス起動には `scopes` の `"shell:git"` のような許可が必要です。

### その他のシステム連携まとめ

```js
// システム情報
const osInfo = await window.zilt.system.os();
const monitors = await window.zilt.system.monitors();
const cursor = await window.zilt.system.cursorPosition();

// ログイン時自動起動（query の戻り値は { enabled, command }）
const st = await window.zilt.autostart.query();
await window.zilt.autostart.enable(['--minimized']);
await window.zilt.autostart.disable();

// 外観（角丸の好みなど）
await window.zilt.appearance.apply({ cornerPreference: 'round' });

// タスクバーの進捗とバッジ
await window.zilt.taskbar.progress(45, 'normal');
await window.zilt.taskbar.clearProgress();
await window.zilt.taskbar.badgeCount(3);
await window.zilt.taskbar.flash(3);

// 通知（schedule はプロセス内タイマーのため、アプリ終了中は発火しない）
await window.zilt.notification.show({ title: '完了', body: 'ビルドが終わりました' });
await window.zilt.notification.schedule({ tag: 'r1', title: '休憩', body: '伸びをしよう', delay_ms: 60000 });

// 既定アプリで URL・パスを開く
await window.zilt.shell.openUrl('https://github.com/WindChenhy/zilt');
await window.zilt.opener.reveal('/path/to/file.pdf');

// パス操作もすべて Promise！
const joined = await window.zilt.path.join('a', 'b', 'c.txt');
const name = await window.zilt.path.basename(joined);
```
