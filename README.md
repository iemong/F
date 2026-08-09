# F

Leica M (Typ 262) / Q3 の DNG に特化した爆速セレクトビューワー（macOS）。

RAW現像はしません。大量の撮影データから「残す1枚」を最速で選び、
結果をXMPサイドカーで Lightroom / Capture One に引き継ぐためのツールです。

![app icon](FApp/Assets.xcassets/AppIcon.appiconset/icon_256.png)

## 特徴

- **キー送り、先読みヒット時のアプリ処理 0.1ms**（テクスチャ先読み+LRUキャッシュ2GB）
- 機種別の最適経路: Q3=埋め込み原寸JPEG抽出 / M262=自前LJ92デコーダ+ハーフサイズ縮約
- LJ92（lossless JPEG）デコーダはlibrawと全画素一致を検証済み
- 100%等倍（フルデモザイクは等倍要求時のみ遅延実行）
- レート/除外/カラーラベル/キーワードを **XMPサイドカー**（Lightroom/C1互換）に書き出し。
  元のDNGには一切書き込まない
- サムネグリッド、フィルター、SDカード自動検出（DCIM再帰検索）
- 任意の近接カット自動スタック（撮影時刻・連番・軽量画像ハッシュ）。
  展開・折りたたみとスタックからのA/B比較に対応
- 任意のバックグラウンド技術品質解析（シャープネス・白飛び・黒つぶれ・
  コントラスト）。指標ごとの根拠とスタック内順位を表示
- **JPGも表示**: DNGのみ / JPGのみ / 両方をツールバーで切替（選択は保存）。
  同名のDNG+JPGペアは同一ショットとしてレート/ラベル/キーワードを共有
- セレクト結果の**書き出し**（⌘E）: 表示中/レート/ラベル/キーワードで絞って
  DNG+XMPを別フォルダへコピー。サブフォルダ構造を維持し、任意でSHA-256検証も可能。
  除外(✕)の一括ゴミ箱移動にも対応
- **撮って出しJPEGの書き出し**（⌘E → 形式「JPEG」）: カメラが描いたJPEGを優先して
  書き出す（ペアのJPG → DNG内の原寸JPEG）。**原寸ならカメラJPEGの画素を再エンコードしない**
  （Orientationとメタデータだけ整えてコピー）。長辺リサイズ・画質・連番・
  位置情報の除去・レートの★埋め込みに対応。詳細は [docs/jpeg-export.md](docs/jpeg-export.md)

## キー操作

| キー | 動作 |
|---|---|
| ⌘O | フォルダ/SDカードを開く |
| ← → ↑ ↓ | 送り / グリッド選択移動 |
| ⌘クリック / ⇧クリック | グリッドで個別選択 / 範囲選択 |
| C | 選択した2枚をA/B比較 |
| A / B | 比較中の勝者を残して次候補へ |
| Enter / Space | グリッドから開く / 等倍トグル |
| Z | 100%ピクセル等倍（ドラッグでパン） |
| G / Esc | グリッド ⇔ 1枚表示 |
| 1-5 / 0 / X | レート / クリア / 除外 |
| 6-9 | カラーラベル（赤/黄/緑/青、LR互換） |
| T | キーワード（任意名タグ）編集 |
| U | 次の未評価へ移動 |
| ⌘Z / ⇧⌘Z | メタデータ変更を取り消す / やり直す |
| I | 撮影情報（SS/F値/ISO/レンズ等）の表示切替 |
| F | フィルムストリップの表示切替 |
| ⌘+ / ⌘− | サムネイルサイズ |
| ⌘E | 書き出し（原本コピー / 撮って出しJPEG） |
| ? | 全ショートカットを表示（? / Escで閉じる） |

画面下部には、現在の表示で使える主要ショートカットが表示されます。
不要な場合は「F → 設定… → 表示」で非表示にできます。

## 動作環境

- macOS 26 (Tahoe) 以降を推奨（Liquid Glass UI。macOS 15はフォールバック表示）
- Apple Silicon

## インストール

[Releases](../../releases) から `F-x.y.z.dmg` をダウンロードして `F.app` を Applications へドラッグするだけ。

Apple公証（notarization）済みなので、ダブルクリックで警告なく起動します。

v0.3.0 以降は**アプリ内自動更新**（Sparkle）対応。新しいリリースが出ると起動時に
通知され、ワンクリックで更新できます（メニュー「F → アップデートを確認…」でも可）。

## 開発

```
# パッケージのテスト
for pkg in DNGKit DecodeKit CacheKit XMPKit AppCore; do
  swift test --package-path Packages/$pkg
done

# アプリのビルド（Xcode 26+）
xcodebuild -project F.xcodeproj -scheme F -configuration Release build
```

アーキテクチャ: `FApp → AppCore → XMPKit`、`FApp → DecodeKit → DNGKit`、
`FApp → CacheKit`（一方向依存）。
詳細は `docs/dng-analysis.md`（DNG実態調査）と `docs/performance.md`（性能計測）を参照。

実機DNGフィクスチャ（`samples/`、git管理外）が無い環境では該当テストは自動スキップされます。
