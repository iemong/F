import AppKit
import GooglePhotosKit
import Observation

/// Google フォトへの原本アップロードの状態。
///
/// CLAUDE.md「写真データはローカルで完結させる」の唯一の例外で、ユーザーが明示的に
/// 実行したときだけ通信する。OAuth クライアントIDが未設定のビルドでは機能ごと無効
@MainActor
@Observable
final class GooglePhotosUploadController {
    enum Phase: Equatable {
        case idle
        case signingIn
        case uploading(UploadProgress)
    }

    /// nil = クライアントID未設定（機能無効）
    let configuration: GooglePhotosConfiguration?
    private(set) var isSignedIn = false
    private(set) var phase: Phase = .idle
    private(set) var errorMessage: String?
    private(set) var lastReport: UploadReport?

    var uploadsDNG = GooglePhotosUploadController.storedBool("googlePhotos.uploadsDNG", default: true) {
        didSet { UserDefaults.standard.set(uploadsDNG, forKey: "googlePhotos.uploadsDNG") }
    }
    var uploadsJPEG = GooglePhotosUploadController.storedBool("googlePhotos.uploadsJPEG", default: false) {
        didSet { UserDefaults.standard.set(uploadsJPEG, forKey: "googlePhotos.uploadsJPEG") }
    }

    var kinds: Set<UploadFileKind> {
        var kinds: Set<UploadFileKind> = []
        if uploadsDNG { kinds.insert(.dng) }
        if uploadsJPEG { kinds.insert(.jpeg) }
        return kinds
    }

    var isAvailable: Bool { configuration != nil }
    var isBusy: Bool { phase != .idle }

    @ObservationIgnored private let session: GooglePhotosSession?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// AppModel の nonisolated init から作られるので、ここも nonisolated にする
    nonisolated init() {
        let configuration = GooglePhotosConfiguration(infoDictionary: Bundle.main.infoDictionary)
        self.configuration = configuration
        self.session = configuration.map {
            GooglePhotosSession(
                configuration: $0,
                store: KeychainTokenStore(service: "jp.iemong.F.google-photos"))
        }
    }

    nonisolated private static func storedBool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) == nil
            ? value : UserDefaults.standard.bool(forKey: key)
    }

    /// シートを開いたときに接続状態を読み直す（Keychain を見るだけで通信しない）
    func refresh() {
        errorMessage = nil
        lastReport = nil
        guard let session else { return }
        Task { [weak self] in
            let signedIn = await session.hasStoredTokens()
            self?.isSignedIn = signedIn
        }
    }

    func signIn() {
        guard let session, !isBusy else { return }
        errorMessage = nil
        phase = .signingIn
        task = Task { [weak self] in
            do {
                try await session.signIn { url in
                    Task { @MainActor in NSWorkspace.shared.open(url) }
                }
                self?.isSignedIn = true
            } catch is CancellationError {
                // ユーザーが中断した
            } catch {
                self?.errorMessage = Self.message(error)
            }
            self?.phase = .idle
            self?.task = nil
        }
    }

    func signOut() {
        guard let session, !isBusy else { return }
        Task { [weak self] in
            await session.signOut()
            self?.isSignedIn = false
            self?.lastReport = nil
        }
    }

    /// `completion` には完了時のステータス文言を渡す
    func upload(_ items: [UploadItem], completion: @escaping @MainActor (String) -> Void) {
        guard let session, !isBusy, !items.isEmpty else { return }
        errorMessage = nil
        lastReport = nil
        phase = .uploading(UploadProgress(completed: 0, total: items.count))
        let uploader = GooglePhotosUploader(transport: URLSessionTransport(), tokens: session)
        task = Task { [weak self] in
            let report = await uploader.upload(items) { [weak self] progress in
                await self?.updateProgress(progress)
            }
            // 途中でリフレッシュトークンが無効になっていれば未接続に戻っている
            let signedIn = await session.hasStoredTokens()
            guard let self else { return }
            self.phase = .idle
            self.task = nil
            self.lastReport = report
            self.isSignedIn = signedIn
            completion(Self.summary(of: report))
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func updateProgress(_ progress: UploadProgress) {
        if case .uploading = phase { phase = .uploading(progress) }
    }

    static func summary(of report: UploadReport) -> String {
        var parts = ["Google フォトへ \(report.uploaded.count)件"]
        if !report.failures.isEmpty { parts.append("失敗 \(report.failures.count)件") }
        return (report.cancelled ? "アップロード中断: " : "アップロード完了: ")
            + parts.joined(separator: " / ")
    }

    private static func message(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
