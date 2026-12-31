# 実践チュートリアル：最初の完全なアプリ

このチュートリアル 1 本で、日常的に使えるデスクトップアプリ **Zilt Todo（Todo リスト）** をゼロから作ります。順番に：

プロジェクト作成と起動 → Zig バックエンドコマンドの作成 → フロントエンド UI とデータ永続化 → システムトレイとグローバルホットキー → 権限 ACL の絞り込み → アプリ名・アイコン・バージョンの変更 → インストーラのパッケージング。

すべてのステップに**コピー＆ペーストで動く完全なコード**を用意しています。概念を深掘りしたいときは各リンク先へ進んでください。本チュートリアルの API はすべて Zilt 1.0.1 のソースとテンプレートで確認済みです。

::: tip 前提条件
[クイックスタート §1](/ja/guide/getting-started) を完了していること：**Zig 0.17.1** と OS 依存を導入し、フレームワークリポジトリで一度 `zig build` を実行（`zig-out/bin/zilt` CLI を生成済み）。
:::

## ステップ 1：プロジェクトを作成して起動する

**フレームワークリポジトリのルート**で実行します（`zilt new` はカレントのリポジトリからフレームワークソースとテンプレートを読み込みます）：

```sh
# macOS / Linux
./zig-out/bin/zilt new ../zilt-todo -t vanilla -n zilt-todo

# Windows PowerShell / CMD
.\zig-out\bin\zilt.exe new ..\zilt-todo -t vanilla -n zilt-todo

cd ../zilt-todo      # Windows: cd ..\zilt-todo
zig build run
```

タイトルが **Zilt Todo** のウィンドウが開き、テンプレート標準の `greet → Zig`、`システム通知`、`ファイルを開く…` ボタンが表示されれば、フロントエンド・Zig バックエンド・IPC がすべてつながっています。

- ここでは `vanilla` テンプレートを選択：**ビルド手順ゼロ**で、`frontend/` がそのままアセットディレクトリになるため、編集後は `zig build run` だけ。まず仕組みの理解に集中できます。
- Vue / React / Svelte を使う場合は `-t` をテンプレート名（例：`-t react-ts`）に変更し、生成後に `cd frontend && npm install`、`zig build frontend`、`zig build run` の順で実行します。以降の手順は概念的に同じです。
- 生成プロジェクトのファイル構成は [学習ロードマップと基本概念](/ja/guide/learning-path) を参照。

## ステップ 2：最初のバックエンドコマンドを書く

テンプレートの `src/commands.zig` には `greet`、`notifyMe`、`pickFile`、`exitApp` がすでに含まれています。ここでは Todo 用のコマンド `todoSummary` を追加し、Zig 側で集計文言を計算して返します。

`src/commands.zig` を開き、末尾に追加：

```zig
/// フロントエンドから渡された合計数と完了数から集計文を返す。
/// 引数キー（total / done）は invoke 時の JSON キーそのまま。snake_case を維持する。
pub fn todoSummary(ctx: Context, args: struct { total: u32, done: u32 }) !struct { text: []const u8 } {
    const pending = args.total -| args.done; // 飽和減算：done > total でもアンダーフローしない
    const text = try std.fmt.allocPrint(
        ctx.allocator,
        "合計 {d} 件 · 未完了 {d} 件 · 完了 {d} 件",
        .{ args.total, pending, args.done },
    );
    return .{ .text = text };
}
```

ポイント（詳細は [コマンドと IPC](/ja/guide/commands-ipc)）：

- `src/commands.zig` の `pub fn (ctx, args) !Return` はすべて自動的に `invoke` 可能なコマンドになり、関数名＝コマンド名です。
- 動的文字列は `ctx.allocator` で確保（`std.fmt.allocPrint`）。スタック上のバッファを返してはいけません。
- `!T` でエラーを返すとフロントエンドの Promise は reject されます。想定内の業務エラーは `{ ok, reason }` 構造体で返すのがおすすめです。

`zig build test` でテストを実行できます（テンプレートはフレームワークとツールの単体テストを実行）。TypeScript テンプレートなら `zig build gen` で `frontend/bindings/zilt.ts` に型付きの `todoSummary(total, done)` も生成されます。

## ステップ 3：フロントエンド UI と永続化

`frontend/` 配下のテンプレートファイルを以下の 3 ファイルで置き換えます。ロジックはシンプル：入力欄で追加、チェックボックスで完了切替、ボタンで削除、下部に集計表示。データは `window.zilt.store` でアプリデータディレクトリに保存され、再起動後も残ります。

### 3.1 `frontend/index.html`

```html
<!doctype html>
<html lang="ja">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Zilt Todo</title>
  <link rel="stylesheet" href="/styles.css">
</head>
<body>
  <main class="app">
    <h1>Todo リスト</h1>
    <form id="form" class="row">
      <input id="input" type="text" placeholder="Todo を入力して Enter" autocomplete="off" />
      <button type="submit">追加</button>
    </form>
    <p id="summary" class="summary"></p>
    <ul id="list" class="list"></ul>
  </main>
  <script src="/main.js"></script>
</body>
</html>
```

### 3.2 `frontend/main.js`

```js
const STORAGE_KEY = 'todos';
let todos = [];

const $ = (id) => document.getElementById(id);

async function save() {
  // store.set は値を文字列化して保存するため、配列は必ず JSON.stringify する
  await window.zilt.store.set(STORAGE_KEY, JSON.stringify(todos));
}

async function render() {
  const list = $('list');
  list.innerHTML = '';
  for (const todo of todos) {
    const li = document.createElement('li');
    if (todo.done) li.className = 'done';

    const cb = document.createElement('input');
    cb.type = 'checkbox';
    cb.checked = todo.done;
    cb.addEventListener('change', async () => {
      todo.done = cb.checked;
      await save();
      render();
    });

    const text = document.createElement('span');
    text.className = 'text';
    text.textContent = todo.text;

    const del = document.createElement('button');
    del.className = 'del';
    del.textContent = '削除';
    del.addEventListener('click', async () => {
      todos = todos.filter((t) => t.id !== todo.id);
      await save();
      render();
    });

    li.append(cb, text, del);
    list.appendChild(li);
  }
  await updateSummary();
}

async function updateSummary() {
  const total = todos.length;
  const done = todos.filter((t) => t.done).length;
  // ステップ 2 で書いた Zig コマンドを呼び出す
  const { text } = await window.zilt.invoke('todoSummary', { total, done });
  $('summary').textContent = text;
}

async function addTodo(event) {
  event.preventDefault();
  const input = $('input');
  const text = input.value.trim();
  if (!text) return;
  todos.unshift({ id: Date.now(), text, done: false });
  input.value = '';
  await save();
  render();
  // バックエンドコマンドでネイティブ通知を表示（失敗しても主処理は止めない）
  window.zilt.invoke('notifyMe', { title: 'Todo を追加', body: text }).catch(() => {});
}

window.addEventListener('DOMContentLoaded', async () => {
  const raw = await window.zilt.store.get(STORAGE_KEY);
  try {
    todos = raw ? JSON.parse(raw) : [];
  } catch {
    todos = [];
  }
  $('form').addEventListener('submit', addTodo);
  render();
});
```

### 3.3 `frontend/styles.css`

```css
:root { color-scheme: dark; }
* { box-sizing: border-box; }
body { margin: 0; font-family: system-ui, sans-serif; background: #0b0f14; color: #e6edf3; }
.app { max-width: 560px; margin: 48px auto; padding: 0 20px; }
h1 { font-size: 24px; margin: 0 0 16px; }
.row { display: flex; gap: 8px; }
input[type="text"] {
  flex: 1; padding: 10px 12px; border-radius: 8px; font-size: 15px;
  border: 1px solid #2b3640; background: #121a23; color: inherit;
}
button {
  padding: 10px 16px; border-radius: 8px; cursor: pointer;
  border: 1px solid #2b3640; background: #16202b; color: inherit;
}
button:hover { border-color: #3d4d5c; }
.summary { color: #8b98a5; font-size: 13px; min-height: 18px; }
.list { list-style: none; padding: 0; margin: 12px 0 0; display: flex; flex-direction: column; gap: 8px; }
.list li {
  display: flex; align-items: center; gap: 10px; padding: 10px 12px;
  border: 1px solid #223040; border-radius: 10px; background: #101822;
}
.list li .text { flex: 1; }
.list li.done .text { text-decoration: line-through; color: #6e7b89; }
.list .del { padding: 4px 10px; font-size: 12px; }
```

保存して `zig build run` を再実行します（`vanilla` テンプレートは `frontend/` がそのまま埋め込まれるため追加ビルド不要）。Todo を追加・チェック・削除し、アプリを閉じて再起動してもデータが残っていることを確認してください。

> Zig コードなしで `store` が使える理由は、これが Zilt の[組み込み機能](/ja/guide/data-storage-network)だからです：`window.zilt.store.*` はバックエンドがアプリデータディレクトリの `store.json` に書き込みます。ほかの組み込み機能（`fs`・`sql`・`http`・`dialog` 等）も同様です。

## ステップ 4：トレイ、グローバルホットキー、ネイティブ通知

アプリを「トレイに常駐するツール」に変えます：

- ウィンドウを閉じても終了せずトレイへ格納（テンプレートは既に `.close_to_tray = true`）；
- トレイの右クリックメニューに「メインウィンドウを表示」「終了」；
- どのアプリでも `Ctrl+Shift+N` で Todo を呼び戻し、入力欄へフォーカス。

### 4.1 `src/main.zig` の `Config` を編集

`main.zig` の `config` を次のように変更（`tray.menu` と `hotkeys` を追加）：

```zig
pub fn main() !void {
    const config: zilt.Config = .{
        .commands = app.commands,
        .events = app.events,
        .assets = &app.assets,
        .security = app.security,
        // 実行時 ID はパッケージメタデータと同源（データディレクトリ/単一インスタンスもここから派生）
        .app_id = meta.app_id,
        .single_instance_key = meta.single_instance_key,
        .title = comptime std.fmt.comptimePrint("{s}", .{meta.app_name}),
        .width = 1000,
        .height = 700,
        .url = "https://zilt.app/index.html",
        .tray = .{
            .tooltip = comptime std.fmt.comptimePrint("{s}", .{meta.app_name}),
            .menu = &.{
                .{ .label = "メインウィンドウを表示", .id = "show-main" },
                .{ .label = "終了", .id = "quit-app" },
            },
        },
        .hotkeys = &.{
            // key はコンパイル時検証：対応は "A"-"Z"、"0"-"9"、"F1"-"F12" のみ
            .{ .id = "quick-add", .key = "N", .ctrl = true, .shift = true },
        },
        .close_to_tray = true,
        .single_instance = true,
    };
    try zilt.run(comptime flavor.window.apply(config));
}
```

### 4.2 `frontend/main.js` の末尾にイベントリスナーを追加

トレイメニューのクリックもグローバルホットキーもイベントとしてフロントエンドへ届きます（`menu` イベントの `id` はメニュー項目で宣言した `id`）：

```js
// トレイメニュー / メニューバーのリーフ項目クリックはどちらも 'menu' イベントを発火
window.zilt.on('menu', async (e) => {
  if (e.id === 'show-main') {
    await window.zilt.window.show();
    await window.zilt.window.focus();
  } else if (e.id === 'quit-app') {
    await window.zilt.invoke('exitApp', {});
  }
});

// グローバルホットキーは 'hotkey' イベントを発火
window.zilt.on('hotkey', (e) => {
  if (e.id === 'quick-add') {
    document.getElementById('input').focus();
  }
});
```

再び `zig build run` で確認します：

1. ウィンドウの閉じるボタンを押す → ウィンドウは消えるがアプリはトレイに残る；
2. トレイアイコンを右クリック → 「メインウィンドウを表示」「終了」が表示される；
3. `Ctrl+Shift+N` を押す → ウィンドウがトレイから復帰し入力欄にフォーカス（OS や他アプリが使用中なら登録失敗するので別の組み合わせに）；
4. Todo を追加 → ネイティブ通知が表示される。

トレイに追従するポップアップ、動的メニュー、コンテキストメニュー、ディープリンクとファイル関連付け、単一インスタンスの引数転送については [トレイ・メニュー・ホットキー・ディープリンク](/ja/guide/menus-tray-hotkeys) を参照。

## ステップ 5：権限 ACL を絞り込む

テンプレートはすぐ動くように、`src/app_config.zig` でメインウィンドウに `"*"`（すべてのコマンドとイベントを許可）を割り当てています。**公開前には明示的なホワイトリストへ絞り込むべき**です — これが Zilt の [fail-closed セキュリティモデル](/ja/guide/security-acl) の正しい使い方です。

`src/app_config.zig` の `base_security` を次に置き換えます：

```zig
const base_security: zilt.security.Options = .{ .capabilities = &.{.{
    .name = "main-local",
    .windows = &.{"main"},
    .commands = &.{
        // カスタムコマンド（src/commands.zig の pub fn 名）
        "todoSummary",
        "notifyMe",
        "exitApp",
        // フロントエンドが使う組み込み機能の内部ルート（迷ったら window.zilt.commands.metadata()）
        "__zilt.store",
        "__zilt.window",
    },
    .events = &.{},                 // フロントエンドからバックエンドへの emit はなし
    .receive_events = &.{ "menu", "hotkey" }, // フロントエンドが on で購読できるイベント
}} };
```

`pub const security: zilt.security.Options = flavor.security.apply(base_security);` はそのまま維持します。`zig build run` で再確認：Todo の追加・チェック・削除、トレイメニュー、ホットキーがすべて動くはずです。

::: warning `PermissionDenied` が出たら
- どこかの機能がホワイトリストにないという意味です：`.commands` / `.receive_events` / `.events` を確認；
- 組み込み機能の内部ルートは `__zilt.store`・`__zilt.fs`・`__zilt.window`・`__zilt.dialog` のような名前で、これも `.commands` の枠を使います；
- ファイル・HTTP・サブプロセスにはリソース scope（`fs:documents/**`、`http:https://api.example.com/*`、`shell:git`）が別途必要です — [セキュリティと ACL](/ja/guide/security-acl) を参照。
:::

## ステップ 6：アプリ名・アイコン・バージョンを自分のものに

`src/project.zig` を編集：

```zig
pub const app_name = "Zilt Todo";
pub const publisher = "Your Name";
pub const version = "0.1.0";
pub const app_id = "com.example.ziltodo";   // データディレクトリと単一インスタンス識別子に影響
pub const exe_name = "zilt-todo.exe";      // Windows 実行ファイル名
pub const icon: ?[]const u8 = "frontend/app.ico"; // null = 内蔵 Zig アイコン
```

正方形の PNG（256×256 以上推奨）を用意し、`zilt` CLI で複数サイズの `.ico` を生成します（Windows のタスクバー／インストーラアイコンのにじみを防ぐ）：

```sh
# zilt はフレームワークリポジトリで `zig build` 後に zig-out/bin/ へ生成される CLI
zilt icon assets/logo.png -o frontend/app.ico --sizes 16,32,48,256
```

再び `zig build run` すると、タイトル、タスクバー／トレイアイコン、Windows 実行ファイルのリソースがあなたのアイコンに変わります（見た目は CSS を編集）。

> 開発版と正式版でアプリ名・データディレクトリ・更新チャネルを分けたい場合は、`zilt.dev.json` / `zilt.beta.json` / `zilt.prod.json` と `zilt.config.json` の flavor 機構が環境ごとに `app_name` / `app_id` / `update_channel` を上書きします。詳しくは [クイックスタート](/ja/guide/getting-started)。

## ステップ 7：パッケージして配布する

`zig build run` が問題なく動くことを確認したら、プロジェクトルートで：

```sh
# Windows：dist/<名前>.zip ポータブル版 + dist/<名前>-setup.exe NSIS インストーラを生成
zig build bundle

# Linux：.deb、AppDir、squashfs、flatpak ディレクトリ、rpm spec、AppImage ビルドスクリプトを dist/ に生成
zig build pack
```

- 成果物は既定でプロジェクトルートの `dist/` に出力（Linux は環境変数 `ZILT_PACK_OUT=<dir>` で変更可能）；
- パッケージは ReleaseSafe でビルドされ、Windows 版は GUI サブシステム（実行時にコンソールウィンドウを出さない）；
- macOS の Universal `.app` / DMG / 公証 / MAS、各プラットフォームのコード署名、自動更新の鍵生成は [パッケージングと更新](/ja/guide/packaging-updates) を参照；
- 商用証明書で署名されていないインストーラは Windows SmartScreen / macOS Gatekeeper に引っかかることがあります。対処法は [FAQ・トラブルシューティング](/ja/guide/faq)。

## ステップ 8：次にやること

Zilt デスクトップアプリの一連の流れを体験できました。興味に合わせて次へ進みましょう：

- **更新機能を追加**：GitHub Releases から署名検証・差分ダウンロード・失敗時ロールバック付きの更新 → [パッケージングと更新](/ja/guide/packaging-updates)
- **フレームレスなタイトルバー／マルチウィンドウ／子 WebView ペイン** → [マルチウィンドウと子 WebView](/ja/guide/windows-webviews)
- **Vue / React / Svelte + TypeScript バインディングに変更** → [クイックスタート](/ja/guide/getting-started)、[コマンドと IPC](/ja/guide/commands-ipc)
- **Todo 機能を AI Agent（MCP）に公開**：`commands.zig` の `todoSummary` などが自動的に MCP ツールになります → [モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent)
- **iOS / Android 版を作る** → [モバイル・MCP・デバッグ](/ja/guide/mobile-mcp-agent)
- **ホスト拡張プラグインを書く** → [プラグイン](/ja/guide/plugins)
- **API 名・設定フィールド・イベント一覧を調べる** → [API・設定チートシート](/ja/guide/api-cheatsheet)

エラーが出たらまず [FAQ・トラブルシューティング](/ja/guide/faq) を確認し、それでも解決しない場合は `zilt doctor` の出力と最小再現を添えて [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a) へ投稿してください。
