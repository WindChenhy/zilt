# パッケージング・署名・自動更新

Zilt はバンドル、インストーラーメタデータ生成、差分更新ツールをビルド／CLI ツールに直接内蔵しています。外部のパッケージングフレームワークは不要です。

## 1. 対応パッケージ形式

プロジェクトルートで `zig build pack` を実行します：

| OS | 形式 | 補足 |
|---|---|---|
| Windows | NSIS `-setup.exe`、ポータブル `zip` | カスタムアイコン、ファイル関連付け、アンインストーラー |
| macOS | Universal `.app` + `.dmg`（x86_64 + arm64）、MAS `.pkg` | `lipo` で両アーキテクチャを結合。entitlements と `notarytool` スクリプト付き |
| Linux | `.deb`、`.rpm`、AppImage / `.squashfs`、Flatpak マニフェスト、AUR `PKGBUILD` | 標準では GTK4 / WebKitGTK 6.0 向け |

## 2. コード署名と公証（正直な説明）

### 独自の証明書で署名する場合

- **Windows**：リリース secrets またはローカル署名オプションで証明書を設定します。未設定の場合は未署名です。
- **macOS**：`ZILT_MACOS_CODESIGN_IDENTITY` に Developer ID Application の証明書名を設定すると `codesign.sh` が `.app` を署名します。未設定または空文字列の場合は **ad-hoc 署名（`-`）にフォールバック**します。公証は `APPLE_ID` などの環境変数で `notarytool` を呼び出します。
- **MAS pkg**：別途 Apple Distribution / Mac App Distribution のインストーラー証明書が必要です。

### Zilt 公式 Release v1.0.1 の署名状態

公式リポジトリには現在**商用署名証明書の secrets が設定されていない**ため、公式配布物は以下の状態です：

- **Windows `setup.exe`**：未署名。初回起動時に SmartScreen の警告が出る場合があります（「詳細情報 → 実行」）。
- **macOS `.dmg` / `.pkg`**：内部の `.app` は ad-hoc 署名されていますが、**Developer ID 署名・公証は未実施**です。Gatekeeper にブロックされた場合は右クリック →「開く」、または「システム設定 → プライバシーとセキュリティ」から許可してください。
- 全ファイルの `SHA256SUMS.txt` と `release-manifest.json` が添付されているため、ダウンロード後のハッシュ検証を推奨します：

```bash
shasum -a 256 -c SHA256SUMS.txt
```

## 3. 自動更新と差分ロールバック

1. **ed25519 署名 + SHA-256 検証**：暗号学的検証を通過するまで適用されません。
2. **バイナリ差分更新**：`bsdiff` 系の差分パッチに対応。Windows / Linux は差分更新とヘルスチェック回滚に対応。macOS は素のバイナリ差分をサポートしますが、**`.app` バンドル全体の更新は全量 staging 方式**です（バンドル署名の都合により部分差分不可）。
3. **ヘルスチェックと自動回滚**：新版の初回起動が正常終了・健全性確認をパスしない場合、自動的に旧バージョンへ戻します。
4. **自動再起動（`auto_restart`）**：macOS では分離されたヘルパープロセスが旧プロセスの終了を待って新バイナリを起動し、失敗時はロールバックします。
5. **GitHub Releases でサーバー不要**：更新フィード（静的 JSON マニフェスト + Release の URL）を GitHub Releases に向けるだけで、Zilt 製アプリの自動更新を**自前サーバーなし・無料**で運用できます。

詳細は [RELEASE_PIPELINE.md](https://github.com/WindChenhy/zilt/blob/main/docs/RELEASE_PIPELINE.md) を参照してください。
