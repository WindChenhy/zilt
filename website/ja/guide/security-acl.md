# セキュリティモデルと権限 ACL

Web 技術ベースのデスクトップアプリにおける最大の攻撃面は「ページ内の任意の JavaScript がネイティブ機能を呼べてしまう」ことです。Zilt の既定方針は、**ACL の capability で明示的に許可されていないコマンド・イベント購読・イベント受信はすべて拒否する**ことです。

## 1. Capability 許可リスト

`src/app_config.zig` で `zilt.security.Options` を使って、ウィンドウ・オリジンごとの権限を宣言します：

```zig
const zilt = @import("zilt");

const base_security: zilt.security.Options = .{
    .capabilities = &.{
        .{
            .name = "main-local",
            .commands = &.{"greet", "pingBackend", "__zilt.window"},
            .events = &.{"menu", "hotkey"},
            .receive_events = &.{"menu", "hotkey"},
        },
    },
};

pub const security = base_security;
```

- `name`：権限セットの識別名
- `commands`：呼び出しを許可するコマンド一覧（テンプレート既定の `"*"` は開発用簡略指定です。**配布前には明示リストへ絞ってください**）
- `events`：フロントエンドから `emit` を許可するイベント名
- `receive_events`：フロントエンドが `on` で購読・受信を許可されるイベント名

`zilt.config.json` の flavor 上書き（`flavor.security.apply`）により、`dev` と `prod` で異なる権限範囲を適用できます。

## 2. リモートコンテンツと Isolation Pattern

- 外部 URL を読み込む場合（内蔵アセット以外）、ローカルの高権限 capability は自動的には引き継がれません。
- **Isolation Pattern** を実装：信頼できないフロントエンドコードをサンドボックス iframe に隔離し、隔離コンテキストで署名（`sealed`）したメッセージだけをバックエンドへ中継します。XSS から直接ネイティブ API を呼ばれるリスクを低減します。

## 3. プラグインの実行時権限

プロセス外プラグインがファイルシステム・通知・ネットワークなどの機微操作を行う際は権限チェックが行われ、許可結果はアプリデータ領域の `plugin-acl.json` に保存されます。

```js
const perms = await window.zilt.plugins.permissions.list();
await window.zilt.plugins.permissions.respond(id, true, { remember: true });
await window.zilt.plugins.permissions.grant('my-plugin', 'fs', 'read:$HOME/Documents/*');
await window.zilt.plugins.permissions.revoke('my-plugin', 'fs', 'read:$HOME/Documents/*');
```

## 4. サプライチェーンと更新の検証

- 差分・全量ともに **ed25519 署名**と **SHA-256 ハッシュ**を検証し、適用前に再確認します。
- 公式プラグイン registry と複数ソースのインデックスは、パッケージのハッシュと配布元ポリシーを検証します。

## 5. 脆弱性の報告

修正前のセキュリティ脆弱性を公開 Issue・Discussion・PR で報告することは**絶対にやめてください**：

- 非公開報告先：[GitHub Private Security Advisory](https://github.com/WindChenhy/zilt/security/advisories/new)
- ポリシー：[SECURITY.md](https://github.com/WindChenhy/zilt/blob/main/SECURITY.md)

> **監査状況の正直な説明**：内部の詳細なセキュリティ監査は実施済みですが、**独立した第三者機関による外部監査は未委託・未実施**です。高いコンプライアンス要件がある環境では、この点を考慮してください。
