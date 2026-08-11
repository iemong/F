import AppCore
import SwiftUI

/// ⌘E で開くエクスポートシート。
///
/// 「何を」書き出すかはここでは聞かない。グリッドで選んだもの（選択が無ければ
/// 表示中のもの）が対象で、それはもう画面で答え終わっている。
/// このシートが決めるのは出力の形だけ
struct ExportView: View {
    @Bindable var model: AppModel

    private enum Format: Hashable {
        case original, jpeg
    }

    @State private var format: Format = .original
    @State private var includeSidecars = true
    @State private var verifyChecksum = false

    // JPEG書き出しの設定
    @State private var jpegSize: JPEGExportSizeLimit = .original
    @State private var jpegQuality = 0.9
    @State private var jpegMetadata: JPEGMetadataPolicy = .keepAll
    @State private var jpegNameStyle: JPEGNameStyle = .originalName
    @State private var jpegNamePrefix = ""
    @State private var jpegKeepsFolderStructure = true
    @State private var jpegEmbedsRating = true
    @State private var jpegAllowsAppRendered = false

    private var jpegSettings: JPEGExportSettings {
        JPEGExportSettings(
            allowsAppRendered: jpegAllowsAppRendered,
            size: jpegSize,
            quality: jpegQuality,
            metadata: jpegMetadata,
            embedsRating: jpegEmbedsRating,
            nameStyle: jpegNameStyle,
            namePrefix: jpegNamePrefix,
            keepsFolderStructure: jpegKeepsFolderStructure)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("書き出し")
                    .font(.headline)
                Spacer()
                Text(model.exportTargetDescription)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.cyan)
            }

            if let progress = model.exportProgress {
                exportingBody(progress)
            } else {
                settingsBody
            }
        }
        .padding(16)
        .frame(width: 470)
    }

    private func exportingBody(_ progress: ExportProgress) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressView(
                value: Double(progress.completed),
                total: Double(max(1, progress.total))
            ) {
                Text(
                    format == .jpeg
                        ? "書き出し中… \(progress.completed)/\(progress.total)"
                        : "コピー中… \(progress.completed)/\(progress.total)"
                )
                .font(.system(size: 12, design: .monospaced))
            }
            HStack {
                Spacer()
                Button("中断") { model.cancelExport() }
            }
        }
    }

    private var settingsBody: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("形式", selection: $format) {
                Text("原本（DNG＋XMP）").tag(Format.original)
                Text("JPEG（撮って出し）").tag(Format.jpeg)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch format {
            case .original:
                originalOptions
            case .jpeg:
                jpegOptions
            }

            Text("同名ファイルは上書きせずスキップします。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("キャンセル") { model.isExportSheetPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("書き出し先を選んで開始…") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.exportTargetShotCount == 0)
            }
        }
    }

    private func start() {
        switch format {
        case .original:
            model.runExport(
                includeSidecars: includeSidecars, verifyChecksum: verifyChecksum)
        case .jpeg:
            model.runJPEGExport(settings: jpegSettings)
        }
    }

    private var originalOptions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("XMPサイドカーも一緒にコピー（レート/ラベル/キーワードを引き継ぐ）", isOn: $includeSidecars)
            Toggle("コピー後にSHA-256で検証（低速）", isOn: $verifyChecksum)
        }
    }

    private var jpegOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("カメラが生成したJPEGを優先します（ペアのJPG → DNG内の原寸JPEG）。原寸のままなら再エンコードしません。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("サイズ", selection: $jpegSize) {
                Text("原寸").tag(JPEGExportSizeLimit.original)
                Text("長辺 4096px").tag(JPEGExportSizeLimit.longEdge(4096))
                Text("長辺 2560px").tag(JPEGExportSizeLimit.longEdge(2560))
                Text("長辺 1600px").tag(JPEGExportSizeLimit.longEdge(1600))
            }
            .frame(width: 260)

            HStack(spacing: 8) {
                Text("画質")
                Slider(value: $jpegQuality, in: 0.5 ... 1.0)
                    .frame(width: 180)
                Text(String(format: "%.0f%%", jpegQuality * 100))
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 44, alignment: .trailing)
            }
            Text("画質は再エンコードが必要なとき（縮小・メタデータ全除去・Fの描画）だけ使います。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("名前", selection: $jpegNameStyle) {
                Text("元の名前").tag(JPEGNameStyle.originalName)
                Text("接頭辞＋連番").tag(JPEGNameStyle.prefixSequence)
                Text("接頭辞＋元の名前").tag(JPEGNameStyle.prefixedOriginalName)
            }
            .frame(width: 260)

            if jpegNameStyle != .originalName {
                TextField("接頭辞", text: $jpegNamePrefix)
                    .frame(width: 200)
            }

            Picker("メタデータ", selection: $jpegMetadata) {
                Text("撮影情報をそのまま引き継ぐ").tag(JPEGMetadataPolicy.keepAll)
                Text("位置情報だけ除く").tag(JPEGMetadataPolicy.stripLocation)
                Text("撮影情報をすべて除く（再エンコードされます）").tag(JPEGMetadataPolicy.stripAll)
            }
            .frame(width: 320)

            Toggle("レートを★としてJPEGへ埋め込む", isOn: $jpegEmbedsRating)
            Toggle("サブフォルダ構造を維持する", isOn: $jpegKeepsFolderStructure)
            Toggle("カメラJPEGが無い写真はFの描画で書き出す（M262でペアJPG無し）", isOn: $jpegAllowsAppRendered)
            Text(
                "オフのままなら、カメラが描いた絵だけを書き出します。"
                    + "オンにすると raw をデコードした絵になるため、カメラの絵作り"
                    + "（白黒設定など）は反映されません。件数は完了時に報告します。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }
}
