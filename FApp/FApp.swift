import AppCore
import Sparkle
import SwiftUI

@main
struct FApp: App {
    @State private var model = AppModel()

    /// Sparkle 自動更新。フィード/公開鍵は Support/Info.plist（SUFeedURL / SUPublicEDKey）。
    /// startingUpdater: true で起動時からバックグラウンドの定期チェックが走る
    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("メタデータ変更を取り消す") {
                    model.undoMetadata()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!model.canUndoMetadata)

                Button("メタデータ変更をやり直す") {
                    model.redoMetadata()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!model.canRedoMetadata)
            }
            CommandGroup(after: .appInfo) {
                Button("アップデートを確認…") {
                    updaterController.checkForUpdates(nil)
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("フォルダを開く…") {
                    model.openFolder()
                }
                .keyboardShortcut("o", modifiers: .command)

                Menu("最近使ったフォルダ") {
                    ForEach(model.recentFolders, id: \.self) { url in
                        Button(url.lastPathComponent) {
                            model.openFolder(at: url)
                        }
                    }
                }
                .disabled(model.recentFolders.isEmpty)
            }
            CommandGroup(after: .importExport) {
                Button("書き出す…") {
                    model.beginExport()
                }
                .keyboardShortcut("e", modifiers: .command)
                .disabled(model.files.isEmpty)

                Button("Google フォトにアップロード…") {
                    model.beginGooglePhotosUpload()
                }
                .disabled(model.files.isEmpty)

                Button("除外(✕)をゴミ箱へ移動…") {
                    model.isConfirmingTrash = true
                }
                .disabled(model.rejectedCount == 0)
            }
            CommandGroup(after: .sidebar) {
                Toggle(
                    "撮影情報を表示",
                    isOn: Binding(
                        get: { model.showInfoPanel },
                        set: { model.showInfoPanel = $0 })
                )
                .keyboardShortcut("i", modifiers: .command)
                Toggle(
                    "フィルムストリップを表示",
                    isOn: Binding(
                        get: { model.showFilmstrip },
                        set: { model.showFilmstrip = $0 })
                )
                Divider()
                Button("サムネイルを拡大") {
                    model.gridCellSize = min(400, model.gridCellSize + 40)
                }
                .keyboardShortcut("+", modifiers: .command)
                Button("サムネイルを縮小") {
                    model.gridCellSize = max(120, model.gridCellSize - 40)
                }
                .keyboardShortcut("-", modifiers: .command)
            }
            CommandMenu("選別") {
                Button("次の未評価へ") {
                    model.moveToNextUnrated()
                }
                .keyboardShortcut("u", modifiers: [])
                .disabled(model.files.isEmpty)
            }
        }
        Settings {
            SettingsView(model: model)
        }
    }
}

struct ContentView: View {
    @Bindable var model: AppModel
    @FocusState private var isFocused: Bool
    @State private var isShortcutOverlayPresented = false

    var body: some View {
        ZStack {
            // 写真の上に何も乗せない。フィルムストリップ・ステータス・ショートカットは
            // 画像の外に置き、その分だけ画像の表示領域を狭める
            VStack(spacing: 0) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                bottomBar
            }

            if let completion = model.selectionCompletion {
                CompletionPanelView(model: model, completion: completion)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            if isShortcutOverlayPresented {
                ShortcutOverlayView {
                    isShortcutOverlayPresented = false
                }
                .zIndex(10)
            }
        }
        .background(Color.black)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(.leftArrow) {
            model.navigate(-1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            model.navigate(1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            model.moveSelectionVertically(-1)
            return model.viewMode == .grid ? .handled : .ignored
        }
        .onKeyPress(.downArrow) {
            model.moveSelectionVertically(1)
            return model.viewMode == .grid ? .handled : .ignored
        }
        .onKeyPress(.return) {
            guard model.viewMode == .grid else { return .ignored }
            model.openSelected()
            return .handled
        }
        .onKeyPress(.space) {
            switch model.viewMode {
            case .grid: model.openSelected()
            case .single, .comparison: model.toggleZoom()
            }
            return .handled
        }
        .onKeyPress(.escape) {
            if isShortcutOverlayPresented {
                isShortcutOverlayPresented = false
                return .handled
            }
            guard model.viewMode != .grid else { return .ignored }
            model.showGrid()
            return .handled
        }
        .onKeyPress(keys: ["?"]) { _ in
            isShortcutOverlayPresented.toggle()
            return .handled
        }
        .onKeyPress(keys: ["z"]) { _ in
            model.toggleZoom()
            return .handled
        }
        .onKeyPress(keys: ["g"]) { _ in
            switch model.viewMode {
            case .single, .comparison: model.showGrid()
            case .grid: model.openSelected()
            }
            return .handled
        }
        .onKeyPress(
            keys: ["p", "1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "x"]
        ) { press in
            model.handleRatingKey(press.characters)
            return .handled
        }
        .onKeyPress(keys: ["[", "]"]) { press in
            model.moveToScene(offset: press.characters == "]" ? 1 : -1)
            return .handled
        }
        .onKeyPress(keys: ["j"]) { _ in
            model.toggleDisplaySource()
            return .handled
        }
        .onKeyPress(keys: ["t"]) { _ in
            model.beginKeywordEditing()
            return .handled
        }
        .onKeyPress(keys: ["i"]) { _ in
            model.showInfoPanel.toggle()
            return .handled
        }
        .onKeyPress(keys: ["f"]) { _ in
            model.showFilmstrip.toggle()
            return .handled
        }
        .onKeyPress(keys: ["c"]) { _ in
            if model.viewMode == .grid { model.beginComparison() }
            return .handled
        }
        .onKeyPress(keys: ["a", "b"]) { press in
            guard model.viewMode == .comparison else { return .ignored }
            model.chooseComparisonWinner(slot: press.characters.lowercased() == "a" ? 0 : 1)
            return .handled
        }
        .onKeyPress(keys: ["u"]) { _ in
            model.moveToNextUnrated()
            return .handled
        }
        .sheet(isPresented: $model.isEditingKeywords) {
            KeywordEditorView(model: model)
        }
        .sheet(isPresented: $model.isExportSheetPresented) {
            ExportView(model: model)
        }
        .sheet(isPresented: $model.isGooglePhotosSheetPresented) {
            GooglePhotosUploadView(model: model)
        }
        .alert("除外(✕)をゴミ箱へ移動", isPresented: $model.isConfirmingTrash) {
            Button("ゴミ箱へ移動", role: .destructive) {
                model.trashRejected()
            }
            Button("キャンセル", role: .cancel) {}
        } message: {
            Text(
                "✕を付けた \(model.rejectedCount) 件のDNGとXMPサイドカーをゴミ箱へ移動します。"
                    + "ゴミ箱からは元に戻せます。")
        }
        .onAppear {
            isFocused = true
            model.bootstrap()
        }
        .navigationTitle(model.windowTitle)
        .navigationSubtitle(model.positionText)
        .toolbar {
            ToolbarItem {
                Button {
                    model.openFolder()
                } label: {
                    Label("フォルダを開く", systemImage: "folder")
                }
                .help("フォルダを開く (⌘O)")
            }
            ToolbarItem {
                Menu {
                    if model.removableVolumes.isEmpty {
                        Text("外部ボリュームなし")
                    }
                    ForEach(model.removableVolumes) { volume in
                        Button(volume.name) {
                            model.openVolume(volume)
                        }
                    }
                } label: {
                    Label("SDカード", systemImage: "sdcard")
                }
                .help("SDカード / 外部ボリュームを開く")
            }
            ToolbarItem {
                filterMenu
            }
            ToolbarItem {
                Button {
                    model.beginExport()
                } label: {
                    Label("書き出す", systemImage: "square.and.arrow.up")
                }
                .help("選んだ写真を別フォルダへ書き出す (⌘E)")
                .disabled(model.files.isEmpty)
            }
        }
    }

    private var filterMenu: some View {
        Menu {
            Picker(
                "評価状態",
                selection: Binding(
                    get: { model.filter.evaluation },
                    set: { value in
                        var updated = model.filter
                        updated.evaluation = value
                        model.setFilter(updated)
                    })
            ) {
                Text("すべて").tag(EvaluationFilter.all)
                Text("未評価のみ").tag(EvaluationFilter.unrated)
                Text("評価済みのみ").tag(EvaluationFilter.rated)
                Text("除外のみ").tag(EvaluationFilter.rejected)
            }
            Divider()
            Picker(
                "レート",
                selection: Binding(
                    get: { model.filter.minRating },
                    set: { value in
                        var updated = model.filter
                        updated.minRating = value
                        model.setFilter(updated)
                    })
            ) {
                Text("すべて").tag(0)
                ForEach(1 ..< 6) { n in
                    Text("★\(n) 以上").tag(n)
                }
            }
            Toggle(
                "除外(✕)を隠す",
                isOn: Binding(
                    get: { model.filter.hideRejected },
                    set: { value in
                        var updated = model.filter
                        updated.hideRejected = value
                        model.setFilter(updated)
                    }))
            Picker(
                "ラベル",
                selection: Binding(
                    get: { model.filter.label },
                    set: { value in
                        var updated = model.filter
                        updated.label = value
                        model.setFilter(updated)
                    })
            ) {
                Text("すべて").tag(String?.none)
                ForEach(ColorLabel.all, id: \.value) { item in
                    Text("● \(LabelColorStyle.displayName(item.value)) (\(item.key))")
                        .tag(String?.some(item.value))
                }
            }
            if !model.allFolderKeywords.isEmpty {
                Picker(
                    "キーワード",
                    selection: Binding(
                        get: { model.filter.keyword },
                        set: { value in
                            var updated = model.filter
                            updated.keyword = value
                            model.setFilter(updated)
                        })
                ) {
                    Text("すべて").tag(String?.none)
                    ForEach(model.allFolderKeywords, id: \.self) { keyword in
                        Text("#\(keyword)").tag(String?.some(keyword))
                    }
                }
            }
            if model.filter.isActive {
                Divider()
                Button("フィルター解除") {
                    model.setFilter(FilterState())
                }
            }
        } label: {
            Label(
                "フィルター",
                systemImage: model.filter.isActive
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle")
        }
        .help("レート・ラベルで絞り込み")
    }

    /// 画像そのもの（グリッド / 1枚表示 / 比較）。撮影情報だけは
    /// ユーザーが I で明示的に出すものなので、画像に重ねたままにする
    @ViewBuilder
    private var content: some View {
        ZStack {
            Color.black

            switch model.viewMode {
            case .grid:
                if model.files.isEmpty {
                    emptyState
                } else {
                    GridView(model: model)
                }
            case .single:
                if let presented = model.currentFrame {
                    MetalImageView(
                        presented: presented,
                        zoomMode: model.zoomMode,
                        onPresent: { id, time in model.frameDidPresent(id: id, presentedTime: time) },
                        register: { view in model.registerRenderView(view) },
                        onPanChange: { _ in },
                        onZoomChange: { mode in model.setZoomFromGesture(mode) }
                    )
                } else if model.files.isEmpty {
                    emptyState
                }
                // 写真はあるがフレーム待ち（読み込み中）のときは黒のまま。
                // ここで空画面を出すと、差し替えのたびにフォルダ選択がちらつく
            case .comparison:
                ComparisonView(model: model)
            }

            if model.showInfoPanel, let url = model.currentURL {
                VStack {
                    HStack {
                        Spacer()
                        InfoPanelView(url: url, provider: model.captureInfoProvider)
                    }
                    Spacer()
                }
                .padding(12)
            }
        }
        .clipped()
    }

    /// 画像の下に置く帯。ここに置いたものは写真を一切隠さない
    @ViewBuilder
    private var bottomBar: some View {
        VStack(spacing: 0) {
            if model.viewMode == .single, model.showFilmstrip,
                !model.visibleFiles.isEmpty
            {
                FilmstripView(model: model)
            }
            HStack(spacing: 12) {
                statusBar
                Spacer(minLength: 12)
                if model.showShortcutBar {
                    ShortcutBarView(
                        mode: model.viewMode,
                        hasFiles: !model.visibleFiles.isEmpty,
                        hasMultipleSelection: model.gridSelection.count > 1)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(Color.black)
        }
    }

    /// 起動直後の画面。カードが挿さっていればそれを主役にし、
    /// 「どれがまだ残っているか」に答えることを最優先にする
    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "photo.stack")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)

            if !model.removableVolumes.isEmpty {
                VStack(spacing: 6) {
                    ForEach(model.removableVolumes) { volume in
                        Button {
                            model.openVolume(volume)
                        } label: {
                            Label(
                                "SDカードを開く — \(volume.name)",
                                systemImage: "sdcard.fill")
                        }
                        .controlSize(.large)
                    }
                }
            }

            Button("フォルダを開く…") { model.openFolder() }
                .controlSize(model.removableVolumes.isEmpty ? .large : .regular)

            backlogList
        }
        .padding(24)
    }

    /// 積み残し。
    ///
    /// 主役は数字ではなく**写真**にする。「残り 412 / 520」を大きく出すのは
    /// 進捗表示の顔をした督促状で、締切の無い趣味の写真では
    /// 「見返す気が起きない」を悪化させる方向にしか働かない。
    /// 数字は脇役に降ろし、次にたどる散歩の1枚目を見せる
    @ViewBuilder
    private var backlogList: some View {
        let entries = model.activeFolderProgress
        let archived = model.archivedFolderProgress
        if !entries.isEmpty || !archived.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(entries, id: \.path) { entry in
                    BacklogRowView(
                        entry: entry,
                        provider: model.thumbnails,
                        open: { model.openFolder(at: entry.url) },
                        archive: { model.setFolderArchived(true, path: entry.path) })
                }

                if !archived.isEmpty {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(archived, id: \.path) { entry in
                                BacklogRowView(
                                    entry: entry,
                                    provider: model.thumbnails,
                                    open: { model.openFolder(at: entry.url) },
                                    archive: {
                                        model.setFolderArchived(false, path: entry.path)
                                    })
                            }
                        }
                        .padding(.top, 8)
                    } label: {
                        Text("棚上げ \(archived.count)")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 6)
                }
            }
            .frame(width: 380)
            .padding(.top, 4)
        }
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            if !model.positionText.isEmpty {
                Text(model.positionText)
            }
            if model.gridSelection.count > 1 {
                Text("\(model.gridSelection.count)枚選択")
                    .foregroundStyle(.cyan)
            }
            if !model.selectionProgressText.isEmpty {
                Text(model.selectionProgressText)
                    .foregroundStyle(.cyan.opacity(0.9))
            }
            if model.viewMode == .grid {
                if let url = model.currentURL {
                    Text(url.lastPathComponent)
                }
            } else if model.viewMode == .single, !model.fileNameText.isEmpty {
                Text(model.fileNameText)
            }
            if !model.ratingText.isEmpty {
                Text(model.ratingText)
                    .foregroundStyle(model.ratingText.hasPrefix("✕") ? .red : .yellow)
            }
            if let label = model.currentLabel {
                Circle()
                    .fill(LabelColorStyle.color(label))
                    .frame(width: 9, height: 9)
            }
            if !model.currentKeywords.isEmpty {
                Text(model.currentKeywords.map { "#\($0)" }.joined(separator: " "))
                    .foregroundStyle(.cyan.opacity(0.9))
                    .lineLimit(1)
            }
            if !model.zoomText.isEmpty {
                Text(model.zoomText)
                    .foregroundStyle(.cyan)
            }
            if !model.displaySourceText.isEmpty {
                Text(model.displaySourceText)
                    .foregroundStyle(
                        model.displaySource == .cameraJPEG ? .white : .orange)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        (model.displaySource == .cameraJPEG
                            ? Color.white.opacity(0.16) : Color.orange.opacity(0.22)),
                        in: RoundedRectangle(cornerRadius: 4))
                    .help("今見ている絵のソース（J で切替）")
            }
            if model.viewMode == .single, !model.latencyText.isEmpty {
                Text(model.latencyText)
                    .foregroundStyle(.green)
            }
            if !model.statusText.isEmpty {
                Text(model.statusText)
                    .foregroundStyle(.yellow)
            }
            // 「手放す」の最後の一歩。書き出したらFinderへ引き渡せるようにする
            if model.lastExportDestination != nil, model.exportProgress == nil {
                Button {
                    model.revealLastExportDestination()
                } label: {
                    Label("書き出し先を開く", systemImage: "folder")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.cyan)
            }
        }
        .font(.system(size: 12, weight: .medium, design: .monospaced))
        .foregroundStyle(.white)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// 積み残し一覧の1行。表紙の写真を主役にし、状態は控えめに添える
struct BacklogRowView: View {
    let entry: FolderProgress
    let provider: ThumbnailProvider
    let open: () -> Void
    let archive: () -> Void

    @State private var cover: ThumbImage?

    private var detail: String {
        if entry.isArchived { return "棚上げ中" }
        guard entry.isMeasured else { return "" }
        if entry.isComplete { return "選び終わっている" }
        return "残り \(entry.remaining)"
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(white: 0.14))
                    if let cover {
                        Image(decorative: cover.cgImage, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .rotationEffect(.degrees(cover.rotationDegrees))
                    }
                }
                .frame(width: 76, height: 52)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .opacity(entry.isArchived || entry.isComplete ? 0.45 : 1)

                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                    if !detail.isEmpty {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(entry.isArchived ? "棚上げから戻す" : "棚上げする", action: archive)
        }
        .task(id: entry.coverPath) {
            guard let url = entry.coverURL else { return }
            cover = await provider.image(for: url, maxPixelSize: 240)
        }
    }
}
