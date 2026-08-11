import AppCore
import SwiftUI

/// 選び終わった瞬間に出すパネル。
/// このアプリを雇う理由は「選び切って手放す」ことなので、
/// 終わりを宣言し、そのまま次の行動（書き出す / 除外を捨てる）へ渡す
struct CompletionPanelView: View {
    @Bindable var model: AppModel
    let completion: SelectionCompletion

    var body: some View {
        VStack(spacing: 14) {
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

            HStack(spacing: 20) {
                summary("残す", "\(completion.keptShots)", Color.yellow)
                summary("除外", "\(completion.rejectedShots)", Color.red)
                summary("全体", "\(completion.totalShots)", Color.secondary)
            }

            Divider().frame(width: 240)

            VStack(spacing: 8) {
                Button {
                    model.dismissSelectionCompletion()
                    model.beginExport()
                } label: {
                    Label("書き出す…", systemImage: "square.and.arrow.up")
                        .frame(width: 200)
                }
                .keyboardShortcut(.defaultAction)

                if completion.rejectedShots > 0 {
                    Button {
                        model.dismissSelectionCompletion()
                        model.isConfirmingTrash = true
                    } label: {
                        Label(
                            "除外した\(completion.rejectedShots)枚をゴミ箱へ",
                            systemImage: "trash")
                            .frame(width: 200)
                    }
                }

                if model.lastExportDestination != nil {
                    Button {
                        model.revealLastExportDestination()
                    } label: {
                        Label("書き出し先を開く", systemImage: "folder")
                            .frame(width: 200)
                    }
                }

                Button("閉じる") { model.dismissSelectionCompletion() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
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

    private func summary(_ title: String, _ value: String, _ tint: Color) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 18, weight: .semibold, design: .monospaced))
                .foregroundStyle(tint)
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
    }
}
