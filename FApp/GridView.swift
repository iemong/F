import AppKit
import AppCore
import SwiftUI

/// カラーラベルの表示ヘルパー
enum LabelColorStyle {
    static func color(_ label: String) -> Color {
        switch label {
        case "Red": .red
        case "Yellow": .yellow
        case "Green": .green
        case "Blue": .blue
        default: .purple
        }
    }

    static func displayName(_ label: String) -> String {
        switch label {
        case "Red": "赤"
        case "Yellow": "黄"
        case "Green": "緑"
        case "Blue": "青"
        default: label
        }
    }
}

extension View {
    /// Liquid Glass パネル（macOS 26+）。旧OSはマテリアルにフォールバック
    @ViewBuilder
    func glassPanel(cornerRadius: CGFloat = 10) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            self.background(
                .ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius))
        }
    }
}

/// サムネイルグリッド。セルは遅延生成（表示された分だけデコード）
struct GridView: View {
    let model: AppModel

    var body: some View {
        GeometryReader { geometry in
            let columns = max(1, Int(geometry.size.width / max(120, model.gridCellSize)))
            ScrollViewReader { proxy in
                ScrollView {
                    // セルごとに読むと O(n) の計算が枚数分走るので、ループの外で1回だけ求める
                    let currentURL = model.currentURL
                    let cellPixelSize = ThumbnailProvider.pixelSize(
                        forCellSize: model.gridCellSize)
                    LazyVGrid(
                        columns: Array(
                            repeating: GridItem(.flexible(), spacing: 8), count: columns),
                        spacing: 8,
                        pinnedViews: [.sectionHeaders]
                    ) {
                        ForEach(Array(model.gridSections.enumerated()), id: \.offset) {
                            _, section in
                            Section {
                                sectionCells(
                                    section.files,
                                    currentURL: currentURL,
                                    cellPixelSize: cellPixelSize)
                            } header: {
                                if let scene = section.scene {
                                    SceneHeaderView(
                                        scene: scene,
                                        progress: model.sceneProgress(scene),
                                        isComplete: model.isSceneComplete(scene))
                                }
                            }
                        }
                    }
                    .padding(8)
                }
                .onScrollPhaseChange { _, phase in
                    // 解析はここを見て足を止める（AppModel.isScrollingGrid）
                    model.isScrollingGrid = phase != .idle
                }
                .onAppear {
                    // 詳細表示に移ると FApp の switch で GridView ごと破棄されるため、
                    // 戻ってきたときは ScrollView が作り直されて先頭に落ちる。
                    // 選択中の写真まで引き戻す（レイアウト確定後でないと効かない）
                    guard let target = scrollTarget else { return }
                    Task { @MainActor in
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
                .onChange(of: model.currentIndex) { _, _ in
                    guard let target = scrollTarget else { return }
                    proxy.scrollTo(target)
                }
            }
            .onAppear { model.gridColumns = columns }
            .onChange(of: columns) { _, newValue in model.gridColumns = newValue }
            .overlay {
                if model.visibleFiles.isEmpty {
                    Text(
                        model.filter.isActive
                            ? "フィルター条件に合うファイルがありません"
                            : "写真がありません"
                    )
                    .foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                sizeControl
            }
        }
        .background(Color.black)
    }

    /// 1区画ぶんのセル。ForEach の中身は場面で分けても変わらない
    @ViewBuilder
    private func sectionCells(
        _ files: [URL], currentURL: URL?, cellPixelSize: Int
    ) -> some View {
        ForEach(files, id: \.self) { url in
            let stack = model.stack(for: url)
            ThumbnailCell(
                url: url,
                maxPixelSize: cellPixelSize,
                isSelected: url == currentURL || model.gridSelection.contains(url),
                isPrimary: url == currentURL,
                rating: model.ratings[url] ?? 0,
                label: model.labels[url],
                provider: model.thumbnails,
                stackCount: stack?.members.count ?? 0,
                stackExpanded: stack.map {
                    model.expandedStackIDs.contains($0.id)
                } ?? false,
                quality: model.qualityByURL[url],
                qualityRank: model.qualityRank(for: url, in: stack),
                onToggleStack: { model.toggleStack(containing: url) },
                onCompareStack: {
                    if let stack { model.beginComparison(with: stack.members) }
                }
            )
            .id(url)
            .onTapGesture(count: 2) {
                model.selectGridItem(url, command: false, shift: false)
                model.openSelected()
            }
            .onTapGesture {
                let modifiers = NSEvent.modifierFlags
                    .intersection(.deviceIndependentFlagsMask)
                model.selectGridItem(
                    url,
                    command: modifiers.contains(.command),
                    shift: modifiers.contains(.shift))
            }
        }
    }

    /// いま選択している写真に対応するグリッド上のセル。
    /// スタックが畳まれている場合は代表セルへ寄せる
    private var scrollTarget: URL? {
        guard let selected = model.currentURL else { return nil }
        if model.gridVisibleFiles.contains(selected) { return selected }
        return model.stack(for: selected)?.representative
    }

    /// 写真.app風のサムネイルサイズコントロール（右下フローティング）
    private var sizeControl: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.grid.3x3")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Slider(value: sizeBinding, in: 120 ... 400)
                .controlSize(.mini)
                .frame(width: 110)
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassPanel(cornerRadius: 999)
        .padding(12)
        // 直下のショートカットバーと詰まって見えるぶんだけ浮かせる
        .padding(.bottom, model.showShortcutBar ? 14 : 4)
        .help("サムネイルの大きさ (⌘+ / ⌘−)")
    }

    private var sizeBinding: Binding<CGFloat> {
        Binding(get: { model.gridCellSize }, set: { model.gridCellSize = $0 })
    }
}

struct ThumbnailCell: View {
    let url: URL
    /// セル寸法に見合う生成解像度。小さいセルで480pxを作ると面積で4倍の無駄になる
    let maxPixelSize: Int
    let isSelected: Bool
    let isPrimary: Bool
    let rating: Int
    let label: String?
    let provider: ThumbnailProvider
    let stackCount: Int
    let stackExpanded: Bool
    let quality: QualityMetrics?
    let qualityRank: (rank: Int, total: Int)?
    let onToggleStack: () -> Void
    let onCompareStack: () -> Void

    @State private var thumbnail: ThumbImage?

    /// セルの角丸。中身のクリップと選択枠で必ず同じ値を使う
    private static let cornerRadius: CGFloat = 6

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: Self.cornerRadius)
                .fill(Color(white: 0.12))
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let thumbnail {
                        Image(decorative: thumbnail.cgImage, scale: 1)
                            .resizable()
                            .scaledToFit()
                            .rotationEffect(.degrees(thumbnail.rotationDegrees))
                            .padding(4)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius))

            HStack(spacing: 6) {
                if let label {
                    Circle()
                        .fill(LabelColorStyle.color(label))
                        .frame(width: 8, height: 8)
                }
                if rating == -1 {
                    Text("✕")
                        .foregroundStyle(.red)
                } else if rating > 0 {
                    Text(String(repeating: "★", count: rating))
                        .foregroundStyle(.yellow)
                }
                Text(url.lastPathComponent)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .glassPanel(cornerRadius: 5)
            .padding(4)
        }
        .overlay(
            RoundedRectangle(cornerRadius: Self.cornerRadius)
                .stroke(
                    isSelected ? (isPrimary ? Color.accentColor : .cyan) : .clear,
                    lineWidth: isPrimary ? 3 : 2)
        )
        .overlay(alignment: .topTrailing) {
            if stackCount > 1 {
                HStack(spacing: 5) {
                    Button(action: onCompareStack) {
                        Image(systemName: "rectangle.split.2x1")
                    }
                    .help("スタック内の写真をA/B比較")
                    Button(action: onToggleStack) {
                        HStack(spacing: 4) {
                            Image(systemName: "photo.stack")
                            Text("\(stackCount)")
                            Image(systemName: stackExpanded ? "chevron.up" : "chevron.down")
                        }
                    }
                    .help(stackExpanded ? "スタックを折りたたむ" : "スタックを展開")
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .glassPanel(cornerRadius: 7)
                .padding(6)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let quality {
                QualityBadgeView(metrics: quality, rank: qualityRank)
                    .padding(6)
            }
        }
        .task(id: ThumbnailRequest(url: url, maxPixelSize: maxPixelSize)) {
            thumbnail = await provider.image(for: url, maxPixelSize: maxPixelSize)
        }
    }
}

struct QualityBadgeView: View {
    let metrics: QualityMetrics
    let rank: (rank: Int, total: Int)?
    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: warningCount > 0 ? "exclamationmark.triangle.fill" : "gauge")
                Text("\(Int(metrics.overallScore.rounded()))")
                if let rank {
                    Text("#\(rank.rank)/\(rank.total)")
                }
            }
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(warningCount > 0 ? .yellow : .white)
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .glassPanel(cornerRadius: 7)
        }
        .buttonStyle(.plain)
        .help("技術品質の判定根拠を表示")
        .popover(isPresented: $isPresented, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 9) {
                Text("技術品質 \(Int(metrics.overallScore.rounded())) / 100")
                    .font(.headline)
                metricRow("シャープネス", metrics.sharpness, warning: metrics.sharpness < 0.18)
                metricRow("コントラスト", metrics.contrast, warning: metrics.contrast < 0.16)
                metricRow(
                    "白飛び", metrics.highlightClipping,
                    warning: metrics.highlightClipping > 0.02, lowerIsBetter: true)
                metricRow(
                    "黒つぶれ", metrics.shadowClipping,
                    warning: metrics.shadowClipping > 0.04, lowerIsBetter: true)
                if let rank {
                    Divider()
                    Text("スタック内順位 \(rank.rank) / \(rank.total)")
                        .fontWeight(.semibold)
                }
                Text("自動評価ではなく、選別時の技術的な参考値です。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(width: 290)
        }
    }

    private var warningCount: Int {
        (metrics.sharpness < 0.18 ? 1 : 0)
            + (metrics.contrast < 0.16 ? 1 : 0)
            + (metrics.highlightClipping > 0.02 ? 1 : 0)
            + (metrics.shadowClipping > 0.04 ? 1 : 0)
    }

    @ViewBuilder
    private func metricRow(
        _ title: String, _ value: Double, warning: Bool, lowerIsBetter: Bool = false
    ) -> some View {
        HStack {
            Image(systemName: warning ? "exclamationmark.circle.fill" : "checkmark.circle")
                .foregroundStyle(warning ? .yellow : .green)
            Text(title)
            Spacer()
            Text("\(value * 100, specifier: "%.1f")%")
                .monospacedDigit()
        }
        .help(lowerIsBetter ? "値が低いほど良好" : "値が高いほど良好")
    }
}

/// 場面の見出し。F は場所を知らないので、時刻と枚数と状態だけを控えめに出す。
/// 「あと N 枚」ではなく、この区画が終わったかどうかが分かればいい
struct SceneHeaderView: View {
    let scene: PhotoScene
    let progress: (evaluated: Int, total: Int)
    let isComplete: Bool

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d(E)"
        formatter.locale = Locale(identifier: "ja_JP")
        return formatter
    }()

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private var day: String {
        guard let start = scene.startedAt else { return "\(scene.count)枚" }
        return Self.dayFormatter.string(from: start)
    }

    private var timeRange: String {
        guard let start = scene.startedAt else { return "" }
        let from = Self.timeFormatter.string(from: start)
        guard let end = scene.endedAt else { return from }
        return "\(from)–\(Self.timeFormatter.string(from: end))  ·  \(scene.count)枚"
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: isComplete ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 14))
                .foregroundStyle(isComplete ? Color.green : Color.secondary)
            Text(day)
                .font(.system(size: 17, weight: .semibold))
            Text(timeRange)
                .font(.system(size: 14, weight: .regular, design: .monospaced))
                .foregroundStyle(.secondary)
            Text(
                isComplete
                    ? "選び終わった"
                    : "\(progress.evaluated) / \(progress.total)"
            )
            .font(.system(size: 13))
            .foregroundStyle(isComplete ? Color.green.opacity(0.9) : .secondary)
            Spacer()
        }
        .padding(.horizontal, 6)
        // 前の場面との間を空ける。区画の切れ目が見た目でも分かるように
        .padding(.top, 34)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black)
    }
}
