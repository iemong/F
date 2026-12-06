import Foundation
import Synchronization

#if canImport(Security)
    import Security
#endif

/// OAuth トークンの保存先。本番は Keychain、テストはメモリ
public protocol TokenStore: Sendable {
    func load() throws -> OAuthTokens?
    func save(_ tokens: OAuthTokens) throws
    func delete() throws
}

public final class InMemoryTokenStore: TokenStore {
    private let storage: Mutex<OAuthTokens?>

    public init(_ tokens: OAuthTokens? = nil) {
        storage = Mutex(tokens)
    }

    public func load() throws -> OAuthTokens? { storage.withLock { $0 } }
    public func save(_ tokens: OAuthTokens) throws { storage.withLock { $0 = tokens } }
    public func delete() throws { storage.withLock { $0 = nil } }
}

#if canImport(Security)
    /// ログインキーチェーンの汎用パスワード項目に JSON で保存する。
    /// アドホック署名のビルドでは署名が変わるたびにアクセス許可を聞かれることがある
    public struct KeychainTokenStore: TokenStore {
        public let service: String
        public let account: String

        public init(service: String, account: String = "oauth-tokens") {
            self.service = service
            self.account = account
        }

        private var baseQuery: [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
            ]
        }

        public func load() throws -> OAuthTokens? {
            var query = baseQuery
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var item: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &item)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let data = item as? Data else {
                throw GooglePhotosError.keychain(status: status)
            }
            // 壊れた項目は未接続として扱う（再接続で上書きされる）
            return try? JSONDecoder().decode(OAuthTokens.self, from: data)
        }

        public func save(_ tokens: OAuthTokens) throws {
            let data = try JSONEncoder().encode(tokens)
            let update: [String: Any] = [kSecValueData as String: data]
            var status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
            if status == errSecItemNotFound {
                var add = baseQuery
                add[kSecValueData as String] = data
                add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
                add[kSecAttrLabel as String] = "F — Google フォト連携"
                status = SecItemAdd(add as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw GooglePhotosError.keychain(status: status) }
        }

        public func delete() throws {
            let status = SecItemDelete(baseQuery as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw GooglePhotosError.keychain(status: status)
            }
        }
    }
#endif
