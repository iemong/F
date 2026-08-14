import SwiftUI

struct ShortcutHint: Identifiable {
    let key: String
    let action: String

    var id: String { key + action }
}

enum ShortcutGuide {
    static func primaryHints(
        mode: ViewMode, hasFiles: Bool, hasMultipleSelection: Bool
    ) -> [ShortcutHint] {
        guard hasFiles else {
            return [
                ShortcutHint(key: "⌘O", action: "フォルダを開く"),
                ShortcutHint(key: "?", action: "ヘルプ"),
            ]
        }
        if mode == .grid, hasMultipleSelection {
            return [
                ShortcutHint(key: "⌘ / ⇧ Click", action: "選択を変更"),
                ShortcutHint(key: "P", action: "まとめて残す"),
                ShortcutHint(key: "X", action: "まとめて捨てる"),
                ShortcutHint(key: "6–9", action: "一括ラベル"),
                ShortcutHint(key: "T", action: "一括キーワード"),
                ShortcutHint(key: "?", action: "ヘルプ"),
            ]
        }
        switch mode {
        case .grid:
            return [
                ShortcutHint(key: "←→↑↓", action: "移動"),
                ShortcutHint(key: "↩ / Space", action: "開く"),
                ShortcutHint(key: "P", action: "残す"),
                ShortcutHint(key: "X", action: "捨てる"),
                ShortcutHint(key: "[ ]", action: "場面移動"),
                ShortcutHint(key: "?", action: "ヘルプ"),
            ]
        case .single:
            return [
                ShortcutHint(key: "←→", action: "移動"),
                ShortcutHint(key: "P", action: "残す"),
                ShortcutHint(key: "5", action: "特に良い"),
                ShortcutHint(key: "X", action: "捨てる"),
                ShortcutHint(key: "Z / ピンチ", action: "拡大"),
                ShortcutHint(key: "J", action: "JPG / DNG"),
                ShortcutHint(key: "G", action: "グリッド"),
                ShortcutHint(key: "U", action: "次の未評価"),
                ShortcutHint(key: "?", action: "ヘルプ"),
            ]
        case .comparison:
            return [
                ShortcutHint(key: "A / B", action: "勝者を選択"),
                ShortcutHint(key: "Z", action: "同期等倍"),
                ShortcutHint(key: "Drag", action: "同期パン"),
                ShortcutHint(key: "G / Esc", action: "グリッド"),
                ShortcutHint(key: "?", action: "ヘルプ"),
            ]
        }
    }

    static let sections: [(title: String, hints: [ShortcutHint])] = [
        ("移動と表示", [
            ShortcutHint(key: "← →", action: "前後の写真へ移動"),
            ShortcutHint(key: "↑ ↓", action: "グリッドで行を移動"),
            ShortcutHint(key: "Return / Space", action: "選択した写真を開く"),
            ShortcutHint(key: "G / Esc", action: "グリッドに戻る"),
            ShortcutHint(key: "Z / Space", action: "1枚表示で100%等倍を切替"),
            ShortcutHint(key: "ピンチ", action: "カーソル位置を軸に拡大・縮小"),
            ShortcutHint(key: "二本指スクロール", action: "拡大中に位置を動かす"),
            ShortcutHint(key: "ダブルクリック", action: "その点で100% ⇔ 全体表示"),
            ShortcutHint(key: "⌘ / ⇧ Click", action: "グリッドで個別 / 範囲選択"),
            ShortcutHint(key: "C", action: "選択した2枚を比較"),
            ShortcutHint(key: "A / B", action: "比較中の勝者を選択"),
        ]),
        ("評価", [
            ShortcutHint(key: "P", action: "残す（★3を付ける / もう一度で解除）"),
            ShortcutHint(key: "5", action: "特に良い（★5）"),
            ShortcutHint(key: "1–5", action: "レートを直接設定"),
            ShortcutHint(key: "0", action: "レートを解除"),
            ShortcutHint(key: "X", action: "除外を切替"),
            ShortcutHint(key: "6–9", action: "カラーラベルを切替"),
            ShortcutHint(key: "T", action: "キーワードを編集"),
            ShortcutHint(key: "[ / ]", action: "前後の場面へ移動"),
            ShortcutHint(key: "U", action: "次の未評価へ移動"),
            ShortcutHint(key: "⌘Z / ⇧⌘Z", action: "変更を取り消す / やり直す"),
        ]),
        ("表示とファイル", [
            ShortcutHint(key: "J", action: "カメラのJPG / Fのデコード(DNG)を切替"),
            ShortcutHint(key: "I", action: "撮影情報を切替"),
            ShortcutHint(key: "F", action: "フィルムストリップを切替"),
            ShortcutHint(key: "⌘+ / ⌘−", action: "サムネイルサイズを変更"),
            ShortcutHint(key: "⌘O", action: "フォルダを開く"),
            ShortcutHint(key: "⌘E", action: "写真を書き出す"),
            ShortcutHint(key: "?", action: "このヘルプを閉じる"),
        ]),
    ]
}

struct ShortcutBarView: View {
    let mode: ViewMode
    let hasFiles: Bool
    let hasMultipleSelection: Bool

    var body: some View {
        HStack(spacing: 18) {
            ForEach(ShortcutGuide.primaryHints(
                mode: mode, hasFiles: hasFiles,
                hasMultipleSelection: hasMultipleSelection)) { hint in
                HStack(spacing: 5) {
                    Text(hint.key)
                        .fontWeight(.semibold)
                        .foregroundStyle(.white)
                    Text(hint.action)
                        .foregroundStyle(.white.opacity(0.7))
                }
            }
        }
        .font(.system(size: 11, design: .rounded))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("現在のショートカット")
    }
}

struct ShortcutOverlayView: View {
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.62)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    Text("キーボードショートカット")
                        .font(.title2.weight(.semibold))
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("閉じる (? / Esc)")
                }

                HStack(alignment: .top, spacing: 32) {
                    ForEach(Array(ShortcutGuide.sections.enumerated()), id: \.offset) { _, section in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(section.title)
                                .font(.headline)
                            ForEach(section.hints) { hint in
                                HStack(alignment: .firstTextBaseline, spacing: 12) {
                                    Text(hint.key)
                                        .font(.system(.body, design: .monospaced, weight: .semibold))
                                        .frame(width: 104, alignment: .trailing)
                                    Text(hint.action)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(26)
            .frame(maxWidth: 900)
            .glassPanel(cornerRadius: 16)
            .padding(32)
        }
    }
}

struct SettingsView: View {
    @Bindable var model: AppModel

    var body: some View {
        Form {
            Section("操作") {
                Toggle("評価後に自動で次へ進む", isOn: $model.autoAdvanceAfterRating)
            }
            Section("表示") {
                Toggle("下部にショートカットを表示", isOn: $model.showShortcutBar)
                Text(
                    "1枚表示では J キーで、カメラが描いた絵（JPG）と F のデコード（DNG）を"
                        + "切り替えられます。既定はカメラの絵で、グリッドと同じ絵のまま開くので"
                        + "切り替わりが起きません。DNG は色情報と解像度が増えますが、"
                        + "カメラの絵作り（白黒設定など）は反映されません。"
                )
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            Section("選別アシスト") {
                Toggle("近接カットを自動スタック", isOn: $model.autoStackNearbyShots)
                Toggle("技術品質をバックグラウンド解析", isOn: $model.analyzeTechnicalQuality)
            }
        }
        .formStyle(.grouped)
        .frame(width: 430, height: 440)
        .navigationTitle("設定")
    }
}
