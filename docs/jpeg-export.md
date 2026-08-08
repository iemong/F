# 撮って出しJPEGの書き出し

## 動機

Fの書き出し（⌘E）は当初、原本（DNG＋XMPサイドカー）を別フォルダへコピーするだけだった。
セレクトを終えた直後に「この10枚を配る」ができず、Lightroomなど別アプリを起動する必要があった。

きっかけは [Filmator](https://note.com/juno_tokyo/n/ndb109f3e60cd)（JUNO氏）の調査。
Filmatorは「RAW現像でフラットな状態から絵を作り直すのではなく、**カメラが描いたJPEGを
最終形として扱う**」という思想のアプリで、Lightroom Classicのカタログを読み取り専用で開き、
ペアのJPEGを取り出して書き出す。

Fにこの思想を持ち込むと相性が良い。**Q3のDNGは SubIFD2 に実質原寸のJPEG（JpgFromRaw）を
持っており、Fはすでにそれを表示に使っている**。つまり抽出コードは既にある。

## 採用したもの / しなかったもの

| Filmatorの要素 | F | 理由 |
|---|---|---|
| カメラJPEGを成果物にする | 採用 | 本機能 |
| 書き出し設定（名前/サイズ/画質/メタデータ） | 採用 | 本機能 |
| 元ファイル・カタログを変更しない | 既に不変条件 | Fは元のDNGに書き込まない |
| Lightroomの操作体系を尊重 | 既に実装済み | レート1-5 / ラベル6-9 / X除外 |
| Lightroom Classicカタログ(.lrcat)の読み取り | 非採用 | Fは F→LR 方向のツール。LRの非公開スキーマに依存する |
| Core Imageによる基本補正 | 非採用 | 非ゴール「RAW現像はしない」に反する |
| 透かし | 非採用 | セレクトの価値と無関係 |
| HEIF対応 | 非採用 | M262/Q3はHEIFを出さない |

## 元データの優先順

`JPEGExportPlanner.resolveSource` が決める。カメラが描いた絵を最優先する。

1. **ペアの `.JPG`** — RAW+JPEG撮影のJPEG。カメラの撮って出しそのもの。
   対象に含まれていなくても、同フォルダに同名JPGがあれば拾う
2. **DNG内の原寸級埋め込みJPEG** — Q3の JpgFromRaw。これもカメラの撮って出し
3. **Fの自前デコード** — M262でペアJPGが無い場合。**カメラの絵ではない**ため
   既定ではスキップし、設定で明示的に許可したときだけ使う

M262は使えるプレビューが MakerNotes の1472×976しか無く、原寸のカメラJPEGは存在しない
（docs/dng-analysis.md）。したがってM262でRAW単独撮影の場合、3以外に選択肢が無い。
「カメラJPEGだけを書き出す」という約束を守るため、既定はスキップにしてある。

## 再エンコードしない経路

カメラJPEGを原寸で出すときは、**画素を1バイトも作り直さない**。
`CGImageDestinationCopyImageSource` でメタデータだけ差し替えてコピーする。

再エンコードが必要になるのは以下の場合だけ（`JPEGExportPlanner.requiresReencode`）。

- 長辺上限で縮小するとき
- 「撮影情報をすべて除く」を選んだとき（Exifを持たない画像として作り直す）
- Fの自前デコードを元データにしたとき

### ImageIO の制約（実測で判明）

`CGImageDestinationCopyImageSource` のオプションには併用できない組み合わせがある。

- `kCGImageDestinationOrientation` は `kCGImageDestinationMetadata` と併用できない
  （`kCGGImageMetadata error 3`）
- `kCGImageDestinationOrientation` は `kCGImageMetadataShouldExcludeGPS` とも併用できない
- いずれのキーも渡さないと `error 2`（どれか1つが必須）で失敗する

したがってOrientationは `kCGImageDestinationOrientation` ではなく、
`CGImageMetadata` 側の `tiff:Orientation` として書く。これなら
`ShouldExcludeGPS` とも `xmp:Rating` とも共存できる。

さらに、`CGImageMetadata` へ書くrational（ExposureTime / FNumber / FocalLength /
ExposureBiasValue）は **Doubleで渡すと値が壊れる**（SS=0、F=1.0になる）。
`"1/100"` `"17/10"` のような文字列で渡す必要がある。
プロパティ辞書（再エンコード経路）ではDoubleのままで正しく書ける。

## Orientation

表示経路はOrientationをテクスチャに焼かずUV割当で正立させるが（MetalImageView.cornerUVs）、
書き出しでは扱いが分かれる。

- 再エンコードなし: 画素はそのまま、`tiff:Orientation` にDNGのOrientationを書く
- 再エンコード: 画素へ回転を焼き込み、Orientationは1にする

焼き込みの変換行列（`uprighted`）は、ImageIO自身の Orientation 適用
（`kCGImageSourceCreateThumbnailWithTransform: true`）と **8方向すべてで全画素一致**を
確認済み。埋め込みJPEG（JpgFromRaw）はExifを持たないためImageIOに任せられず、
自前で焼く必要がある。

## メタデータ

| 元データ | 撮影情報の出どころ |
|---|---|
| ペアJPG | 元ファイルのExif/TIFF/IPTCをそのまま引き継ぐ |
| 埋め込みJPEG | Exifを持たないため、DNGKitが読んだ `CaptureMetadata` から合成する |
| Fの描画 | 同上 |

レートは `xmp:Rating` として書く（Lightroom / Capture Oneが読む）。
再エンコード経路では IPTC StarRating 経由で、ImageIOが `xmp:Rating` へ変換する。
レート埋め込みは「撮影情報をすべて除く」とは独立した設定で、両方を選ぶと
撮影情報の無いJPEGにレートだけが載る。

## 検証

`samples/` の実機DNGで往復検証した（scratchpadにSPMミラーを作り、
`FApp/JPEGDeliverableExporter.swift` をsymlinkして実行）。

- **全21枚**を既定設定で通した結果: Q3 10枚すべて「カメラJPEG/無劣化」、
  M262 11枚すべて「カメラJPEGなしでスキップ」。Q3のクロップ・解像度モード差
  （5920×3952 / 5288×3518 / 4144×2768）はすべて `PreviewKind.fullsize` と判定され、
  取りこぼしは無い
- Q3横位置(L1030505): 埋め込みJPEGのSOS以降の圧縮データが**完全一致**
  → 画素は再エンコードされていない
- Q3縦位置(L1030513, Orientation 6): exiftoolで `Orientation: Rotate 90 CW`、
  `1/100` `F1.7` `ISO 250` `SUMMILUX 1:1.7/28 ASPH.` `Rating 4` を確認
- Q3を長辺2560へ: 横 2560×1703 / 縦 1710×2560（正立焼き込み済み）
- M262(L1007057/L1007062, Orientation 8): 既定ではスキップ。許可すると
  2000×1337 / 1337×2000 で正立
- ペアJPG: DNGだけを対象に渡しても同フォルダのJPGを拾い、原寸なら再エンコードなし
- GPS除去: GPS入りのペアJPGを合成して無劣化経路に通し、exiftoolで
  `[GPS] GPSLatitude/Longitude` と `[XMP-exif] GPSLatitude/Longitude` の
  **両方が消える**ことを確認（ISOとRatingは残る）

## 出力名の衝突

「サブフォルダ構造を維持する」をオフにすると、`100LEICA/L1.DNG` と `101LEICA/L1.DNG`
のように別サブフォルダの同名ショットが同じ出力名になる。選んだ写真を無言で1枚落とさない
ため、`makePlan` が計画内で衝突を検出して `L1.jpg` / `L1_2.jpg` / `L1_3.jpg` と
連番サフィックスを付ける。

出力先に既に存在するファイルは従来どおり上書きせずスキップする（こちらは事前に件数を
警告ダイアログで見せる）。

## 実装の分担

- `AppCore/JPEGExport.swift` — 設定・計画・元データの優先順・寸法計算・命名。
  画素に触らない純粋ロジックだけを置き、単体テストする
- `FApp/JPEGDeliverableExporter.swift` — ImageIO/DecodeKitを使う画素とメタデータの処理
- `FApp/AppModel.swift` — `runJPEGExport`。書き出し先の選択と進捗
- `FApp/ExportView.swift` — 形式の切替とJPEG設定のUI

AppCore は Foundation + XMPKit しか依存しないという境界を保つため、
「埋め込み原寸JPEGを持つか」の事実は呼び出し側（FApp）が渡す形にしてある。
