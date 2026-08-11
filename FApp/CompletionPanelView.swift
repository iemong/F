import AppCore
import SwiftUI

/// 選び終わった瞬間に出すパネル。
///
/// 役割は「終わった」という事実と、その結果を示すことに限る。
/// アプリが次の行動を指示するのではなく、数字を押すとその写真たちへ戻す
/// （そこから先は、いつもどおりオブジェクトに対する操作をすればいい）
struct CompletionPanelView: View {
    @Bindable var model: AppModel
    let completion: SelectionCompletion

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.green)

            VStack(spacing: 4) {
                Text("選び終わりました")
                    .font(.system(size: 16, weight: .semibold))
                Text(completion.folderName)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                result("残す", completion.keptShots, .yellow, filter: .rated)
                result("除外", completion.rejectedShots, .red, filter: .rejected)
                result("全体", completion.totalShots, .secondary, filter: .all)
            }

            Text("数字を押すと、その写真だけを表示します")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)

            Button("閉じる") { model.dismissSelectionCompletion() }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .keyboardShortcut(.cancelAction)
        }
        .padding(24)
        .frame(width: 300)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(.white.opacity(0.12), lineWidth: 1)
        )
        .shadow(radius: 24, y: 8)
    }

    private func result(
        _ title: String, _ count: Int, _ tint: Color, filter: EvaluationFilter
    ) -> some View {
        Button {
            model.showShots(filter)
        } label: {
            VStack(spacing: 3) {
                Text("\(count)")
                    .font(.system(size: 20, weight: .semibold, design: .monospaced))
                    .foregroundStyle(count == 0 ? Color.secondary : tint)
                Text(title)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .frame(width: 72, height: 52)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(count == 0)
    }
}
