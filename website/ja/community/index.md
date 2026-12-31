# コミュニティガイド

Zilt のコミュニティはすべて **GitHub** 上にあります。別途アカウント登録や外部チャットグループへの参加は不要で、有益な質問と回答はすべて公開・検索可能な形で残ります。

👉 **コミュニティ広場**：[github.com/WindChenhy/zilt/discussions](https://github.com/WindChenhy/zilt/discussions)

**日本語での投稿も歓迎です**（英語・中国語も共通語として使えます）。

## 0. まずは学ぶ：初心者向け学習入口

質問する前に、以下のドキュメントから始めるとスムーズです：

| 現在の状況 | ここから始める |
|---|---|
| Zilt 初めてで、どこから学ぶか迷う | [学習ロードマップと基本概念](/ja/guide/learning-path) — プロジェクト構成、基本概念、7 ステップのルート |
| 完全なサンプルに沿ってアプリを作りたい | [実践チュートリアル：最初の完全なアプリ](/ja/guide/first-app) — Todo アプリをゼロから作ってパッケージ |
| API / 設定フィールド / イベントを調べたい | [API・設定チートシート](/ja/guide/api-cheatsheet) |
| エラー、環境問題、プラットフォームの限界 | [FAQ・トラブルシューティング](/ja/guide/faq)、[プラットフォーム能力と制限](/ja/guide/platform-matrix) |

## 1. カテゴリの使い分け

| カテゴリ | リンク | 向いている内容 |
|---|---|---|
| 📣 Announcements | [お知らせ](https://github.com/WindChenhy/zilt/discussions/categories/announcements) | リリースノート、ロードマップの変更、コミュニティのルール（まずは[歓迎スレッド](https://github.com/WindChenhy/zilt/discussions/1)へ） |
| 🙋 Q&A | [質問・相談](https://github.com/WindChenhy/zilt/discussions/categories/q-a) | 環境構築の失敗、API の使い方、ビルド／実行時エラー。解決したら **Mark as answer** を付けてください |
| 💡 Ideas | [機能提案](https://github.com/WindChenhy/zilt/discussions/categories/ideas) | まだ固まっていないアイデア、API 設計の議論、RFC。まとまったら Issue へ変換します |
| 🎨 Show and tell | [作品紹介](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) | Zilt で作ったアプリの自慢！スクリーンショットや配布リンクをどうぞ |
| 🗳️ Polls | [アンケート](https://github.com/WindChenhy/zilt/discussions/categories/polls) | 次に優先すべきプラットフォームやプラグインの投票 |
| 💬 General | [雑談](https://github.com/WindChenhy/zilt/discussions/categories/general) | 自己紹介やカジュアルな話題 |

## 2. 素早い回答を得るために

現在 Zilt は個人（solo）が余暇でメンテナンスしています。情報が揃っているほど迅速に解決できます。以下を添えてください：

1. **Zig バージョン**（`zig version`、現在は `0.17.1`）と **Zilt のバージョン／コミット**。
2. **ホスト OS**（例：Windows 11 x64、macOS 15 arm64、Ubuntu 24.04）と**対象プラットフォーム**。
3. **`zilt doctor` の出力全文**（フレームワークのリポジトリ内なら `zig build doctor`）。
4. **最小再現**：最小構成の GitHub リポジトリへのリンクが最も効果的です。なければ最小のコード・設定を貼り付けてください。
5. **期待する動作と実際の動作**：エラーメッセージは途中で切らず全文を記載してください。

## 3. Issues・セキュリティ・貢献

- **Bug 報告**：[新規 Issue](https://github.com/WindChenhy/zilt/issues/new/choose) →「Bug 報告」フォーム（`bug` ラベル自動付与）。確認済みの不具合を扱います。
- **機能リクエスト**：範囲が明確なものは「機能リクエスト」フォームへ。漠然としたアイデアは Ideas へ。
- **セキュリティ脆弱性**：**公開投稿は厳禁**です。[非公開のセキュリティアドバイザリ](https://github.com/WindChenhy/zilt/security/advisories/new) から報告してください。
- **初心者向けタスク**：[good first issue ラベル一覧](https://github.com/WindChenhy/zilt/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22)。
- **コントリビューションガイド**：[CONTRIBUTING.md](https://github.com/WindChenhy/zilt/blob/main/CONTRIBUTING.md)（テストゲート、能力リストの同期ルール、PR 手順）。

## 4. 公開ロードマップとガバナンス文書

方針・API 凍結の約束・検収証跡はすべて `docs/` でコードと一緒にバージョン管理されています：

- 📅 [ROADMAP.md](https://github.com/WindChenhy/zilt/blob/main/docs/ROADMAP.md)
- 🧊 [API_FREEZE.md](https://github.com/WindChenhy/zilt/blob/main/docs/API_FREEZE.md)（非推奨化には 2 マイナー以上の猶予期間）
- 🧪 [ACCEPTANCE_v1.0.1.md](https://github.com/WindChenhy/zilt/blob/main/docs/ACCEPTANCE_v1.0.1.md)
- 🔐 [SECURITY.md](https://github.com/WindChenhy/zilt/blob/main/SECURITY.md)

## 5. 翻訳に協力する

このサイトは VitePress で生成されており、ソースはすべてリポジトリの `website/` にあります。各ページ下部の **「在 GitHub 上编辑此页 / Edit this page on GitHub」** から誤字修正や翻訳の改善を提案できます。

翻訳が途中の言語（韓・西・仏・独・葡・露・インドネシア語）の未翻訳ページは、`i18nFallback: true` という frontmatter と言語別の案内バナーを付けた英語原文ファイルとして既に存在します。`website/<locale>/guide/<slug>.md` を直接編集して本文を訳し、案内バナーと `i18nFallback: true` を削除するだけで完了です（設定ファイルの変更は不要で、サイドバーの `(English)` 表示は自動で消えます）。`main` へのマージ後、約 30 秒で自動公開されます。
