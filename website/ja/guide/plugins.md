# プラグインシステム

Zilt のプラグインプラットフォーム v2 により、ホストバイナリを再コンパイルせずにネイティブ機能を拡張できます。細粒度の権限とプロセス分離により、サードパーティコードのリスクを抑えます。

## 1. アーキテクチャ

- **プロセス外プラグインの監視管理**：外部プラグインは独立プロセスとして実行・監視されます。プラグインのクラッシュでホストが落ちることはなく、ポリシーに応じて自動再起動できます（`window.zilt.plugins.restart`）。
- **統一されたコマンドルーティング**：プラグインのコマンドは `window.zilt.invoke('<plugin>.<cmd>', args)` にそのままマウントされ、フロントエンドから透過的に呼び出せます。
- **逆方向 RPC と権限マトリクス**：プラグインからホスト機能（ダイアログ、制限されたファイルアクセス、通知など）を呼ぶ際も、すべて権限マトリクスを通過し、必要に応じてユーザーの許可を求めます。

## 2. 公式プラグインとレジストリ

リポジトリの `plugins/` には **30 個の公式プラグイン**（10 個の Node `.mjs` プラグイン + 20 個の純 Zig ネイティブバイナリプラグイン、後者は Node 不要）と厳選インデックスが用意されています。複数ソースの registry でパッケージのハッシュと配布元を検証します。一覧と使用例は [公式プラグイン一覧](/ja/guide/official-plugins) を参照してください。

## 3. フロントエンドからの管理

```js
// プロセス外プラグインの監視状態を取得
const status = await window.zilt.plugins.status();

// プラグインのコマンドを呼ぶ（<プラグイン名>.<コマンド名>）
const result = await window.zilt.invoke('my-plugin.doSomething', { input: 'abc' });

// 設定スキーマと現在値の取得・更新
const settings = await window.zilt.plugins.settings('my-plugin');
await window.zilt.plugins.setSetting('my-plugin', 'autoStart', true);
```

## 4. 独自プラグインの開発

API リファレンスはソースから自動生成され、コードと乖離しません：

- **[プラグイン API 完全リファレンス（PLUGIN_API.md）](https://github.com/WindChenhy/zilt/blob/main/docs/PLUGIN_API.md)** — manifest v2 フィールド、逆方向 RPC、権限定義、パッケージング
- リポジトリ `plugins/` 内の公式プラグインのソースが最も参考になる実装例です。
- 権限設計については [セキュリティモデルと ACL](/ja/guide/security-acl) もご覧ください。
