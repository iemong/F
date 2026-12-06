import Foundation

/// アップロード時にアクセストークンを供給するもの。テストでは固定値に差し替える
public protocol AccessTokenProvider: Sendable {
    /// `forceRefresh` は 401 を受けたときの再取得
    func accessToken(forceRefresh: Bool) async throws -> String
}

/// Google アカウントの接続状態とトークンの管理。
/// 同時に複数のアップロードがトークンを要求してもリフレッシュは1回にまとめる
public actor GooglePhotosSession: AccessTokenProvider {
    public let configuration: GooglePhotosConfiguration
    private let store: any TokenStore
    private let tokenClient: OAuthTokenClient
    private let now: @Sendable () -> Date
    private var cached: OAuthTokens?
    private var refreshTask: Task<OAuthTokens, any Error>?

    public init(
        configuration: GooglePhotosConfiguration,
        store: any TokenStore,
        transport: any HTTPTransport = URLSessionTransport(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.store = store
        self.tokenClient = OAuthTokenClient(
            configuration: configuration, transport: transport, now: now)
        self.now = now
    }

    /// Keychain にトークンがあるか（ネットワークには出ない）
    public func hasStoredTokens() -> Bool {
        (try? loadTokens()) != nil
    }

    public func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let tokens = try loadTokens() else { throw GooglePhotosError.notSignedIn }
        if !forceRefresh, !tokens.isExpired(at: now()) {
            return tokens.accessToken
        }
        return try await refreshed(tokens).accessToken
    }

    /// ブラウザで得た認可コードからトークンを確定して保存する
    public func completeSignIn(code: String, redirectURI: URL, pkce: PKCE) async throws {
        let tokens = try await tokenClient.exchange(
            code: code, redirectURI: redirectURI, pkce: pkce)
        try store.save(tokens)
        cached = tokens
    }

    /// トークンを失効させ（失敗しても続行）、Keychain から消す
    public func signOut() async {
        if let tokens = try? loadTokens() {
            try? await tokenClient.revoke(token: tokens.refreshToken ?? tokens.accessToken)
        }
        refreshTask?.cancel()
        refreshTask = nil
        cached = nil
        try? store.delete()
    }

    private func loadTokens() throws -> OAuthTokens? {
        if let cached { return cached }
        cached = try store.load()
        return cached
    }

    private func refreshed(_ tokens: OAuthTokens) async throws -> OAuthTokens {
        if let refreshTask { return try await refreshTask.value }
        let client = tokenClient
        let task = Task { try await client.refresh(tokens) }
        refreshTask = task
        defer { refreshTask = nil }
        do {
            let renewed = try await task.value
            try store.save(renewed)
            cached = renewed
            return renewed
        } catch let error as GooglePhotosError {
            // リフレッシュトークン自体が無効（取り消し・期限切れ）なら未接続に戻す
            if case .oauth(let code, _) = error, code == "invalid_grant" {
                cached = nil
                try? store.delete()
                throw GooglePhotosError.notSignedIn
            }
            throw error
        }
    }
}

#if canImport(Network)
    extension GooglePhotosSession {
        /// デスクトップアプリ向けフロー: ループバックで待ち受け → 既定のブラウザで同意画面 →
        /// リダイレクトで受けた認可コードを PKCE 付きで交換する
        public func signIn(
            timeout: Duration = .seconds(300),
            openInBrowser: @escaping @Sendable (URL) -> Void
        ) async throws {
            let server = LoopbackRedirectServer()
            defer { server.stop() }
            let state = GoogleOAuth.makeState()
            let pkce = PKCE.generate()
            let redirectURI = try await server.start(expectedState: state, timeout: timeout)
            openInBrowser(
                GoogleOAuth.authorizationURL(
                    configuration: configuration, redirectURI: redirectURI,
                    pkce: pkce, state: state))
            let code = try await server.waitForCode()
            try await completeSignIn(code: code, redirectURI: redirectURI, pkce: pkce)
        }
    }
#endif
