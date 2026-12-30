# プラットフォーム能力マトリクスと既知の境界

Zilt は機械可読な単一の能力リスト（`src/zilt/platform/interface.zig`）を管理し、CI で「実装済みは必ず登録・未実装は登録禁止」を強制しています。以下の数値は `zig build check-docs` によってソースとの一致が検証されています。

v1.0.1 時点で **77 項目の独立能力**を定義しており、各 OS の実装数は次のとおりです：

| プラットフォーム | 実装数 | WebView / ネイティブ基盤 |
|---|---|---|
| Windows | **63** | WebView2（手書き COM バインディング）+ Win32 |
| Linux | **55** | GTK4（標準）/ GTK3 legacy + WebKitGTK |
| macOS | **51** | WKWebView + Cocoa / AppKit |
| iOS | **30** | WKWebView + UIKit（モバイル固有の `data_partition` / `incognito` を含む） |
| Android | **28** | Android System WebView + ネイティブシェル |

> モバイルの数が少ないのは、OS 自体にデスクトップの概念（システムトレイ・自由な浮動ウィンドウなど）がないためです。モバイル間の共通対等集合は 28 項の積集合で評価しつつ、iOS 固有のデータ分割やシークレットモード等も個別に記録しています。77 項の全表は [ZILT.md §2](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md) をご覧ください。

## デスクトップの主な特徴

- **マルチウィンドウ**：作成・破棄、親子関係、フレームレス、常に手前、`window mask`（macOS はレイヤーのアルファマスクで形状を切り抜き、当たり判定は矩形）、位置・サイズの保存。
- **子 WebView（`webviews.*`）**：1 つのウィンドウ内に複数の独立 WebView を配置し、領域・URL・UserAgent・JS 実行を制御。macOS の `tray_attach_window` ではトレイアイコンの左クリックで付随ウィンドウを開閉できます。
- **トレイとメニュー**：メニューモードと attach モードのトレイ、動的コンテキストメニュー。
- **OS 連携**：ファイル／ディレクトリダイアログ、ドラッグ＆ドロップ、クリップボード、グローバルホットキー、自動起動、通知、ファイル関連付け（3 デスクトップ OS）、ファイル監視。
- **WebView プロファイル**：Windows の WebView2 ランタイム 4 種の供給モード、ウィンドウごとの `partition`（永続化分離領域）・`incognito`。

## 既知の制限事項（正直な一覧・v1.0.1）

以下は**未対応または制限がある**項目です。採用前にご確認ください：

| 項目 | 状況 |
|---|---|
| macOS のウィンドウ別プロキシ（`per_window_proxy`） | **未対応**。WebKit の `WKWebsiteDataStore.proxyConfigurations` は Swift overlay API 経由でのみ公開されており、Objective-C で生成できるクラスがありません。`must_not_have` に明記しています。 |
| Android のウィンドウ別ストレージ分離・シークレット | Android System WebView の API 上未対応。 |
| CDP（Chrome DevTools Protocol） | 完全な CDP 対応は Windows（WebView2）のみ。macOS / Linux の子 webview への CDP 呼び出しは `NotSupported` を返します。 |
| 仮想入力 `input.*` | Windows のみ実装（自動化・Agent 用）。 |
| ゼロコピーではないバイナリ IPC | Windows はネイティブバイナリ対応。macOS / Linux は base64 テキスト分割での転送のため非ゼロコピー。 |
| `.app` バンドルの差分更新 | バンドル全体の署名のため macOS では全量 staging のみ（素のバイナリ差分は利用可能）。 |
| モバイル実機検証 | コンパイル確認とシミュレータ／エミュレータ CI の証跡はありますが、**実機検証は現在保留中**です（検証端末がないため）。利用端末での事前確認を推奨します。 |
| 第三者セキュリティ監査と署名 | 独立した外部監査は未委託。公式 Release のインストーラーは証明書署名・公証なし（[パッケージングと署名](/ja/guide/packaging-updates)を参照）。 |

## Tauri 2 / Wails 3 との詳細比較

根拠付きの項目別比較はリポジトリの [COMPARISON_TAURI2_WAILS3.md](https://github.com/WindChenhy/zilt/blob/main/docs/COMPARISON_TAURI2_WAILS3.md) をご覧ください。
