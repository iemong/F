import Foundation

public enum GooglePhotosError: Error, Equatable, Sendable, LocalizedError {
    /// OAuth クライアントIDがビルド設定に無い
    case notConfigured
    /// まだ Google アカウントを接続していない（またはトークンが失効した）
    case notSignedIn
    case invalidResponse
    case http(status: Int, message: String)
    /// トークンエンドポイントが返した OAuth エラー（invalid_grant など）
    case oauth(error: String, description: String?)
    /// 同意画面で拒否された、などリダイレクトに error が付いて戻った
    case authorizationDenied(String)
    case stateMismatch
    case authorizationTimedOut
    case emptyUploadToken
    case fileUnreadable(String)
    case fileTooLarge(name: String, bytes: Int)
    case keychain(status: Int32)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            "Google フォト連携が設定されていません（OAuth クライアントID未設定）"
        case .notSignedIn:
            "Google アカウントが接続されていません"
        case .invalidResponse:
            "Google から想定外の応答がありました"
        case .http(let status, let message):
            message.isEmpty ? "HTTP \(status)" : "HTTP \(status): \(message)"
        case .oauth(let error, let description):
            description.map { "\(error): \($0)" } ?? error
        case .authorizationDenied(let reason):
            "Google アカウントの接続が拒否されました（\(reason)）"
        case .stateMismatch:
            "認可応答の検証に失敗しました（state 不一致）"
        case .authorizationTimedOut:
            "ブラウザでの接続が時間内に完了しませんでした"
        case .emptyUploadToken:
            "アップロードトークンを受け取れませんでした"
        case .fileUnreadable(let name):
            "\(name) を読み込めませんでした"
        case .fileTooLarge(let name, let bytes):
            "\(name) は \(bytes / 1_048_576)MB で、Google フォトの上限(200MB)を超えています"
        case .keychain(let status):
            "キーチェーンの操作に失敗しました（OSStatus \(status)）"
        }
    }
}
