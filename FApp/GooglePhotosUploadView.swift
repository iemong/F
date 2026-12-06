import GooglePhotosKit
import SwiftUI

/// 「Google フォトにアップロード…」のシート。
///
/// 対象は書き出しと同じく、グリッドで選んだもの（選択が無ければ表示中のもの）。
/// 元ファイルのバイト列をそのまま送るので、DNG は変換されずに Google フォトへ届く
struct GooglePhotosUploadView: View {
    @Bindable var model: AppModel
    @Bindable var controller: GooglePhotosUploadController

    init(model: AppModel) {
        self.model = model
        self.controller = model.googlePhotos
    }

    private var items: [UploadItem] {
        model.googlePhotosUploadItems(kinds: controller.kinds)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("Google フォトにアップロード")
                    .font(.headline)
                Spacer()
                Text(model.exportTargetDescription)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.cyan)
            }

            if !controller.isAvailable {
                notConfiguredBody
            } else {
                switch controller.phase {
                case .uploading(let progress):
                    uploadingBody(progress)
                case .signingIn:
                    signingInBody
                case .idle:
                    settingsBody
                }
            }

            if let error = controller.errorMessage {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 470)
        .onAppear { controller.refresh() }
    }

    private var notConfiguredBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                "このビルドでは Google フォト連携が有効になっていません。"
                    + "OAuth クライアントIDを設定してビルドすると使えます（README「Google フォト連携」）。")
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("閉じる") { model.isGooglePhotosSheetPresented = false }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private var signingInBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("ブラウザで Google アカウントへのアクセスを許可してください…")
                    .font(.system(size: 12))
            }
            HStack {
                Spacer()
                Button("中断") { controller.cancel() }
            }
        }
    }

    private func uploadingBody(_ progress: UploadProgress) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressView(
                value: Double(progress.completed),
                total: Double(max(1, progress.total))
            ) {
                Text("アップロード中… \(progress.completed)/\(progress.total)")
                    .font(.system(size: 12, design: .monospaced))
            }
            HStack {
                Spacer()
                Button("中断") { controller.cancel() }
            }
        }
    }

    private var settingsBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if controller.isSignedIn {
                    Label("Google アカウント接続済み", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.system(size: 12))
                    Spacer()
                    Button("接続を解除") { controller.signOut() }
                } else {
                    Text("Google アカウントが未接続です")
                        .font(.system(size: 12))
                    Spacer()
                    Button("Google アカウントを接続…") { controller.signIn() }
                }
            }

            Toggle("DNG（原本をそのまま）", isOn: $controller.uploadsDNG)
            Toggle("JPG（ペアのカメラJPEG）", isOn: $controller.uploadsJPEG)

            Text(
                "ファイルは変換せずにそのまま送ります。Google フォト側で RAW がどう扱われるか"
                    + "（iPhone で保存したときの形式など）は Google の仕様に従います。"
                    + "F が使う権限は「追加のみ」で、既存のライブラリは見えません。")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let report = controller.lastReport {
                reportBody(report)
            }

            HStack {
                Spacer()
                Button("閉じる") { model.isGooglePhotosSheetPresented = false }
                    .keyboardShortcut(.cancelAction)
                Button("\(items.count)件をアップロード") {
                    model.runGooglePhotosUpload()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!controller.isSignedIn || items.isEmpty)
            }
        }
    }

    private func reportBody(_ report: UploadReport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(GooglePhotosUploadController.summary(of: report))
                .font(.system(size: 12, design: .monospaced))
            if !report.failures.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(report.failures.enumerated()), id: \.offset) { _, failure in
                            Text("\(failure.url.lastPathComponent): \(failure.message)")
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
            }
        }
    }
}
