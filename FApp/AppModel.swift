import AppKit
import AppCore
import CacheKit
import Foundation
import GooglePhotosKit
import Observation
import QuartzCore
import XMPKit
import os

enum ZoomMode: Equatable {
    case fit
    /// 倍率指定。1.0 = 100%ピクセル等倍（1シーンpx = 1デバイスpx）。
    /// トラックパッドのピンチで連続的に変わる
    case scale(CGFloat)

    /// 100%等倍（Z キーの行き先）
    static let actualSize = ZoomMode.scale(1)

    var isFit: Bool { self == .fit }

    var scaleValue: CGFloat? {
        if case .scale(let value) = self { return value }
        return nil
    }

    /// 拡大操作の上下限。下限は fit（画面に収まる倍率）で、それ未満へは縮めない
    static func clamped(_ scale: CGFloat, fitScale: CGFloat) -> ZoomMode {
        let lower = min(fitScale, 1)
        let upper = max(fitScale, 1) * 8
        let value = min(max(scale, lower), upper)
        // fit とほぼ同じ倍率に戻ったら fit に吸着させる（中途半端な状態を残さない）
        return abs(value - fitScale) < fitScale * 0.01 ? .fit : .scale(value)
    }
}

enum ViewMode {
    case grid
    case single
    case comparison
}

/// キャッシュキー: 通常表示(display)と100%等倍用フル解像(full)を区別する
struct FrameKey: Hashable, Sendable {
    let url: URL
    let full: Bool
}

/// SDカード等の外部ボリューム
struct RemovableVolume: Identifiable, Equatable {
    let url: URL
    let name: String
    var id: URL { url }
}

/// カラーラベル（Lightroom互換のxmp:Label値とキー割当 6-9）
enum ColorLabel {
    static let all: [(key: String, value: String)] = [
        ("6", "Red"), ("7", "Yellow"), ("8", "Green"), ("9", "Blue"),
    ]
}

/// 1枚表示で何を見ているか。同じショットを別のソースで見る（J キーで切替）
enum DisplaySource: String, CaseIterable, Sendable {
    /// カメラが描いた絵。ペアの .JPG があればそれ（原寸）、無ければDNG内の埋め込みプレビュー
    case cameraJPEG
    /// F が raw をデコードした絵。カラー・高解像度だがカメラの絵ではない
    case decodedDNG

    var displayName: String {
        switch self {
        case .cameraJPEG: "JPG"
        case .decodedDNG: "DNG"
        }
    }

    var toggled: DisplaySource {
        self == .cameraJPEG ? .decodedDNG : .cameraJPEG
    }
}

@MainActor
@Observable
final class AppModel {
    private(set) var files: [URL] = [] {
        didSet { libraryRevision &+= 1 }
    }
    private(set) var currentIndex = 0
    private(set) var currentFrame: PresentedFrame?
    private(set) var statusText = ""
    private(set) var latencyText = ""
    private(set) var viewMode: ViewMode = .single
    private(set) var zoomMode: ZoomMode = .fit
    /// 比較候補は配列で保持し、将来の4枚比較へ拡張可能にする。
    private(set) var comparisonURLs: [URL] = []
    private(set) var comparisonFrames: [URL: PresentedFrame] = [:]
    /// グリッドで一括操作する選択。フィルター変更時は表示中の要素との共通部分を残す。
    private(set) var gridSelection: Set<URL> = []
    @ObservationIgnored private var gridSelectionAnchor: URL?
    /// グリッドの列数（ビュー側のレイアウトから通知される。上下キー移動に使う）
    var gridColumns = 5
    /// グリッドのセルサイズ（スライダーで変更、UserDefaultsに永続化）
    var gridCellSize: CGFloat = 196 {
        didSet {
            UserDefaults.standard.set(Double(gridCellSize), forKey: "gridCellSize")
        }
    }
    /// 撮影情報パネル（Iキー）の表示状態（UserDefaultsに永続化）
    var showInfoPanel = false {
        didSet {
            UserDefaults.standard.set(showInfoPanel, forKey: "showInfoPanel")
        }
    }
    /// フィルムストリップ（Fキー）の表示状態（UserDefaultsに永続化、既定は表示）
    var showFilmstrip = true {
        didSet {
            UserDefaults.standard.set(showFilmstrip, forKey: "showFilmstrip")
        }
    }
    /// 現在の画面で使える主要ショートカットを示す下部バー（既定は表示）
    var showShortcutBar = true {
        didSet {
            UserDefaults.standard.set(showShortcutBar, forKey: "showShortcutBar")
        }
    }
    /// グリッドをスクロール中か。選別アシストの解析はこの間だけ足を止め、
    /// サムネ生成のスロットとストレージ帯域を表示中のセルに明け渡す
    /// （優先度を下げるだけでは、遅いSDカードのI/O帯域までは譲れないため）。
    /// 表示には影響しないので観測対象から外す
    @ObservationIgnored var isScrollingGrid = false
    /// レート・除外・カラーラベル変更後に次の写真へ進む（既定は無効）
    var autoAdvanceAfterRating = false {
        didSet {
            UserDefaults.standard.set(autoAdvanceAfterRating, forKey: "autoAdvanceAfterRating")
        }
    }
    /// 撮影時刻・連番・軽量画像ハッシュによる近接カットの自動スタック（既定は無効）
    var autoStackNearbyShots = false {
        didSet {
            UserDefaults.standard.set(autoStackNearbyShots, forKey: "autoStackNearbyShots")
            scheduleStackAnalysis()
        }
    }
    /// 既存サムネイルを利用する軽量な技術品質解析（既定は無効）
    var analyzeTechnicalQuality = false {
        didSet {
            UserDefaults.standard.set(analyzeTechnicalQuality, forKey: "analyzeTechnicalQuality")
            scheduleQualityAnalysis()
        }
    }
    /// 1枚表示で見ているソース（UserDefaultsに永続化）。
    /// 既定はカメラが描いた絵 — 速く、グリッドと同じ絵で、切り替わりが起きない
    private(set) var displaySource: DisplaySource = .cameraJPEG {
        didSet {
            UserDefaults.standard.set(displaySource.rawValue, forKey: "displaySource")
        }
    }
    /// 表示にカメラが描いた絵を使うか。displaySource から導出する
    var prefersCameraRendering: Bool { displaySource == .cameraJPEG }

    /// 1枚表示のソースを切り替える（J）。デコード結果の意味が変わるのでフレームを作り直す
    func toggleDisplaySource() {
        guard viewMode != .grid else {
            statusText = "ソースの切替は1枚表示で行えます"
            return
        }
        displaySource = displaySource.toggled
        statusText =
            displaySource == .cameraJPEG
            ? "カメラが描いた絵（JPG）" : "Fのデコード（DNG）"
        rebuildFramesForRenderingChange()
    }

    /// ステータスバーに出す「今どちらの絵を見ているか」
    var displaySourceText: String {
        guard viewMode == .single, currentFrame != nil else { return "" }
        return displaySource.displayName
    }
    private(set) var currentFolder: URL?
    /// マウント中のSDカード等（NSWorkspaceの通知で更新）
    private(set) var removableVolumes: [RemovableVolume] = []
    /// フォルダごとの選別進捗（積み残し）。起動画面で「どれが残っているか」に答える
    private(set) var folderProgress: [FolderProgress] = []
    /// 選び終わった瞬間に出す内訳。nil = 出していない
    private(set) var selectionCompletion: SelectionCompletion?
    /// 完了を知らせ済みのフォルダ（同じ完了で何度も出さない）
    @ObservationIgnored private var announcedCompletionFolder: URL?
    /// 直近の書き出し先。「手放す」の最後の一歩をFinderへ渡すために持つ
    private(set) var lastExportDestination: URL?
    /// 現在のフォルダの表紙と撮影日時（起動画面の見せ方と並び順に使う）
    @ObservationIgnored private var folderCoverPath: String?
    @ObservationIgnored private var folderNewestShotAt: Date?

    /// 撮影の場面。520枚の山は1つの巨大な仕事だが、「あと9場面」なら1つずつ終えられる。
    /// 完了は評価から導出するので、境界が変わっても状態を失わない
    private(set) var scenes: [PhotoScene] = []
    /// URL → その写真が属する場面の添字
    @ObservationIgnored private var sceneIndexByURL: [URL: Int] = [:]

    /// 表示中の写真が属する場面
    var currentScene: PhotoScene? {
        guard let url = currentURL, let index = sceneIndexByURL[url],
            scenes.indices.contains(index)
        else { return nil }
        return scenes[index]
    }

    /// 見終わった写真。★を付けた＝見た、場面を終えた＝その場面は全部見た。
    /// 選ばなかったことを除外(✕)として書かないのがB案の要点で、
    /// ✕ は「捨てたい」という明示の意思表示のまま残す
    private(set) var reviewedURLs: Set<URL> = []
    @ObservationIgnored private let reviewedStore = ReviewedStore()

    func isReviewed(_ url: URL) -> Bool {
        (ratings[url] ?? 0) != 0 || reviewedURLs.contains(url)
    }

    /// 場面の進捗。完了は「全ショットを見終わった」で導出する
    func sceneProgress(_ scene: PhotoScene) -> (evaluated: Int, total: Int) {
        let reviewed = scene.members.count { isReviewed($0) }
        return (reviewed, scene.members.count)
    }

    func isSceneComplete(_ scene: PhotoScene) -> Bool {
        let progress = sceneProgress(scene)
        return progress.total > 0 && progress.evaluated >= progress.total
    }

    /// 1枚表示で画面に出した写真は「見終わった」。
    ///
    /// 当初は「この場面を終える」(E) を用意したが、キーの仕事が
    /// 「進捗の数字を合わせること」だけで、写真に対しては何もしていなかった。
    /// 見たという事実から拾えば宣言は要らない。
    ///
    /// キー送りのたびに進捗計算（O(n)）とファイル書き込みをすると
    /// 0.1ms のホットパスが壊れるので、記録は束ねて後から流す
    private func markDisplayedAsReviewed(_ url: URL) {
        guard !reviewedURLs.contains(url) else { return }
        reviewedURLs.insert(url)
        pendingReviewed.append(url)
        scheduleReviewedFlush()
    }

    @ObservationIgnored private var pendingReviewed: [URL] = []
    @ObservationIgnored private var reviewedFlushTask: Task<Void, Never>?

    private func scheduleReviewedFlush() {
        reviewedFlushTask?.cancel()
        reviewedFlushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            self?.flushReviewed()
        }
    }

    /// 溜めた「見終わった」を書き出し、進捗を数え直す。
    /// フォルダを離れるときは待たずに呼ぶ
    private func flushReviewed() {
        reviewedFlushTask?.cancel()
        reviewedFlushTask = nil
        let pending = pendingReviewed
        pendingReviewed = []
        guard !pending.isEmpty else { return }
        let store = reviewedStore
        Task.detached(priority: .utility) { await store.markReviewed(pending) }
        updateFolderProgress(announcesCompletion: false)
    }

    /// まだ選び終わっていない場面の数。「あと N 場面」の分母
    var remainingSceneCount: Int {
        scenes.count { !isSceneComplete($0) }
    }

    private func rebuildScenes() {
        let shots = typedFiles
        let candidates = shots.map { url in
            SceneCandidate(url: url, capturedAt: captureDates[url])
        }
        scenes = SceneSplitter.split(candidates)
        var index: [URL: Int] = [:]
        for (position, scene) in scenes.enumerated() {
            for member in scene.members { index[member] = position }
        }
        sceneIndexByURL = index
    }

    /// 撮影時刻。カメラが撮影時刻をファイルの更新日時に入れるので EXIF を開かずに済む
    @ObservationIgnored private var captureDates: [URL: Date] = [:]

    /// 前後の場面へ移動する（[ / ]）
    func moveToScene(offset: Int) {
        guard !scenes.isEmpty else { return }
        let current = currentURL.flatMap { sceneIndexByURL[$0] } ?? 0
        let target = current + offset
        guard scenes.indices.contains(target) else {
            statusText = offset > 0 ? "最後の場面です" : "最初の場面です"
            return
        }
        focus(on: scenes[target].cover)
        statusText = ""
    }

    /// 場面を選び終わった直後に、次の未完了の場面の先頭へ送る。
    /// パネルは出さない（1回の撮影で何度も起きるので邪魔になる）
    private func advanceToNextIncompleteScene(after scene: PhotoScene) {
        guard let position = scenes.firstIndex(where: { $0.id == scene.id }) else { return }
        let next = scenes[(position + 1)...].first { !isSceneComplete($0) }
            ?? scenes.first { !isSceneComplete($0) }
        guard let next, next.id != scene.id else { return }
        let target = next.members.first { (ratings[$0] ?? 0) == 0 } ?? next.cover
        focus(on: target)
    }

    /// 起動画面に出す積み残し（棚上げ済みを除く）
    var activeFolderProgress: [FolderProgress] {
        FolderProgressStore.active(folderProgress)
    }
    /// 棚上げしたフォルダ
    var archivedFolderProgress: [FolderProgress] {
        FolderProgressStore.archived(folderProgress)
    }

    /// 古い山を削除せず棚上げする / 戻す。写真にもXMPにも触れない
    func setFolderArchived(_ archived: Bool, path: String) {
        folderProgress = FolderProgressStore.setArchived(
            archived, forPath: path, in: folderProgress, at: Date())
        saveFolderProgress()
    }

    /// 残っているフォルダを先にした一覧
    var orderedFolderProgress: [FolderProgress] {
        FolderProgressStore.ordered(folderProgress)
    }
    /// 積み残しの総ショット数
    var remainingShotsTotal: Int {
        FolderProgressStore.remainingTotal(folderProgress)
    }
    /// 既存メニュー用。積み残しの並びから取り出す
    var recentFolders: [URL] { orderedFolderProgress.map(\.url) }

    var windowTitle: String {
        currentFolder?.lastPathComponent ?? "F"
    }
    /// URL → レート（1-5、-1=除外。0/未登録=なし）。XMPサイドカーと同期
    private(set) var ratings: [URL: Int] = [:] {
        didSet { libraryRevision &+= 1 }
    }
    /// URL → カラーラベル（"Red"等）。XMPサイドカーと同期
    private(set) var labels: [URL: String] = [:] {
        didSet { libraryRevision &+= 1 }
    }
    /// URL → キーワード（任意名タグ、dc:subject）。XMPサイドカーと同期
    private(set) var keywords: [URL: [String]] = [:] {
        didSet { libraryRevision &+= 1 }
    }
    private(set) var filter = FilterState() {
        didSet { libraryRevision &+= 1 }
    }

    /// 表示対象（visibleFiles）に影響する変更のたびに増える。
    /// 観測可能な保存プロパティにしてあるので、これを読むだけで
    /// files / ratings / labels / keywords / filter への依存登録になる
    private(set) var libraryRevision: UInt64 = 0
    /// visibleFiles は O(n)。グリッドはセルごとに currentURL を読むため、
    /// 素通しだと 600セル × O(n) になって矢印キーが目に見えて詰まる
    @ObservationIgnored private var cachedVisibleFiles: (revision: UInt64, files: [URL])?

    /// キーワード編集シート（Tキー）
    var isEditingKeywords = false
    var keywordDraft = ""

    /// エクスポートシート（⌘E）
    var isExportSheetPresented = false
    /// nil = エクスポート実行中でない
    private(set) var exportProgress: ExportProgress?
    @ObservationIgnored private var exportTask: Task<Void, Never>?

    /// 除外(✕)のゴミ箱移動の確認ダイアログ
    var isConfirmingTrash = false

    /// Google フォトへのアップロード（ファイルメニュー）。対象は書き出しと同じ
    var isGooglePhotosSheetPresented = false
    let googlePhotos = GooglePhotosUploadController()

    /// XMPのread-modify-writeを直列化し、キー連打時の更新逆転を防ぐ
    @ObservationIgnored private let xmpWriter = XMPWriteCoordinator()
    @ObservationIgnored private var xmpWriteRevision: UInt64 = 0
    @ObservationIgnored private var metadataHistory = MetadataHistory()
    private(set) var canUndoMetadata = false
    private(set) var canRedoMetadata = false
    private(set) var photoStacks: [PhotoStack] = []
    private(set) var expandedStackIDs: Set<URL> = []
    @ObservationIgnored private let selectionAssistCache = SelectionAssistCache()
    @ObservationIgnored private var stackAnalysisTask: Task<Void, Never>?
    @ObservationIgnored private var stackAnalysisGeneration = 0
    private(set) var qualityByURL: [URL: QualityMetrics] = [:]
    @ObservationIgnored private var qualityAnalysisTask: Task<Void, Never>?
    @ObservationIgnored private var qualityAnalysisGeneration = 0

    /// 1ショット1件の全リスト（同名のDNG+JPGペアはDNGを代表に1件）。
    /// 「全n件」表示やエクスポート対象の基底
    var typedFiles: [URL] {
        LibrarySelection.shotFiles(files)
    }

    /// フィルター適用後の表示・送り対象。グリッドとナビゲーションはこちらを使う。
    /// 1回の再描画で何十回も読まれるので revision 単位でキャッシュする
    var visibleFiles: [URL] {
        let revision = libraryRevision // 依存登録はこの1行で足りる
        if let cached = cachedVisibleFiles, cached.revision == revision {
            return cached.files
        }
        let computed = LibrarySelection.visibleFiles(
            files,
            filter: filter,
            ratings: ratings,
            labels: labels,
            keywords: keywords)
        cachedVisibleFiles = (revision, computed)
        return computed
    }

    /// グリッド専用の表示対象。折りたたみ中は各スタックの代表写真だけを返す。
    var gridVisibleFiles: [URL] {
        let visible = visibleFiles
        guard autoStackNearbyShots, !photoStacks.isEmpty else { return visible }
        return PhotoStackAnalyzer.gridFiles(
            visibleFiles: visible, stacks: photoStacks,
            expandedStackIDs: expandedStackIDs)
    }

    /// グリッドを場面ごとに区切って返す。場面が無ければ1区画にまとめる
    var gridSections: [(scene: PhotoScene?, files: [URL])] {
        let visible = gridVisibleFiles
        guard !scenes.isEmpty else { return [(nil, visible)] }
        let visibleSet = Set(visible)
        var sections: [(scene: PhotoScene?, files: [URL])] = []
        for scene in scenes {
            let members = scene.members.filter { visibleSet.contains($0) }
            if !members.isEmpty { sections.append((scene, members)) }
        }
        // どの場面にも属さない写真（時刻が無い等）は最後にまとめる
        let claimed = Set(sections.flatMap(\.files))
        let rest = visible.filter { !claimed.contains($0) }
        if !rest.isEmpty { sections.append((nil, rest)) }
        return sections
    }

    func stack(for url: URL) -> PhotoStack? {
        let base = url.deletingPathExtension()
        return photoStacks.first { stack in
            stack.members.contains { $0.deletingPathExtension() == base }
        }
    }

    func toggleStack(containing url: URL) {
        guard let stack = stack(for: url) else { return }
        if !expandedStackIDs.insert(stack.id).inserted {
            expandedStackIDs.remove(stack.id)
        }
    }

    func qualityRank(for url: URL, in stack: PhotoStack?) -> (rank: Int, total: Int)? {
        guard autoStackNearbyShots, analyzeTechnicalQuality, let stack else { return nil }
        let scored = stack.members.compactMap { member in
            qualityByURL[member].map { (member, $0.overallScore) }
        }.sorted { $0.1 > $1.1 }
        guard scored.count == stack.members.count,
            let index = scored.firstIndex(where: { $0.0 == url })
        else { return nil }
        return (index + 1, scored.count)
    }

    var positionText: String {
        let visible = visibleFiles
        guard !visible.isEmpty || filter.isActive else { return "" }
        let base = visible.isEmpty ? "0/0" : "\(currentIndex + 1)/\(visible.count)"
        return filter.isActive ? base + " (全\(typedFiles.count))" : base
    }

    var selectionProgressText: String {
        // 場面に分かれているなら枚数ではなく場面数で言う。
        // 「残り351枚」より「あと15場面」の方が終わりが見える
        if !scenes.isEmpty {
            let remaining = remainingSceneCount
            return remaining == 0 ? "全部選び終わった" : "あと \(remaining) 場面"
        }
        let progress = LibrarySelection.selectionProgress(files, ratings: ratings)
        guard progress.total > 0 else { return "" }
        return "選別済み \(progress.evaluated) / \(progress.total)"
    }

    var fileNameText: String {
        currentFrame?.frame.fileName ?? ""
    }

    var ratingText: String {
        guard let url = currentURL, let rating = ratings[url], rating != 0 else { return "" }
        return rating == -1 ? "✕ 除外" : String(repeating: "★", count: rating)
    }

    var zoomText: String {
        guard viewMode == .single, let scale = zoomMode.scaleValue else { return "" }
        let percent = Int((scale * 100).rounded())
        guard let frame = currentFrame?.frame else { return "\(percent)%" }
        // 手持ちの画素を超えて拡大している間は、より良いものを取りに行っている
        let magnified = scale > frame.nativeScale + 0.001
        return magnified && !frame.isFullResolution
            ? "\(percent)%(展開中…)" : "\(percent)%"
    }

    var currentURL: URL? {
        let visible = visibleFiles
        return visible.indices.contains(currentIndex) ? visible[currentIndex] : nil
    }

    var currentLabel: String? {
        currentURL.flatMap { labels[$0] }
    }

    var currentKeywords: [String] {
        currentURL.flatMap { keywords[$0] } ?? []
    }

    /// フォルダ内の全キーワード（フィルターメニューと編集サジェスト用）
    var allFolderKeywords: [String] {
        var counts: [String: Int] = [:]
        for list in keywords.values {
            for keyword in list { counts[keyword, default: 0] += 1 }
        }
        return counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
    }

    // MARK: - キーワード編集（Tキー）

    func beginKeywordEditing() {
        guard let url = metadataTargetURLs.first else { return }
        let targets = metadataTargetURLs
        let common = targets.dropFirst().reduce(Set(keywords[url] ?? [])) { result, target in
            result.intersection(keywords[target] ?? [])
        }
        keywordDraft = (targets.count == 1 ? (keywords[url] ?? []) : Array(common).sorted())
            .joined(separator: ", ")
        isEditingKeywords = true
    }

    func commitKeywordEditing() {
        defer { isEditingKeywords = false }
        let targets = metadataShotTargets
        guard let url = targets.first?.imageURL else { return }
        var seen = Set<String>()
        let parsed = keywordDraft
            .split(whereSeparator: { $0 == "," || $0 == "、" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        let edits = targets.compactMap { target -> MetadataEdit? in
            let before = keywords[target.imageURL] ?? []
            guard parsed != before else { return nil }
            return MetadataEdit(
                imageURL: target.imageURL, memberURLs: target.memberURLs,
                before: .keywords(before), after: .keywords(parsed))
        }
        applyNewMetadataTransaction(edits, focusURL: url)
    }

    func cancelKeywordEditing() {
        isEditingKeywords = false
    }

    /// フィルター変更。選択中のファイルが残っていれば選択を維持する
    func setFilter(_ newFilter: FilterState) {
        guard newFilter != filter else { return }
        let selected = currentURL
        filter = newFilter
        gridSelection.formIntersection(visibleFiles)
        reselect(previous: selected)
    }

    /// 現在の他フィルターは維持し、評価状態だけを「未評価」にして次候補へ移る。
    /// 末尾からは先頭へ循環する。
    func moveToNextUnrated() {
        let previousURL = currentURL
        var candidateFilter = filter
        candidateFilter.evaluation = .unrated
        let candidates = LibrarySelection.visibleFiles(
            files, filter: candidateFilter, ratings: ratings,
            labels: labels, keywords: keywords)
        guard !candidates.isEmpty else {
            statusText = "未評価の写真はありません"
            return
        }

        let typed = typedFiles
        let previousTypedIndex = previousURL.flatMap { typed.firstIndex(of: $0) } ?? -1
        let destination = candidates.first {
            (typed.firstIndex(of: $0) ?? -1) > previousTypedIndex
        } ?? candidates[0]
        filter = candidateFilter
        currentIndex = candidates.firstIndex(of: destination) ?? 0
        statusText = ""
        if viewMode == .single { loadCurrent() }
    }

    /// 表示対象リストが変わった後（フィルター/種別切替）の選択位置の整合
    private func reselect(previous selected: URL?) {
        let visible = visibleFiles
        currentIndex = LibrarySelection.reselectedIndex(
            previous: selected, currentIndex: currentIndex, visibleFiles: visible)
        if viewMode == .single {
            if visible.isEmpty {
                viewMode = .grid
            } else if visible[currentIndex] != selected {
                loadCurrent()
            }
        }
    }

    /// グリッドのサムネイル供給（LRU 320MB）
    @ObservationIgnored let thumbnails = ThumbnailProvider()

    /// 撮影情報パネルの供給（Iキー、URLキーでキャッシュ）
    @ObservationIgnored let captureInfoProvider = CaptureInfoProvider()

    /// テクスチャキャッシュ（上限2GB、コスト=テクスチャバイト数）。
    /// 通常表示とフル解像（等倍用）を FrameKey で区別して同居させる
    @ObservationIgnored private let cache = LRUByteCache<FrameKey, TextureFrame>(
        byteLimit: 2 * 1024 * 1024 * 1024
    ) { $0.byteCost }

    /// 近傍フレームの MainActor 側ミラー。
    /// キー送りのヒット時に actor ホップを挟まず同一ランループで表示を確定させ、
    /// vsync 1フレーム分のレイテンシに抑えるために持つ（実体は cache と共有）
    @ObservationIgnored private var hotFrames: [URL: TextureFrame] = [:]

    /// 表示中の MetalLayerView への直結参照。SwiftUI の更新サイクル
    /// （+1フレーム）を待たずに同一ランループで描画するための高速経路
    @ObservationIgnored private weak var renderView: MetalLayerView?
    @ObservationIgnored private weak var comparisonLeftView: MetalLayerView?
    @ObservationIgnored private weak var comparisonRightView: MetalLayerView?

    func registerRenderView(_ view: MetalLayerView) {
        renderView = view
    }

    func registerComparisonView(_ view: MetalLayerView, slot: Int) {
        if slot == 0 { comparisonLeftView = view } else { comparisonRightView = view }
    }

    func synchronizeComparisonPan(_ offset: CGPoint) {
        guard viewMode == .comparison else { return }
        comparisonLeftView?.setPanOffset(offset)
        comparisonRightView?.setPanOffset(offset)
    }

    /// 直近のキー送り方向（+1/-1）。先読み窓をこの向きに寄せる
    @ObservationIgnored private var lastNavigationDirection = 1
    @ObservationIgnored private var generation = 0
    /// 速報（埋め込みプレビュー）を表示した世代。本デコード完了時の差し替え判定に使う
    @ObservationIgnored private var provisionalGeneration = -1
    /// 本フレームを表示済みの世代。遅れて届いた速報が本フレームを上書きしないためのガード
    @ObservationIgnored private var realFrameGeneration = -1
    @ObservationIgnored private var navigationStart: ContinuousClock.Instant?
    /// presentedTime との差分計算用（CACurrentMediaTime 基準）
    @ObservationIgnored private var navigationStartMedia: CFTimeInterval = 0
    /// アプリ側処理（キー→描画コマンドcommit完了）の所要ms。
    /// glass時間との差はOSコンポジタ+vsync由来でアプリでは制御できない
    @ObservationIgnored private var lastWorkMS: Double = 0
    @ObservationIgnored private var lastDecodeDuration: Duration = .zero
    @ObservationIgnored private let signposter = OSSignposter(
        subsystem: "F.App", category: "navigation")
    @ObservationIgnored private var navigateState: OSSignpostIntervalState?

    private enum AutotestPhase {
        case forward, backward
    }
    @ObservationIgnored private var isAutotest = false
    @ObservationIgnored private var autotestPhase: AutotestPhase = .forward
    @ObservationIgnored private var pass1Latencies: [Double] = []
    @ObservationIgnored private var pass2Latencies: [Double] = []

    /// @State の初期値式は nonisolated コンテキストで評価されるため
    nonisolated init() {}

    /// 起動引数の処理（開発・検証用）:
    /// --folder <path>  起動時にそのフォルダを開く（NSOpenPanel省略）
    /// --autotest       全ファイルを往復自動送り（往路=先読み込み、復路=全ヒット）して
    ///                  レイテンシを標準出力へ、完了後に終了
    func bootstrap() {
        refreshRemovableVolumes()
        observeVolumeChanges()
        loadFolderProgress()
        let savedCellSize = UserDefaults.standard.double(forKey: "gridCellSize")
        if savedCellSize >= 120 { gridCellSize = savedCellSize }
        showInfoPanel = UserDefaults.standard.bool(forKey: "showInfoPanel")
        if UserDefaults.standard.object(forKey: "showFilmstrip") != nil {
            showFilmstrip = UserDefaults.standard.bool(forKey: "showFilmstrip")
        }
        if UserDefaults.standard.object(forKey: "showShortcutBar") != nil {
            showShortcutBar = UserDefaults.standard.bool(forKey: "showShortcutBar")
        }
        if UserDefaults.standard.object(forKey: "autoAdvanceAfterRating") != nil {
            autoAdvanceAfterRating = UserDefaults.standard.bool(
                forKey: "autoAdvanceAfterRating")
        }
        if UserDefaults.standard.object(forKey: "autoStackNearbyShots") != nil {
            autoStackNearbyShots = UserDefaults.standard.bool(forKey: "autoStackNearbyShots")
        }
        if UserDefaults.standard.object(forKey: "analyzeTechnicalQuality") != nil {
            analyzeTechnicalQuality = UserDefaults.standard.bool(
                forKey: "analyzeTechnicalQuality")
        }
        if let saved = UserDefaults.standard.string(forKey: "displaySource"),
            let source = DisplaySource(rawValue: saved)
        {
            displaySource = source
        }

        let arguments = CommandLine.arguments
        isAutotest = arguments.contains("--autotest")
        if isAutotest {
            // パイプ先でも進捗が流れるように行バッファへ（既定はフルバッファで
            // ハング時に停止地点が見えない）
            setlinebuf(stdout)
        }
        if let flagIndex = arguments.firstIndex(of: "--folder"),
            arguments.indices.contains(flagIndex + 1)
        {
            loadFolder(URL(fileURLWithPath: arguments[flagIndex + 1], isDirectory: true))
        }
    }

    func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "DNGファイルのあるフォルダを選択"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadFolder(url)
    }

    /// 最近使ったフォルダ・ボリュームメニューからの遷移
    func openFolder(at url: URL) {
        loadFolder(url)
    }

    /// SDカード等のボリュームを開く。DCIM があればそちらを起点にする
    func openVolume(_ volume: RemovableVolume) {
        let dcim = volume.url.appendingPathComponent("DCIM", isDirectory: true)
        let target =
            FileManager.default.fileExists(atPath: dcim.path) ? dcim : volume.url
        loadFolder(target)
    }

    private func loadFolder(_ url: URL) {
        flushReviewed() // 溜めた「見終わった」を捨てずに残す
        currentFolder = url
        files = []
        currentIndex = 0
        currentFrame = nil
        latencyText = ""
        ratings = [:]
        labels = [:]
        keywords = [:]
        filter = FilterState()
        photoStacks = []
        expandedStackIDs = []
        stackAnalysisTask?.cancel()
        qualityByURL = [:]
        qualityAnalysisTask?.cancel()
        metadataHistory.removeAll()
        updateHistoryAvailability()
        zoomMode = .fit
        selectionCompletion = nil
        announcedCompletionFolder = nil
        folderCoverPath = nil
        folderNewestShotAt = nil
        captureDates = [:]
        scenes = []
        sceneIndexByURL = [:]
        reviewedURLs = []
        pendingReviewed = []
        statusText = "読み込み中…"

        // SDカードは DCIM/100LEICA/ のようにサブフォルダに入るため再帰で探す。
        // 大きいツリーやUSB越しでも固まらないよう列挙はバックグラウンド
        Task.detached(priority: .userInitiated) { [weak self] in
            let found = ImageDiscovery.findImages(in: url)
            // 起動画面に出す表紙と、並び順に使う撮影日時。
            // カメラは撮影時刻をファイルの更新日時に入れるので EXIF を開かずに済む。
            // 列挙と同じバックグラウンドで求めてMainActorを塞がない
            let shots = LibrarySelection.shotFiles(found)
            var dates: [URL: Date] = [:]
            dates.reserveCapacity(shots.count)
            for shot in shots {
                if let date = try? shot.resourceValues(
                    forKeys: [.contentModificationDateKey]).contentModificationDate
                {
                    dates[shot] = date
                }
            }
            await self?.applyFolderContents(
                found, for: url,
                coverPath: shots.first?.path, newestShotAt: dates.values.max(),
                captureDates: dates)
        }
    }

    private func applyFolderContents(
        _ found: [URL], for url: URL, coverPath: String?, newestShotAt: Date?,
        captureDates dates: [URL: Date]
    ) {
        folderCoverPath = coverPath
        folderNewestShotAt = newestShotAt
        captureDates = dates
        guard currentFolder == url else { return } // 列挙中に別フォルダへ移動した
        files = found
        statusText = files.isEmpty ? "DNG/JPGが見つかりません" : ""
        if !files.isEmpty {
            updateFolderProgress(announcesCompletion: false)
            // 仕様: フォルダを開く → サムネグリッド（autotestは1枚表示で計測）
            if isAutotest {
                viewMode = .single
                loadCurrent()
            } else {
                viewMode = .grid
            }
            rebuildScenes()
            restoreReviewed(for: url)
            restoreRatings(for: files)
            scheduleStackAnalysis()
            scheduleQualityAnalysis()
        }
    }

    // MARK: - ボリューム / 最近使ったフォルダ

    private func refreshRemovableVolumes() {
        let keys: [URLResourceKey] = [
            .volumeNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey,
        ]
        let urls =
            FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        removableVolumes = urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            let external =
                (values.volumeIsRemovable ?? false)
                || (values.volumeIsEjectable ?? false)
                || !(values.volumeIsInternal ?? true)
            guard external else { return nil }
            return RemovableVolume(url: url, name: values.volumeName ?? url.lastPathComponent)
        }
    }

    private func observeVolumeChanges() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshRemovableVolumes() }
            }
        }
    }

    private static let folderProgressKey = "folderProgress"
    /// 旧形式（パスの配列のみ）。移行のためだけに読む
    private static let recentFoldersKey = "recentFolders"

    private func loadFolderProgress() {
        let defaults = UserDefaults.standard
        let stored: [FolderProgress] =
            if let data = defaults.data(forKey: Self.folderProgressKey) {
                FolderProgressStore.decode(data)
            } else {
                FolderProgressStore.migrated(
                    fromPaths: defaults.stringArray(forKey: Self.recentFoldersKey) ?? [],
                    at: Date())
            }
        // カードを抜いた等で消えたフォルダは積み残しから外す
        folderProgress = FolderProgressStore.pruned(stored) {
            FileManager.default.fileExists(atPath: $0.path)
        }
        saveFolderProgress()
    }

    private func saveFolderProgress() {
        guard let data = FolderProgressStore.encode(folderProgress) else { return }
        UserDefaults.standard.set(data, forKey: Self.folderProgressKey)
    }

    /// 現在のフォルダの進捗を積み残し一覧へ反映する。
    /// announcesCompletion は「ユーザーの操作で選び終わったか」。
    /// XMPからの復元で既に完了していた場合は記録だけして黙る（開くたびに祝わない）
    private func updateFolderProgress(announcesCompletion: Bool) {
        guard let folder = currentFolder else { return }
        // 「見終わった」を評価済みと同じ扱いで数える。
        // 場面を終えた写真は★が無くても、もう見終わっている
        var effective = ratings
        for url in reviewedURLs where (effective[url] ?? 0) == 0 {
            effective[url] = Int.min // 0以外なら何でもよい（評価済みとして数えるため）
        }
        let progress = LibrarySelection.selectionProgress(files, ratings: effective)
        folderProgress = FolderProgressStore.upserted(
            FolderProgress(
                url: folder, progress: progress, lastOpened: Date(),
                coverPath: folderCoverPath, newestShotAt: folderNewestShotAt),
            into: folderProgress)
        saveFolderProgress()

        switch CompletionAnnouncer.decide(
            progress: progress,
            alreadyAnnounced: announcedCompletionFolder == folder,
            isUserAction: announcesCompletion)
        {
        case .announce:
            announcedCompletionFolder = folder
            selectionCompletion = LibrarySelection.completion(
                files, ratings: ratings,
                folderName: folder.lastPathComponent)
        case .markSilently:
            announcedCompletionFolder = folder
        case .reset:
            announcedCompletionFolder = nil
            selectionCompletion = nil
        case .none:
            break
        }
    }

    /// 完了パネルの数字から、その写真たちへ移動する。
    /// アプリが「次はこれをしましょう」と指示するのではなく、対象へ戻すだけにする
    func showShots(_ evaluation: EvaluationFilter) {
        var next = FilterState()
        next.evaluation = evaluation
        setFilter(next)
        viewMode = .grid
        selectionCompletion = nil
    }

    func dismissSelectionCompletion() {
        selectionCompletion = nil
    }

    /// 書き出し先をFinderで開く。写真そのものは外へ送らず、引き渡しで止める
    func revealLastExportDestination() {
        guard let url = lastExportDestination else { return }
        NSWorkspace.shared.open(url)
    }

    /// 表示に使う絵の設定が変わったので、保持中のフレームを作り直す
    private func rebuildFramesForRenderingChange() {
        // 今表示しているフレームは消さない。消すと差し替えが届くまでの数msだけ
        // 「写真が無い」状態になり、空画面がちらつく。
        // テクスチャは currentFrame が保持しているのでキャッシュを空にしても安全
        hotFrames.removeAll()
        let cache = cache
        Task { [weak self] in
            await cache.removeAll()
            self?.reloadAfterRenderingChange()
        }
    }

    private func reloadAfterRenderingChange() {
        guard !files.isEmpty, viewMode != .grid else { return }
        // 差し替えなので、前のフレームを消さずに読み直す
        loadCurrent()
    }

    /// 既存XMPサイドカーからレートとラベルを復元する
    /// 「見終わった」の記録を読み戻す
    private func restoreReviewed(for folder: URL) {
        let store = reviewedStore
        Task { [weak self] in
            let restored = await store.reviewedURLs(under: folder)
            guard let self, self.currentFolder == folder else { return }
            self.reviewedURLs.formUnion(restored)
            self.updateFolderProgress(announcesCompletion: false)
        }
    }

    private func restoreRatings(for urls: [URL]) {
        Task.detached(priority: .utility) { [weak self] in
            var restoredRatings: [URL: Int] = [:]
            var restoredLabels: [URL: String] = [:]
            var restoredKeywords: [URL: [String]] = [:]
            for url in urls {
                if let rating = XMPSidecar.readRating(forImageAt: url), rating != 0 {
                    restoredRatings[url] = rating
                }
                if let label = XMPSidecar.readLabel(forImageAt: url) {
                    restoredLabels[url] = label
                }
                let kws = XMPSidecar.readKeywords(forImageAt: url)
                if !kws.isEmpty { restoredKeywords[url] = kws }
            }
            guard !restoredRatings.isEmpty || !restoredLabels.isEmpty || !restoredKeywords.isEmpty
            else { return }
            await self?.applyRestoredMetadata(
                ratings: restoredRatings, labels: restoredLabels,
                keywords: restoredKeywords, expecting: urls)
        }
    }

    private func applyRestoredMetadata(
        ratings restoredRatings: [URL: Int],
        labels restoredLabels: [URL: String],
        keywords restoredKeywords: [URL: [String]],
        expecting urls: [URL]
    ) {
        guard files == urls else { return } // 復元中に別フォルダへ移動していたら破棄
        ratings.merge(restoredRatings) { current, _ in current } // セッション中の変更を優先
        labels.merge(restoredLabels) { current, _ in current }
        keywords.merge(restoredKeywords) { current, _ in current }
        // 既に選び終わっていたフォルダを開き直しただけなので、完了は記録するが知らせない
        updateFolderProgress(announcesCompletion: false)
    }

    // MARK: - 近接カットの自動スタック

    private func scheduleStackAnalysis() {
        stackAnalysisGeneration += 1
        let requestedGeneration = stackAnalysisGeneration
        stackAnalysisTask?.cancel()
        guard autoStackNearbyShots, !files.isEmpty else {
            photoStacks = []
            expandedStackIDs = []
            return
        }

        var seen = Set<URL>()
        let urls = typedFiles.filter { seen.insert($0.deletingPathExtension()).inserted }
        let provider = captureInfoProvider
        let thumbnails = thumbnails
        let assistCache = selectionAssistCache
        // 全件を舐める背景処理なので、スクロール中のサムネ生成に譲るよう優先度を落とす
        stackAnalysisTask = Task(priority: .background) { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            var candidates: [StackCandidate] = []
            var updates: [URL: AssistCacheEntry] = [:]
            for url in urls {
                await Self.waitWhileScrolling(self)
                guard !Task.isCancelled, let fingerprint = FileFingerprint.read(from: url)
                else { return }
                let cached = await assistCache.entry(for: url, fingerprint: fingerprint)
                let entry: AssistCacheEntry
                if let cached {
                    entry = cached
                } else {
                    let info = await provider.info(for: url)
                    let thumbnail = await thumbnails.analysisImage(for: url)
                    entry = AssistCacheEntry(
                        fingerprint: fingerprint,
                        capturedAt: ExifDateParser.parse(info?.capture.dateTimeOriginal)?
                            .timeIntervalSince1970,
                        sequenceNumber: PhotoStackAnalyzer.sequenceNumber(in: url),
                        perceptualHash: thumbnail.flatMap {
                            ThumbnailAnalysis.perceptualHash(of: $0.cgImage)
                        },
                        quality: nil)
                    updates[url] = entry
                }
                candidates.append(
                    StackCandidate(
                        url: url,
                        capturedAt: entry.capturedAt.map(Date.init(timeIntervalSince1970:)),
                        sequenceNumber: entry.sequenceNumber,
                        perceptualHash: entry.perceptualHash))
            }
            await assistCache.update(updates)
            guard !Task.isCancelled else { return }
            let stacks = PhotoStackAnalyzer.makeStacks(candidates: candidates)
            self?.applyPhotoStacks(stacks, generation: requestedGeneration)
        }
    }

    /// グリッドがスクロールしている間は解析を進めない。
    /// 表示中のセルのサムネ生成とストレージ帯域を奪わないための足止め
    nonisolated private static func waitWhileScrolling(_ model: AppModel?) async {
        while await model?.isScrollingGrid == true, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(120))
        }
    }

    private func applyPhotoStacks(_ stacks: [PhotoStack], generation: Int) {
        guard generation == stackAnalysisGeneration, autoStackNearbyShots else { return }
        photoStacks = stacks
        expandedStackIDs.formIntersection(stacks.map(\.id))
    }

    // MARK: - 技術品質解析

    private func scheduleQualityAnalysis(after delay: Duration = .milliseconds(700)) {
        qualityAnalysisGeneration += 1
        let requestedGeneration = qualityAnalysisGeneration
        qualityAnalysisTask?.cancel()
        guard analyzeTechnicalQuality, !files.isEmpty else {
            qualityByURL = [:]
            return
        }

        let urls = typedFiles
        let provider = captureInfoProvider
        let thumbnails = thumbnails
        let assistCache = selectionAssistCache
        qualityAnalysisTask = Task(priority: .background) { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            var updates: [URL: AssistCacheEntry] = [:]
            for url in urls {
                await Self.waitWhileScrolling(self)
                guard !Task.isCancelled, let fingerprint = FileFingerprint.read(from: url)
                else { return }
                let cached = await assistCache.entry(for: url, fingerprint: fingerprint)
                if let metrics = cached?.quality {
                    self?.applyQualityMetrics(
                        metrics, for: url, generation: requestedGeneration)
                    continue
                }

                guard let thumbnail = await thumbnails.analysisImage(for: url) else { continue }
                let metrics = await Task.detached(priority: .background) {
                    ThumbnailAnalysis.qualityMetrics(of: thumbnail.cgImage)
                }.value
                guard !Task.isCancelled, let metrics else { return }
                let info = await provider.info(for: url)
                let entry = AssistCacheEntry(
                    fingerprint: fingerprint,
                    capturedAt: cached?.capturedAt
                        ?? ExifDateParser.parse(info?.capture.dateTimeOriginal)?
                            .timeIntervalSince1970,
                    sequenceNumber: cached?.sequenceNumber
                        ?? PhotoStackAnalyzer.sequenceNumber(in: url),
                    perceptualHash: cached?.perceptualHash
                        ?? ThumbnailAnalysis.perceptualHash(of: thumbnail.cgImage),
                    quality: metrics)
                updates[url] = entry
                self?.applyQualityMetrics(
                    metrics, for: url, generation: requestedGeneration)
            }
            await assistCache.update(updates)
        }
    }

    private func applyQualityMetrics(
        _ metrics: QualityMetrics, for url: URL, generation: Int
    ) {
        guard generation == qualityAnalysisGeneration, analyzeTechnicalQuality,
            files.contains(url)
        else { return }
        qualityByURL[url] = metrics
    }

    private func pauseQualityAnalysisForInteraction() {
        guard analyzeTechnicalQuality else { return }
        qualityAnalysisTask?.cancel()
        scheduleQualityAnalysis(after: .milliseconds(900))
    }

    func navigate(_ delta: Int) {
        pauseQualityAnalysisForInteraction()
        if viewMode == .comparison {
            navigateComparisonCandidate(delta)
            return
        }
        let visible = visibleFiles
        guard !visible.isEmpty else { return }
        let newIndex = min(max(currentIndex + delta, 0), visible.count - 1)
        guard newIndex != currentIndex else { return }
        lastNavigationDirection = newIndex > currentIndex ? 1 : -1
        currentIndex = newIndex

        // グリッド中は選択移動のみ（重いロードはしない）
        guard viewMode == .single else { return }

        // ホットミラーにあれば同一ランループで表示確定（先読みヒットの高速経路）
        let url = visible[currentIndex]
        markDisplayedAsReviewed(url)
        if let hot = hotFrames[url] {
            generation += 1
            navigationStart = ContinuousClock.now
            navigationStartMedia = CACurrentMediaTime()
            navigateState = signposter.beginInterval("navigate")
            lastDecodeDuration = hot.decodeDuration
            let presented = PresentedFrame(generation: generation, frame: hot, url: url)
            currentFrame = presented
            statusText = ""
            // SwiftUIの次回更新を待たず、このランループで直接描画（次のvsyncでpresent）
            renderView?.show(presented)
            lastWorkMS = (CACurrentMediaTime() - navigationStartMedia) * 1000
            let cache = cache
            Task { [weak self] in
                // LRUの使用時刻とヒット統計を更新（実体は既にキャッシュ内）
                _ = try? await cache.value(for: FrameKey(url: url, full: false)) { hot }
                await self?.schedulePrefetch()
            }
            if !zoomMode.isFit {
                ensureFullResolution()
            }
            return
        }
        loadCurrent()
    }

    private func navigateComparisonCandidate(_ delta: Int) {
        guard comparisonURLs.count >= 2 else { return }
        let visible = visibleFiles
        guard let current = visible.firstIndex(of: comparisonURLs[1]) else { return }
        var candidate = min(max(current + delta, 0), visible.count - 1)
        if visible[candidate] == comparisonURLs[0] {
            candidate = min(max(candidate + delta, 0), visible.count - 1)
        }
        guard visible[candidate] != comparisonURLs[1], visible[candidate] != comparisonURLs[0]
        else { return }
        let winner = comparisonURLs[0]
        comparisonURLs = [winner, visible[candidate]]
        comparisonFrames = comparisonFrames.filter { $0.key == winner }
        loadComparisonFrames(fullResolution: !zoomMode.isFit)
    }

    /// フィルムストリップ等からの任意位置ジャンプ。
    /// 隣接位置ならホットミラーの高速経路がそのまま効く
    func jumpTo(_ index: Int) {
        guard visibleFiles.indices.contains(index) else { return }
        navigate(index - currentIndex)
    }

    /// 表示用デコードの目標長辺（px）。最大解像度スクリーンの長辺基準で、
    /// これを超える全画素デコードはfit表示に寄与しない（等倍はfull経路が担う）。
    /// FrameKey にはターゲットを含めないため、スクリーン構成の変更直後は
    /// 旧ターゲットのキャッシュが残り得るが、LRUで自然に入れ替わる
    private var displayTargetPixels: Int {
        let side =
            NSScreen.screens
            .map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }
            .max() ?? 2560
        return Int(side)
    }

    /// グリッド: 上下キーで1行分移動
    func moveSelectionVertically(_ rows: Int) {
        let grid = gridVisibleFiles
        guard viewMode == .grid, !grid.isEmpty else { return }
        let selectedGridIndex = currentURL.flatMap { grid.firstIndex(of: $0) } ?? 0
        let newIndex = min(max(selectedGridIndex + rows * gridColumns, 0), grid.count - 1)
        if let visibleIndex = visibleFiles.firstIndex(of: grid[newIndex]) {
            currentIndex = visibleIndex
        }
    }

    func select(_ index: Int) {
        guard visibleFiles.indices.contains(index) else { return }
        gridSelection.removeAll(keepingCapacity: true)
        currentIndex = index
        gridSelectionAnchor = visibleFiles[index]
    }

    func selectGridItem(_ url: URL, command: Bool, shift: Bool) {
        let grid = gridVisibleFiles
        guard let index = grid.firstIndex(of: url),
            let visibleIndex = visibleFiles.firstIndex(of: url)
        else { return }
        if shift, let anchor = gridSelectionAnchor,
            let anchorIndex = grid.firstIndex(of: anchor)
        {
            let range = min(anchorIndex, index) ... max(anchorIndex, index)
            gridSelection.formUnion(range.map { grid[$0] })
        } else if command {
            if gridSelection.isEmpty, let selected = currentURL, selected != url {
                gridSelection.insert(selected)
            }
            if !gridSelection.insert(url).inserted { gridSelection.remove(url) }
            gridSelectionAnchor = url
        } else {
            gridSelection.removeAll(keepingCapacity: true)
            gridSelectionAnchor = url
        }
        currentIndex = visibleIndex
    }

    /// グリッドから1枚表示へ
    func openSelected() {
        guard !visibleFiles.isEmpty else { return }
        viewMode = .single
        gridSelection.removeAll(keepingCapacity: true)
        loadCurrent()
    }

    /// 1枚表示・比較表示からグリッドへ
    func showGrid() {
        guard viewMode != .grid else { return }
        viewMode = .grid
        zoomMode = .fit
        comparisonURLs = []
        comparisonFrames = [:]
    }

    /// Z / Space: fit ⇔ 100%等倍
    func toggleZoom() {
        guard viewMode != .grid else { return }
        applyZoom(zoomMode.isFit ? .actualSize : .fit)
    }

    /// トラックパッドのピンチなど、ビュー側で決まった倍率を受ける。
    /// ビューは既に自前で描画済みなので、ここではモデル状態と後続処理だけ揃える
    func setZoomFromGesture(_ mode: ZoomMode) {
        guard viewMode != .grid, zoomMode != mode else { return }
        zoomMode = mode
        if viewMode == .comparison {
            comparisonLeftView?.setZoomMode(mode)
            comparisonRightView?.setZoomMode(mode)
            if !mode.isFit { loadComparisonFrames(fullResolution: true) }
        }
        if viewMode == .single, !mode.isFit { ensureFullResolution() }
    }

    private func applyZoom(_ mode: ZoomMode) {
        zoomMode = mode
        if viewMode == .comparison {
            comparisonLeftView?.setZoomMode(mode)
            comparisonRightView?.setZoomMode(mode)
            if !mode.isFit { loadComparisonFrames(fullResolution: true) }
        } else {
            renderView?.setZoomMode(mode)
        }
        if viewMode == .single, !mode.isFit {
            ensureFullResolution()
        }
    }

    func beginComparison() {
        let selected = visibleFiles.filter { gridSelection.contains($0) }
        let candidates: [URL]
        if selected.count >= 2 {
            candidates = Array(selected.prefix(2))
        } else if visibleFiles.indices.contains(currentIndex),
            visibleFiles.indices.contains(currentIndex + 1)
        {
            candidates = [visibleFiles[currentIndex], visibleFiles[currentIndex + 1]]
        } else {
            statusText = "比較する写真を2枚選択してください"
            return
        }
        beginComparison(with: candidates)
    }

    func beginComparison(with urls: [URL]) {
        let candidates = Array(urls.prefix(2))
        guard candidates.count == 2 else {
            statusText = "比較する写真を2枚選択してください"
            return
        }
        comparisonURLs = candidates
        comparisonFrames = [:]
        zoomMode = .fit
        viewMode = .comparison
        gridSelection.removeAll(keepingCapacity: true)
        loadComparisonFrames(fullResolution: false)
    }

    /// A/Bの勝者を残し、表示順で次の候補との比較へ進む。
    func chooseComparisonWinner(slot: Int) {
        guard comparisonURLs.indices.contains(slot) else { return }
        let winner = comparisonURLs[slot]
        let visible = visibleFiles
        let furthestIndex = comparisonURLs.compactMap { visible.firstIndex(of: $0) }.max() ?? -1
        guard visible.indices.contains(furthestIndex + 1) else {
            statusText = "最後の候補です（勝者: \(winner.lastPathComponent)）"
            return
        }
        comparisonURLs = [winner, visible[furthestIndex + 1]]
        comparisonFrames = comparisonFrames.filter { $0.key == winner }
        statusText = ""
        loadComparisonFrames(fullResolution: !zoomMode.isFit)
    }

    private func loadComparisonFrames(fullResolution: Bool) {
        let requestedURLs = comparisonURLs
        let targetPixels = displayTargetPixels
        let cameraRendering = prefersCameraRendering
        let cache = cache
        for url in requestedURLs where comparisonFrames[url] == nil
            || (fullResolution && comparisonFrames[url]?.frame.isFullResolution != true)
        {
            Task { [weak self] in
                guard
                    let frame = try? await cache.value(
                        for: FrameKey(url: url, full: fullResolution),
                        loader: {
                            let cpu = try fullResolution
                                ? ImagePipeline.loadFullResolutionFrame(
                                    from: url, prefersCameraRendering: cameraRendering)
                                : ImagePipeline.loadDisplayFrame(
                                    from: url, displayTarget: targetPixels,
                                    prefersCameraRendering: cameraRendering)
                            return try TextureFactory.makeFrame(from: cpu)
                        })
                else { return }
                self?.installComparisonFrame(frame, for: url, expecting: requestedURLs)
            }
        }
    }

    private func installComparisonFrame(
        _ frame: TextureFrame, for url: URL, expecting urls: [URL]
    ) {
        guard viewMode == .comparison, comparisonURLs == urls else { return }
        generation += 1
        comparisonFrames[url] = PresentedFrame(generation: generation, frame: frame, url: url)
    }

    /// 表示中フレームがフル解像でなければ（M262のハーフサイズ）、
    /// フルデモザイクを遅延実行して差し替える
    /// 手持ちの画素を超えて拡大しているときだけ、フル解像度を取りに行く。
    /// カメラの絵のようにこれ以上の画素が存在しないソースでは発火しない
    private func ensureFullResolution() {
        guard let url = currentURL,
            let presented = currentFrame, !presented.frame.isFullResolution,
            let scale = zoomMode.scaleValue,
            scale > presented.frame.nativeScale + 0.001
        else { return }
        let requested = generation
        let cache = cache
        let cameraRendering = prefersCameraRendering
        Task { [weak self] in
            guard
                let frame = try? await cache.value(for: FrameKey(url: url, full: true), loader: {
                    try Task.checkCancellation()
                    let cpu = try ImagePipeline.loadFullResolutionFrame(
                        from: url, prefersCameraRendering: cameraRendering)
                    return try TextureFactory.makeFrame(from: cpu)
                })
            else { return }
            self?.swapToFullResolution(frame, requested: requested)
        }
    }

    private func swapToFullResolution(_ frame: TextureFrame, requested: Int) {
        // 差し替え前にユーザーが移動/ズーム解除していたら破棄
        guard requested == generation, !zoomMode.isFit, let url = currentURL else { return }
        generation += 1
        let presented = PresentedFrame(generation: generation, frame: frame, url: url)
        currentFrame = presented
        renderView?.show(presented)
    }

    /// レート/ラベルキーの処理。
    /// "1"-"5"=レート / "0"=クリア / "x"=除外トグル / "6"-"9"=カラーラベルトグル
    /// 「残す」で書き込む星の数。
    ///
    /// 選別でやりたいのは「これは残す」という一次判断なのに、5段階は
    /// 「3か4か」という二次判断を1枚ごとに強制していた。基準は写真を見ても
    /// 決まらず、セッション中にずれる。そこで入力は二値にし、
    /// 出力（Lightroomへ渡す値）だけ5段階のまま保つ。
    ///
    /// ★3 なのは LR 側に上方向の余地を残すため（現像しながら 4/5 へ上げられる）
    static let keepRating = 3

    func handleRatingKey(_ characters: String) {
        let key = characters.lowercased()
        switch key {
        case "p":
            // 「残す」。X と同じく二値の行為なのでトグルにする
            applyRating(Self.keepRating)
        case "1", "2", "3", "4", "5":
            applyRating(Int(characters)!)
        case "0":
            applyRating(0)
        case "x":
            applyRating(-1)
        case "6", "7", "8", "9":
            if let label = ColorLabel.all.first(where: { $0.key == key })?.value {
                applyLabel(label)
            }
        default:
            break
        }
    }

    /// 同basename（=同一ショットのDNG+JPGペア）の全URL。
    /// サイドカーは basename.xmp をペアで共有するため、レート等のメモリ状態も
    /// ペアでまとめて更新する（片方だけ更新すると再起動後の復元結果とズレる）
    private func pairURLs(of url: URL) -> [URL] {
        LibrarySelection.pairedURLs(of: url, in: files)
    }

    private var metadataTargetURLs: [URL] {
        if viewMode == .grid, !gridSelection.isEmpty {
            return visibleFiles.filter { gridSelection.contains($0) }
        }
        return currentURL.map { [$0] } ?? []
    }

    private var metadataShotTargets: [(imageURL: URL, memberURLs: [URL])] {
        var seen = Set<URL>()
        return metadataTargetURLs.compactMap { url in
            let base = url.deletingPathExtension()
            guard seen.insert(base).inserted else { return nil }
            return (url, pairURLs(of: url))
        }
    }

    /// カラーラベルを適用（同じ色を再指定でトグル解除）してサイドカーへ書き込み
    private func applyLabel(_ label: String) {
        let targets = metadataShotTargets
        guard let url = targets.first?.imageURL else { return }
        let advanceDestination = targets.count == 1 ? nextURLForAutoAdvance() : nil
        let clear = targets.allSatisfy { labels[$0.imageURL] == label }
        let new: String? = clear ? nil : label
        let edits = targets.compactMap { target -> MetadataEdit? in
            let before = labels[target.imageURL]
            guard before != new else { return nil }
            return MetadataEdit(
                imageURL: target.imageURL, memberURLs: target.memberURLs,
                before: .label(before), after: .label(new))
        }
        applyNewMetadataTransaction(edits, focusURL: url)
        if targets.count == 1 { autoAdvance(from: url, to: advanceDestination) }
    }

    /// レートを適用してXMPサイドカーへ非同期書き込み。除外(-1)は再指定でトグル解除
    private func applyRating(_ rating: Int) {
        let targets = metadataShotTargets
        guard let url = targets.first?.imageURL else { return }
        let advanceDestination = targets.count == 1 ? nextURLForAutoAdvance() : nil
        // 二値の行為（残す / 捨てる）は、同じ値が既に付いていれば解除する。
        // 値の指定（1-5）はセットのまま
        let isToggle = rating == -1 || rating == Self.keepRating
        let clearsExisting = isToggle && targets.allSatisfy {
            (ratings[$0.imageURL] ?? 0) == rating
        }
        let new = clearsExisting ? 0 : rating
        let edits = targets.compactMap { target -> MetadataEdit? in
            let before = ratings[target.imageURL] ?? 0
            guard before != new else { return nil }
            return MetadataEdit(
                imageURL: target.imageURL, memberURLs: target.memberURLs,
                before: .rating(before), after: .rating(new))
        }
        guard !edits.isEmpty else { return }
        applyNewMetadataTransaction(edits, focusURL: url)
        if targets.count == 1 { autoAdvance(from: url, to: advanceDestination) }
    }

    private func nextURLForAutoAdvance() -> URL? {
        let visible = visibleFiles
        guard visible.indices.contains(currentIndex + 1) else { return nil }
        return visible[currentIndex + 1]
    }

    private func autoAdvance(from source: URL, to destination: URL?) {
        guard autoAdvanceAfterRating else { return }
        guard let destination else {
            // 最後の写真では現在位置を維持する。変更でフィルター対象外になった場合も戻す。
            focus(on: source)
            return
        }
        let visible = visibleFiles
        if let index = visible.firstIndex(of: destination) {
            currentIndex = index
            if viewMode == .single { loadCurrent() }
        } else {
            focus(on: destination)
        }
    }

    private func nextXMPWriteRevision() -> UInt64 {
        xmpWriteRevision &+= 1
        return xmpWriteRevision
    }

    private func finishXMPWrite(revision: UInt64) {
        guard revision == xmpWriteRevision, statusText.hasPrefix("XMP書き込み失敗") else {
            return
        }
        statusText = ""
    }

    private func reportXMPError(_ error: any Error, for url: URL, revision: UInt64) {
        guard revision == xmpWriteRevision else { return }
        statusText = "XMP書き込み失敗 (\(url.lastPathComponent)): \(error)"
    }

    // MARK: - メタデータ Undo / Redo

    private func applyNewMetadataTransaction(_ edits: [MetadataEdit], focusURL: URL) {
        guard !edits.isEmpty else { return }
        for edit in edits {
            applyMetadataValue(edit.after, to: edit.memberURLs)
            writeMetadataValue(edit.after, for: edit.imageURL)
        }
        metadataHistory.record(MetadataTransaction(edits: edits, focusURL: focusURL))
        updateHistoryAvailability()
    }

    private func updateHistoryAvailability() {
        canUndoMetadata = metadataHistory.canUndo
        canRedoMetadata = metadataHistory.canRedo
    }

    func undoMetadata() {
        guard let transaction = metadataHistory.takeUndo() else { return }
        applyMetadataTransaction(transaction, useAfter: false)
        updateHistoryAvailability()
    }

    func redoMetadata() {
        guard let transaction = metadataHistory.takeRedo() else { return }
        applyMetadataTransaction(transaction, useAfter: true)
        updateHistoryAvailability()
    }

    private func applyMetadataTransaction(
        _ transaction: MetadataTransaction, useAfter: Bool
    ) {
        for edit in transaction.edits {
            let value = useAfter ? edit.after : edit.before
            applyMetadataValue(value, to: edit.memberURLs)
            writeMetadataValue(value, for: edit.imageURL)
        }
        let sceneBefore = currentScene
        if let focusURL = transaction.focusURL { focus(on: focusURL) }
        // ユーザーの操作で選び終わったなら、その瞬間を知らせる
        updateFolderProgress(announcesCompletion: true)
        // 場面を選び終わったら次の未完了の場面へ。小さな完結を積み重ねる
        if useAfter, let sceneBefore, isSceneComplete(sceneBefore) {
            advanceToNextIncompleteScene(after: sceneBefore)
        }
        // ★を付けた＝見た。記録に残して、次に開いたときも終わったままにする
        if useAfter {
            let rated = transaction.edits.flatMap(\.memberURLs)
                .filter { (ratings[$0] ?? 0) != 0 }
            if !rated.isEmpty {
                let store = reviewedStore
                Task.detached(priority: .utility) { await store.markReviewed(rated) }
            }
        }
    }

    private func applyMetadataValue(_ value: MetadataValue, to urls: [URL]) {
        switch value {
        case .rating(let rating):
            for url in urls { ratings[url] = rating }
        case .label(let label):
            for url in urls {
                if let label { labels[url] = label } else { labels.removeValue(forKey: url) }
            }
        case .keywords(let updated):
            for url in urls {
                if updated.isEmpty {
                    keywords.removeValue(forKey: url)
                } else {
                    keywords[url] = updated
                }
            }
        }
    }

    private func writeMetadataValue(_ value: MetadataValue, for url: URL) {
        let revision = nextXMPWriteRevision()
        let writer = xmpWriter
        Task(priority: .utility) { [weak self] in
            do {
                let applied: Bool
                switch value {
                case .rating(let rating):
                    applied = try await writer.writeRating(
                        rating, forImageAt: url, revision: revision,
                        createSidecarIfMissing: rating != 0)
                case .label(let label):
                    applied = try await writer.writeLabel(
                        label, forImageAt: url, revision: revision)
                case .keywords(let updated):
                    applied = try await writer.writeKeywords(
                        updated, forImageAt: url, revision: revision)
                }
                if applied { self?.finishXMPWrite(revision: revision) }
            } catch {
                self?.reportXMPError(error, for: url, revision: revision)
            }
        }
    }

    private func focus(on url: URL) {
        if !visibleFiles.contains(url) {
            var updated = filter
            updated.evaluation = .all
            filter = updated
        }
        if !visibleFiles.contains(url) {
            filter = FilterState()
        }
        let visible = visibleFiles
        guard let index = visible.firstIndex(of: url) ?? visible.firstIndex(where: {
            $0.deletingPathExtension() == url.deletingPathExtension()
        }) else { return }
        currentIndex = index
        if viewMode == .single { loadCurrent() }
    }

    // MARK: - エクスポート（⌘E）

    /// 書き出す対象。レート付けと同じく「選ばれているもの」を対象にする。
    /// 選択が無ければ表示中のすべて（＝フィルターの結果）。
    /// レート・ラベル・キーワードでの絞り込みはフィルター側の仕事で、ここでは聞かない
    var exportTargetURLs: [URL] {
        if !gridSelection.isEmpty {
            let selected = visibleFiles.filter { gridSelection.contains($0) }
            if !selected.isEmpty { return selected }
        }
        return visibleFiles
    }

    /// 何が書き出されるのかを、押す前に言い切るための説明
    var exportTargetDescription: String {
        let shots = exportTargetShotCount
        if !gridSelection.isEmpty, exportTargetURLs.count != visibleFiles.count {
            return "選択中の \(shots) ショット"
        }
        return filter.isActive ? "表示中の \(shots) ショット" : "\(shots) ショット"
    }

    /// DNG＋JPGペアは1ショットとして数える
    var exportTargetShotCount: Int {
        Set(
            exportTargetURLs.map {
                $0.standardizedFileURL.deletingPathExtension().path
            }
        ).count
    }

    // MARK: - Google フォトへのアップロード

    func beginGooglePhotosUpload() {
        guard !files.isEmpty, exportProgress == nil else { return }
        isGooglePhotosSheetPresented = true
    }

    /// 書き出しと同じ対象ショットから、選んだ種類（DNG/JPG）の原本を集める
    func googlePhotosUploadItems(kinds: Set<UploadFileKind>) -> [UploadItem] {
        UploadPlanner.makeItems(targets: exportTargetURLs, library: files, kinds: kinds)
    }

    func runGooglePhotosUpload() {
        let items = googlePhotosUploadItems(kinds: googlePhotos.kinds)
        googlePhotos.upload(items) { [weak self] summary in
            self?.statusText = summary
        }
    }

    func beginExport() {
        guard !files.isEmpty, exportProgress == nil else { return }
        isExportSheetPresented = true
    }

    /// 書き出し先を選ばせてコピーを開始。同名ファイルは上書きせずスキップ
    func runExport(includeSidecars: Bool, verifyChecksum: Bool) {
        guard exportProgress == nil else { return }
        let sources = exportTargetURLs
        guard !sources.isEmpty, let sourceRoot = currentFolder else { return }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "書き出す"
        panel.message = "書き出し先フォルダを選択"
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        let plan = Exporter.makePlan(
            sources: sources,
            sourceRoot: sourceRoot,
            destination: destination,
            includeSidecars: includeSidecars)
        guard confirmExportConflicts(plan) else { return }
        lastExportDestination = destination

        exportProgress = ExportProgress(
            completed: 0, total: plan.items.count + plan.sidecars.count)
        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            var result = ExportResult()
            var completed = 0
            var copiedImageSources = Set<URL>()
            for (index, item) in plan.items.enumerated() {
                if Task.isCancelled { break }
                let outcome = Exporter.copyImage(
                    item, verifyChecksum: verifyChecksum)
                result.recordImage(outcome)
                if outcome == .copied { copiedImageSources.insert(item.sourceImage) }
                completed = index + 1
                await self?.updateExportProgress(completed: completed)
            }
            if !Task.isCancelled {
                for sidecar in plan.sidecars {
                    if Task.isCancelled { break }
                    let shouldCopy = sidecar.relatedImageSources.contains {
                        copiedImageSources.contains($0)
                    }
                    let outcome = shouldCopy
                        ? Exporter.copySidecar(
                            sidecar, verifyChecksum: verifyChecksum)
                        : .notAttempted
                    result.recordSidecar(outcome)
                    completed += 1
                    await self?.updateExportProgress(completed: completed)
                }
            }
            await self?.finishExport(result, cancelled: Task.isCancelled)
        }
    }

    /// 撮って出しJPEGの書き出し。カメラが描いたJPEG（ペアJPG → DNG内の原寸埋め込みJPEG）を
    /// 優先し、原寸ならバイト列を再エンコードせずに書き出す
    func runJPEGExport(settings: JPEGExportSettings) {
        guard exportProgress == nil else { return }
        let sources = exportTargetURLs
        guard !sources.isEmpty, let sourceRoot = currentFolder else { return }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "書き出す"
        panel.message = "JPEGの書き出し先フォルダを選択"
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        let plan = JPEGExportPlanner.makePlan(
            sources: sources,
            sourceRoot: sourceRoot,
            destination: destination,
            settings: settings)
        guard confirmJPEGExportConflicts(plan) else { return }
        lastExportDestination = destination

        // レート埋め込み用。detached タスクへ値型で渡す。
        // キーは元ファイル（出力先はフラット化時に重複しうるので使わない）
        let ratingByShot = Dictionary(
            plan.items.map { ($0.representativeSource, ratings[$0.representativeSource] ?? 0) },
            uniquingKeysWith: { first, _ in first })

        exportProgress = ExportProgress(completed: 0, total: plan.items.count)
        exportTask = Task.detached(priority: .userInitiated) { [weak self] in
            var result = JPEGExportResult()
            for (index, item) in plan.items.enumerated() {
                if Task.isCancelled { break }
                let outcome = JPEGDeliverableExporter.export(
                    item, settings: settings,
                    rating: max(0, ratingByShot[item.representativeSource] ?? 0))
                result.record(outcome)
                await self?.updateExportProgress(completed: index + 1)
            }
            await self?.finishJPEGExport(result, cancelled: Task.isCancelled)
        }
    }

    private func confirmJPEGExportConflicts(_ plan: JPEGExportPlan) -> Bool {
        guard plan.conflictCount > 0 else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "書き出し先に同名のJPEGがあります"
        alert.informativeText =
            "\(plan.conflictCount)件は上書きせずスキップします。"
        alert.addButton(withTitle: "既存ファイルを残して続行")
        alert.addButton(withTitle: "キャンセル")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func finishJPEGExport(_ result: JPEGExportResult, cancelled: Bool) {
        exportProgress = nil
        exportTask = nil
        isExportSheetPresented = false
        var parts = ["JPEG書き出し \(result.written)件"]
        if result.lossless > 0 {
            parts.append("うち再エンコードなし \(result.lossless)件")
        }
        if result.appRendered > 0 {
            parts.append("うちFの描画 \(result.appRendered)件")
        }
        if result.skippedNoCameraJPEG > 0 {
            parts.append("カメラJPEGなしでスキップ \(result.skippedNoCameraJPEG)件")
        }
        if result.skippedExisting > 0 {
            parts.append("既存でスキップ \(result.skippedExisting)件")
        }
        if result.failed > 0 { parts.append("失敗 \(result.failed)件") }
        statusText =
            (cancelled ? "書き出し中断: " : "書き出し完了: ") + parts.joined(separator: " / ")
    }

    private func confirmExportConflicts(_ plan: ExportPlan) -> Bool {
        guard plan.conflictCount > 0 else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "書き出し先に同名ファイルがあります"
        alert.informativeText =
            "画像 \(plan.imageConflictCount)件、XMP \(plan.sidecarConflictCount)件は"
            + "上書きせずスキップします。"
        alert.addButton(withTitle: "既存ファイルを残して続行")
        alert.addButton(withTitle: "キャンセル")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    private func updateExportProgress(completed: Int) {
        exportProgress?.completed = completed
    }

    private func finishExport(_ result: ExportResult, cancelled: Bool) {
        exportProgress = nil
        exportTask = nil
        isExportSheetPresented = false
        var parts = ["画像コピー \(result.imagesCopied)件"]
        if result.imagesSkipped > 0 {
            parts.append("画像スキップ \(result.imagesSkipped)件")
        }
        if result.imagesFailed > 0 { parts.append("画像失敗 \(result.imagesFailed)件") }
        if result.imagesVerificationFailed > 0 {
            parts.append("画像検証失敗 \(result.imagesVerificationFailed)件")
        }
        if result.sidecarsCopied > 0 { parts.append("XMPコピー \(result.sidecarsCopied)件") }
        if result.sidecarsSkipped > 0 {
            parts.append("XMPスキップ \(result.sidecarsSkipped)件")
        }
        if result.sidecarsFailed > 0 { parts.append("XMP失敗 \(result.sidecarsFailed)件") }
        if result.sidecarsNotAttempted > 0 {
            parts.append("XMP未実行 \(result.sidecarsNotAttempted)件")
        }
        if result.sidecarsVerificationFailed > 0 {
            parts.append("XMP検証失敗 \(result.sidecarsVerificationFailed)件")
        }
        statusText = (cancelled ? "書き出し中断: " : "書き出し完了: ") + parts.joined(separator: " / ")
    }

    // MARK: - 除外(✕)のゴミ箱移動

    var rejectedCount: Int {
        typedFiles.count(where: { ratings[$0] == -1 })
    }

    /// 除外を付けたファイルとそのXMPサイドカーをゴミ箱へ移動する（ゴミ箱から復元可能）。
    /// 元画像への「書き込み」はしないという不変条件は保ったまま、ファイル単位で移動する。
    /// 種別モードで隠れているファイルは対象にしない（見えていないものは消さない）
    func trashRejected() {
        let rejected = typedFiles.filter { ratings[$0] == -1 }
        guard !rejected.isEmpty else { return }
        let plan = LibraryOperations.trashPlan(rejectedURLs: rejected, allFiles: files)
        Task.detached(priority: .userInitiated) { [weak self] in
            let fm = FileManager.default
            var trashed: [URL] = []
            var failed = 0
            var sidecarFailed = 0
            for url in plan.imageURLs {
                do {
                    try fm.trashItem(at: url, resultingItemURL: nil)
                    trashed.append(url)
                } catch {
                    failed += 1
                }
            }
            // ペアの一部だけ移動に失敗した場合は、残った画像の共有XMPを保護する。
            let trashedSet = Set(trashed)
            for sidecar in plan.sidecarURLs {
                let base = sidecar.deletingPathExtension()
                let members = plan.imageURLs.filter {
                    $0.deletingPathExtension() == base
                }
                guard members.allSatisfy({ trashedSet.contains($0) }),
                    fm.fileExists(atPath: sidecar.path)
                else { continue }
                do {
                    try fm.trashItem(at: sidecar, resultingItemURL: nil)
                } catch {
                    sidecarFailed += 1
                }
            }
            await self?.removeTrashedFiles(
                trashed, failed: failed, sidecarFailed: sidecarFailed)
        }
    }

    private func removeTrashedFiles(
        _ trashed: [URL], failed: Int, sidecarFailed: Int
    ) {
        let removed = Set(trashed)
        let selected = currentURL
        files.removeAll { removed.contains($0) }
        for url in trashed {
            ratings.removeValue(forKey: url)
            labels.removeValue(forKey: url)
            keywords.removeValue(forKey: url)
        }
        let visible = visibleFiles
        if let selected, let index = visible.firstIndex(of: selected) {
            currentIndex = index
        } else {
            currentIndex = min(max(0, currentIndex), max(0, visible.count - 1))
            if visible.isEmpty {
                viewMode = .grid
                currentFrame = nil
            } else if viewMode == .single {
                loadCurrent()
            }
        }
        var details: [String] = []
        if failed > 0 { details.append("画像失敗 \(failed)件") }
        if sidecarFailed > 0 { details.append("XMP失敗 \(sidecarFailed)件") }
        statusText = "ゴミ箱へ移動: \(trashed.count)件"
        if !details.isEmpty { statusText += "（\(details.joined(separator: " / "))）" }
    }

    /// レンダラから present 完了が通知される。キー押下→表示のレイテンシ確定点。
    /// 古いフレームの再描画（SwiftUI更新等）は id 不一致で無視する。
    /// presentedTime は画面に実際に表示された時刻（コールバック配送遅延を含まない）
    func frameDidPresent(id: Int, presentedTime: CFTimeInterval) {
        guard id == generation, navigationStart != nil else { return }
        navigationStart = nil
        if let state = navigateState {
            signposter.endInterval("navigate", state)
            navigateState = nil
        }
        let totalMS = max(0, (presentedTime - navigationStartMedia) * 1000)
        latencyText = String(
            format: "%.0fms (app %.1fms / decode %.0fms)",
            totalMS, lastWorkMS, lastDecodeDuration.milliseconds)

        if isAutotest {
            advanceAutotest(totalMS: totalMS)
        }
    }

    private func loadCurrent() {
        let visible = visibleFiles
        guard visible.indices.contains(currentIndex) else { return }
        let url = visible[currentIndex]
        markDisplayedAsReviewed(url)
        // 別の写真へ移るときに前のカットを残すと、新しいフレームが届くまでの数msだけ
        // 「1つ前の写真」が見えてしまう。同じ写真の差し替え（ソース切替・等倍）では残す
        if let presented = currentFrame, presented.url != url {
            currentFrame = nil
        }
        generation += 1
        let requested = generation
        navigationStart = ContinuousClock.now
        navigationStartMedia = CACurrentMediaTime()
        navigateState = signposter.beginInterval("navigate")

        let cache = cache
        let target = displayTargetPixels
        let cameraRendering = prefersCameraRendering
        Task { [weak self] in
            let result: Result<TextureFrame, any Error>
            do {
                let frame = try await cache.value(for: FrameKey(url: url, full: false)) {
                    try Task.checkCancellation()
                    let cpu = try ImagePipeline.loadDisplayFrame(
                        from: url, displayTarget: target,
                        prefersCameraRendering: cameraRendering)
                    return try TextureFactory.makeFrame(from: cpu)
                }
                result = .success(frame)
            } catch {
                result = .failure(error)
            }
            guard let self else { return }
            self.finishLoad(result, requested: requested)
            await self.schedulePrefetch()
        }

        // キャッシュミスなら埋め込みプレビューを速報表示（本デコード完了時に差し替え）。
        // JPGは埋め込みプレビューが極小サムネしかないため対象外。
        // カメラの絵で見ているときは本デコード自体がそのプレビューなので、速報を出す意味がない
        guard !url.isJPEGFile, !prefersCameraRendering else { return }
        Task.detached(priority: .userInitiated) { [weak self] in
            guard await cache.peek(FrameKey(url: url, full: false)) == nil,
                let cpu = try? ImagePipeline.loadProvisionalFrame(from: url),
                let frame = try? TextureFactory.makeFrame(from: cpu)
            else { return }
            await self?.presentProvisional(frame, requested: requested)
        }
    }

    /// ミス時の速報表示。本フレームが先に届いていたら何もしない。
    /// present は本フレームと同じ世代で行い、計測（frameDidPresent）は
    /// 「最初に何かが見えるまで」の時間を指すことになる
    private func presentProvisional(_ frame: TextureFrame, requested: Int) {
        guard requested == generation, realFrameGeneration != requested,
            let url = currentURL
        else { return }
        provisionalGeneration = requested
        lastDecodeDuration = frame.decodeDuration
        let presented = PresentedFrame(generation: requested, frame: frame, url: url)
        currentFrame = presented
        renderView?.show(presented)
        lastWorkMS = (CACurrentMediaTime() - navigationStartMedia) * 1000
    }

    private func finishLoad(_ result: Result<TextureFrame, any Error>, requested: Int) {
        // キー連打で古い結果が後から届いた場合は破棄
        guard requested == generation, let currentURL else { return }
        switch result {
        case .success(let frame):
            realFrameGeneration = requested
            lastDecodeDuration = frame.decodeDuration
            // 速報を出した後の差し替えは世代を進める
            // （MetalLayerView は同一世代の show をスキップするため）
            let presentGeneration: Int
            if provisionalGeneration == requested {
                generation += 1
                presentGeneration = generation
            } else {
                presentGeneration = requested
            }
            let presented = PresentedFrame(
                generation: presentGeneration, frame: frame,
                url: currentURL)
            currentFrame = presented
            statusText = ""
            renderView?.show(presented)
            lastWorkMS = (CACurrentMediaTime() - navigationStartMedia) * 1000
            storeHotFrame(frame, for: currentURL)
            if !zoomMode.isFit {
                ensureFullResolution()
            }
        case .failure(let error):
            statusText = "読み込み失敗: \(error)"
        }
    }

    /// 進行方向の前方4枚・後方1枚を先読みし、対象外のプリフェッチはキャンセルする。
    /// 完了したフレームは MainActor 側のホットミラーにも載せる。
    /// M262はデコード250ms/枚だが画像間の並列は効くため、窓を広げてCPUを遊ばせない
    /// （ダウンサンプル後のテクスチャは1枚24〜32MBなのでメモリ影響は小さい）
    private func schedulePrefetch() async {
        let visible = visibleFiles
        guard !visible.isEmpty else { return }
        // 進行方向優先の順序で並べる（直近1枚 → 逆隣 → その先）
        let dir = lastNavigationDirection
        let candidates = [dir, -dir, 2 * dir, 3 * dir, 4 * dir]
            .map { currentIndex + $0 }
            .filter { visible.indices.contains($0) }
        let keep = Set(candidates.map { FrameKey(url: visible[$0], full: false) })
        await cache.cancelPrefetches(keeping: keep)
        trimHotFrames()
        let target = displayTargetPixels
        let cameraRendering = prefersCameraRendering
        for index in candidates {
            let url = visible[index]
            let task = await cache.prefetch(key: FrameKey(url: url, full: false)) {
                try Task.checkCancellation()
                let cpu = try ImagePipeline.loadDisplayFrame(
                    from: url, displayTarget: target,
                    prefersCameraRendering: cameraRendering)
                return try TextureFactory.makeFrame(from: cpu)
            }
            Task { [weak self] in
                // このTaskはMainActorを継承するため storeHotFrame は同期呼び出しでよい
                guard let frame = try? await task.value else { return }
                self?.storeHotFrame(frame, for: url)
            }
        }
    }

    private func storeHotFrame(_ frame: TextureFrame, for url: URL) {
        hotFrames[url] = frame
        trimHotFrames()
    }

    /// ホットミラーは現在位置 ±4 の窓（先読み窓と同幅）だけ保持する（実体はLRUキャッシュと共有）
    private func trimHotFrames() {
        let visible = visibleFiles
        let window = (currentIndex - 4) ... (currentIndex + 4)
        let allowed = Set(window.compactMap { visible.indices.contains($0) ? visible[$0] : nil })
        hotFrames = hotFrames.filter { allowed.contains($0.key) }
    }

    // MARK: - autotest

    private func advanceAutotest(totalMS: Double) {
        let ms = totalMS
        let label = autotestPhase == .forward ? "PASS1" : "PASS2"
        print(
            String(
                format: "%@\t%@\tglass %.1fms\tapp %.1fms\t(decode %.1fms)",
                label, fileNameText, ms, lastWorkMS, lastDecodeDuration.milliseconds))
        switch autotestPhase {
        case .forward:
            pass1Latencies.append(ms)
            // 終端は送り対象（visibleFiles）で判定する。files で判定すると
            // 種別モードで一部が隠れているとき終端に到達せずハングする
            if currentIndex + 1 < visibleFiles.count {
                navigate(1)
            } else {
                autotestPhase = .backward
                navigate(-1)
            }
        case .backward:
            pass2Latencies.append(ms)
            if currentIndex > 0 {
                navigate(-1)
            } else {
                finishAutotest()
            }
        }
    }

    private func finishAutotest() {
        func summary(_ values: [Double]) -> String {
            guard !values.isEmpty else { return "n/a" }
            let average = values.reduce(0, +) / Double(values.count)
            return String(
                format: "n=%d avg %.1fms / min %.1fms / max %.1fms",
                values.count, average, values.min() ?? 0, values.max() ?? 0)
        }
        print("PASS1(往路・先読み効果込み): " + summary(pass1Latencies))
        print("PASS2(復路・全ヒット想定): " + summary(pass2Latencies))
        let cache = cache
        Task { @MainActor in
            let stats = await cache.currentStats()
            print(
                "cache: hits=\(stats.hits) misses=\(stats.misses)"
                    + " evictions=\(stats.evictions)"
                    + " bytes=\(stats.totalBytes / 1_048_576)MB")
            NSApplication.shared.terminate(nil)
        }
    }
}

extension Duration {
    var milliseconds: Double {
        Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }
}
