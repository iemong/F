import Foundation

#if canImport(CryptoKit)
    import CryptoKit
#else
    import Crypto
#endif

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// RFC 7636 PKCE（S256）。インストール型アプリは client_secret を守れない前提なので、
/// 認可コードの横取り対策はこれで担保する
public struct PKCE: Sendable, Equatable {
    public let verifier: String
    public let challenge: String
    public var method: String { "S256" }

    public init(verifier: String) {
        self.verifier = verifier
        let digest = SHA256.hash(data: Data(verifier.utf8))
        self.challenge = Base64URL.encode(Data(digest))
    }

    /// 32バイトの暗号学的乱数 → base64url（43文字。RFC の 43〜128文字に収まる）
    public static func generate() -> PKCE {
        PKCE(verifier: Base64URL.encode(randomBytes(count: 32)))
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// SystemRandomNumberGenerator は OS の CSPRNG を使う
func randomBytes(count: Int) -> Data {
    var generator = SystemRandomNumberGenerator()
    return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
}

public struct OAuthTokens: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public var scope: String?

    public init(accessToken: String, refreshToken: String?, expiresAt: Date, scope: String?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.scope = scope
    }

    /// 通信中に切れないよう、期限の少し前から期限切れとみなす
    public func isExpired(at now: Date, leeway: TimeInterval = 60) -> Bool {
        now.addingTimeInterval(leeway) >= expiresAt
    }
}

public enum GoogleOAuth {
    public static let authorizationEndpoint = URL(
        string: "https://accounts.google.com/o/oauth2/v2/auth")!
    public static let tokenEndpoint = URL(string: "https://oauth2.googleapis.com/token")!
    public static let revocationEndpoint = URL(string: "https://oauth2.googleapis.com/revoke")!

    /// ブラウザで開く同意画面のURL。access_type=offline でリフレッシュトークンを受け取る
    public static func authorizationURL(
        configuration: GooglePhotosConfiguration,
        redirectURI: URL,
        pkce: PKCE,
        state: String,
        scope: String = GooglePhotosConfiguration.appendOnlyScope
    ) -> URL {
        var components = URLComponents(url: authorizationEndpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI.absoluteString),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge", value: pkce.challenge),
            URLQueryItem(name: "code_challenge_method", value: pkce.method),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        return components.url!
    }

    public static func makeState() -> String {
        Base64URL.encode(randomBytes(count: 16))
    }
}

/// トークンエンドポイントとのやり取り（認可コード交換・リフレッシュ・失効）
public struct OAuthTokenClient: Sendable {
    private let configuration: GooglePhotosConfiguration
    private let transport: any HTTPTransport
    private let now: @Sendable () -> Date

    public init(
        configuration: GooglePhotosConfiguration,
        transport: any HTTPTransport,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.transport = transport
        self.now = now
    }

    public func exchange(code: String, redirectURI: URL, pkce: PKCE) async throws -> OAuthTokens {
        var form = [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", redirectURI.absoluteString),
            ("client_id", configuration.clientID),
            ("code_verifier", pkce.verifier),
        ]
        if let secret = configuration.clientSecret { form.append(("client_secret", secret)) }
        let response = try await postForm(form)
        return response.tokens(issuedAt: now(), previousRefreshToken: nil)
    }

    /// Google はリフレッシュ時に refresh_token を返さないことが多いので、無ければ手元の値を引き継ぐ
    public func refresh(_ tokens: OAuthTokens) async throws -> OAuthTokens {
        guard let refreshToken = tokens.refreshToken else { throw GooglePhotosError.notSignedIn }
        var form = [
            ("grant_type", "refresh_token"),
            ("refresh_token", refreshToken),
            ("client_id", configuration.clientID),
        ]
        if let secret = configuration.clientSecret { form.append(("client_secret", secret)) }
        let response = try await postForm(form)
        return response.tokens(issuedAt: now(), previousRefreshToken: refreshToken)
    }

    public func revoke(token: String) async throws {
        var request = URLRequest(url: GoogleOAuth.revocationEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = FormEncoding.encode([("token", token)])
        let (data, http) = try await transport.send(request)
        guard (200..<300).contains(http.statusCode) else {
            throw Self.error(from: data, status: http.statusCode)
        }
    }

    private func postForm(_ form: [(String, String)]) async throws -> TokenResponse {
        var request = URLRequest(url: GoogleOAuth.tokenEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = FormEncoding.encode(form)
        let (data, http) = try await transport.send(request)
        guard (200..<300).contains(http.statusCode) else {
            throw Self.error(from: data, status: http.statusCode)
        }
        do {
            return try JSONDecoder().decode(TokenResponse.self, from: data)
        } catch {
            throw GooglePhotosError.invalidResponse
        }
    }

    static func error(from data: Data, status: Int) -> GooglePhotosError {
        if let body = try? JSONDecoder().decode(OAuthErrorResponse.self, from: data) {
            return .oauth(error: body.error, description: body.errorDescription)
        }
        return .http(status: status, message: String(decoding: data.prefix(512), as: UTF8.self))
    }
}

struct TokenResponse: Decodable {
    let accessToken: String
    let expiresIn: Int?
    let refreshToken: String?
    let scope: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
        case scope
    }

    func tokens(issuedAt: Date, previousRefreshToken: String?) -> OAuthTokens {
        OAuthTokens(
            accessToken: accessToken,
            refreshToken: refreshToken ?? previousRefreshToken,
            expiresAt: issuedAt.addingTimeInterval(TimeInterval(expiresIn ?? 3600)),
            scope: scope)
    }
}

struct OAuthErrorResponse: Decodable {
    let error: String
    let errorDescription: String?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
    }
}
