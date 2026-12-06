import Foundation

/// Google Photos 連携の設定。OAuth クライアントはコードに埋め込まず、
/// ビルド設定（Support/GooglePhotos.xcconfig → Info.plist）から受け取る。
/// クライアントIDが未設定なら `nil` になり、機能ごと無効になる
public struct GooglePhotosConfiguration: Sendable, Equatable {
    /// Photos Library API で「アプリが追加する」ことだけを許すスコープ。
    /// 既存ライブラリの閲覧・変更はできない（アプリ自身がアップロードした項目のみ扱える）
    public static let appendOnlyScope =
        "https://www.googleapis.com/auth/photoslibrary.appendonly"

    public static let clientIDInfoKey = "GooglePhotosClientID"
    public static let clientSecretInfoKey = "GooglePhotosClientSecret"

    public let clientID: String
    /// Google の「デスクトップアプリ」クライアントはトークン交換時に client_secret を要求する。
    /// デスクトップアプリに配布する値で秘匿性は前提にされていない（PKCE で保護する）
    public let clientSecret: String?

    public init?(clientID: String?, clientSecret: String? = nil) {
        guard let id = Self.normalized(clientID) else { return nil }
        self.clientID = id
        self.clientSecret = Self.normalized(clientSecret)
    }

    /// Info.plist から読む。ビルド設定が未定義だと空文字や `$(…)` のまま残るので無効扱い
    public init?(infoDictionary: [String: Any]?) {
        self.init(
            clientID: infoDictionary?[Self.clientIDInfoKey] as? String,
            clientSecret: infoDictionary?[Self.clientSecretInfoKey] as? String)
    }

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty, !trimmed.hasPrefix("$(")
        else { return nil }
        return trimmed
    }
}
