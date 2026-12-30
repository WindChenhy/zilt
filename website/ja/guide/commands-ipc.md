# コマンドとフロントエンド IPC

Zilt はページにグローバルオブジェクト `window.zilt` を注入し、各 OS の**ネイティブ WebView メッセージブリッジ**（WebView2 の `chrome.webview`、WKWebView の `WKScriptMessageHandler`、WebKitGTK のスクリプトメッセージハンドラー）を通じて通信します。IPC のためのローカル TCP ポートは開きません。

## 1. Zig でコマンドを定義する

`src/commands.zig` にある `pub fn` はすべてフロントエンドから呼び出せるコマンドになります。第 1 引数は `zilt.Context`、第 2 引数は引数を表す構造体、戻り値は構造体・スカラー・`void`（エラーユニオン `!T` も可）です。

```zig
const std = @import("std");
const zilt = @import("zilt");
const Context = zilt.Context;

pub fn greet(ctx: Context, args: struct { name: []const u8 }) !struct { message: []const u8 } {
    return .{ .message = try std.fmt.allocPrint(ctx.allocator, "Hello, {s}! (from Zig)", .{args.name}) };
}

pub fn notifyMe(ctx: Context, args: struct { title: []const u8, body: []const u8 }) !void {
    ctx.notify(args.title, args.body);
}
```

`src/main.zig` の `zilt.Config` にコマンド表・イベント表・アセット・ACL を渡します。

## 2. TypeScript バインディングの生成

プロジェクトルートで実行します：

```sh
zig build gen
```

Zig のシグネチャから TypeScript ラッパー（通常 `frontend/bindings/`）と権限マニフェストを自動生成します。実行時には `window.zilt.commands.metadata()` でコマンドメタデータを取得することもできます。

## 3. JavaScript からの呼び出しとイベント

### コマンド呼び出し

```js
const res = await window.zilt.invoke('greet', { name: 'Zilt' });
console.log(res.message); // "Hello, Zilt! (from Zig)"
```

`invoke(method, args)` は `Promise` を返します。成功時は resolve、エラーまたは ACL 拒否時は reject されます。

### イベントの送受信

```js
// イベント購読（戻り値の関数を呼ぶと解除）
const unlistenMenu = window.zilt.on('menu', (payload) => {
  console.log('Menu clicked:', payload.id);
});

// フロントエンドからバックエンドへイベント送信
window.zilt.emit('myEvent', { value: 42 });

unlistenMenu(); // リーク防止のため不要になったら解除
```

## 4. 組み込み名前空間

独自の Zig コマンドを書かなくても、次の組み込み API が利用できます（ACL の許可が必要です）：

| 名前空間 / メソッド | 用途 |
|---|---|
| `window.zilt.window.*` | ウィンドウの作成・最小化・最大化・閉じる・フォーカス・情報取得（`partition` 対応） |
| `window.zilt.startDragging()` | フレームレスのカスタムタイトルバーからウィンドウドラッグ開始 |
| `window.zilt.windowState.get() / save()` | ウィンドウ位置・サイズの保存と復元 |
| `window.zilt.http.request(opts)` | バックエンド経由の HTTP リクエスト（非同期 Promise） |
| `window.zilt.opener.openUrl / openPath / reveal` | OS 既定のハンドラーで URL・パスを開く、ファイルマネージャーで表示 |
| `window.zilt.plugins.*` | プラグイン状態の取得・再起動・設定・実行時権限の管理 |
| `window.zilt.log(level, msg)` | アプリケーションログの書き込み |

## 5. 大容量・バイナリデータ

ZBF1 フレーム形式（32 KiB 分割 + FNV-1a チェックサム）によるバイナリ IPC 転送に対応しています。

::: info 実装上の境界
macOS / Linux のバイナリ転送は現在、base64 を含むテキスト分割評価によるもので、**ゼロコピーの共有メモリ経路ではありません**。Windows ではネイティブの `postMessage` ArrayBuffer / SharedBuffer 経路を利用できます。高スループット用途では対象 OS での計測をおすすめします。
:::
