import AppCore
import SwiftUI

/// ⌘E で開くエクスポートシート。対象（表示中/レート/ラベル/キーワード）を選び、
/// 原本（DNG＋XMPサイドカー）または撮って出しJPEGを別フォルダへ書き出す
struct ExportView: View {
    @Bindable var model: AppModel

    private enum ScopeChoice: Hashable {
        case visible, rating, label, keyword
    }

    private enum Format: Hashable {
        case original, jpeg
    }

    @State private var format: Format = .original
    @State private var choice: ScopeChoice = .visible
    @State private var minRating = 3
    @State private var selectedLabel = "Red"
    @State private var selectedKeyword = ""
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

    private var scope: ExportScope {
        switch choice {
        case .visible: .visible
        case .rating: .minRating(minRating)
        case .label: .label(selectedLabel)
        case .keyword: .keyword(selectedKeyword)
        }
    }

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

    private var targetCount: Int {
        switch format {
        case .original: model.exportURLs(for: scope).count
        case .jpeg: model.jpegExportShotCount(for: scope)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("書き出し")
                .font(.headline)

            if let progress = model.exportProgress {
                exportingBody(progress)
            } else {
                settingsBody
            }
        }
        .padding(16)
        .frame(width: 470)
        .onAppear {
            if let first = model.allFolderKeywords.first {
                selectedKeyword = first
            }
        }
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

            scopeSection

            Divider()

            switch format {
            case .original:
                originalOptions
            case .jpeg:
                jpegOptions
            }

            Text(
                format == .jpeg
                    ? "対象: \(targetCount)ショット（DNG＋JPGペアは1枚。同名は上書きせずスキップ）"
                    : "対象: \(targetCount)件（同名ファイルは上書きせずスキップ）"
            )
            .font(.system(size: 12))
            .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button("キャンセル") { model.isExportSheetPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("書き出し先を選んで開始…") { start() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(targetCount == 0)
            }
        }
    }

    private func start() {
        switch format {
        case .original:
            model.runExport(
                scope: scope,
                includeSidecars: includeSidecars,
                verifyChecksum: verifyChecksum)
        case .jpeg:
            model.runJPEGExport(scope: scope, settings: jpegSettings)
        }
    }

    private var scopeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("対象", selection: $choice) {
                Text("表示中のファイル").tag(ScopeChoice.visible)
                Text("レートで絞る").tag(ScopeChoice.rating)
                Text("カラーラベルで絞る").tag(ScopeChoice.label)
                if !model.allFolderKeywords.isEmpty {
                    Text("キーワードで絞る").tag(ScopeChoice.keyword)
                }
            }
            .pickerStyle(.radioGroup)

            switch choice {
            case .visible:
                EmptyView()
            case .rating:
                Picker("レート", selection: $minRating) {
                    ForEach(1 ..< 6) { n in
                        Text("★\(n) 以上").tag(n)
                    }
                }
                .frame(width: 200)
            case .label:
                Picker("ラベル", selection: $selectedLabel) {
                    ForEach(ColorLabel.all, id: \.value) { item in
                        Text("● \(LabelColorStyle.displayName(item.value))").tag(item.value)
                    }
                }
                .frame(width: 200)
            case .keyword:
                Picker("キーワード", selection: $selectedKeyword) {
                    ForEach(model.allFolderKeywords, id: \.self) { keyword in
                        Text("#\(keyword)").tag(keyword)
                    }
                }
                .frame(width: 200)
            }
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
            Text("オフのままなら、カメラが描いた絵だけを書き出します。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }
}
