import Foundation
import Testing

@testable import GooglePhotosKit

@Suite("OAuth（PKCE・同意URL・トークン）")
struct OAuthTests {
    private let configuration = GooglePhotosConfiguration(
        clientID: "123-abc.apps.googleusercontent.com", clientSecret: "desktop-secret")!

    @Test func RFC7636の検証ベクタと一致する() {
        // RFC 7636 Appendix B
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(pkce.method == "S256")
    }

    @Test func 生成したverifierは規定の長さと文字種() {
        let pkce = PKCE.generate()
        #expect((43...128).contains(pkce.verifier.count))
        let allowed = CharacterSet(
            charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        #expect(pkce.verifier.unicodeScalars.allSatisfy { allowed.contains($0) })
        #expect(PKCE.generate().verifier != pkce.verifier)
    }

    @Test func 同意画面URLにappendonlyスコープとPKCEを載せる() throws {
        let pkce = PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let url = GoogleOAuth.authorizationURL(
            configuration: configuration,
            redirectURI: URL(string: "http://127.0.0.1:54321/")!,
            pkce: pkce, state: "xyz")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let query = Dictionary(
            uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(components.host == "accounts.google.com")
        #expect(query["client_id"] == configuration.clientID)
        #expect(query["redirect_uri"] == "http://127.0.0.1:54321/")
        #expect(query["scope"] == "https://www.googleapis.com/auth/photoslibrary.appendonly")
        #expect(query["code_challenge"] == pkce.challenge)
        #expect(query["code_challenge_method"] == "S256")
        #expect(query["response_type"] == "code")
        #expect(query["access_type"] == "offline")
        #expect(query["state"] == "xyz")
        // client_secret は同意URLに載せない
        #expect(query["client_secret"] == nil)
    }

    @Test func 認可コードをverifier付きで交換する() async throws {
        let transport = StubTransport { request, _ in
            #expect(request.url == GoogleOAuth.tokenEndpoint)
            #expect(request.httpMethod == "POST")
            return (
                200,
                json([
                    "access_token": "at-1", "expires_in": 3599, "refresh_token": "rt-1",
                    "scope": GooglePhotosConfiguration.appendOnlyScope, "token_type": "Bearer",
                ])
            )
        }
        let issuedAt = Date(timeIntervalSince1970: 1_000_000)
        let client = OAuthTokenClient(
            configuration: configuration, transport: transport, now: { issuedAt })
        let pkce = PKCE(verifier: "verifier-123")
        let tokens = try await client.exchange(
            code: "4/0Abc+def", redirectURI: URL(string: "http://127.0.0.1:5000/")!, pkce: pkce)

        #expect(tokens.accessToken == "at-1")
        #expect(tokens.refreshToken == "rt-1")
        #expect(tokens.expiresAt == issuedAt.addingTimeInterval(3599))
        let fields = formFields(transport.requests[0])
        #expect(fields["grant_type"] == "authorization_code")
        #expect(fields["code"] == "4/0Abc+def")
        #expect(fields["code_verifier"] == "verifier-123")
        #expect(fields["redirect_uri"] == "http://127.0.0.1:5000/")
        #expect(fields["client_id"] == configuration.clientID)
        #expect(fields["client_secret"] == "desktop-secret")
    }

    @Test func リフレッシュでrefresh_tokenが返らなければ手元の値を引き継ぐ() async throws {
        let transport = StubTransport { _, _ in
            (200, json(["access_token": "at-2", "expires_in": 3600]))
        }
        let client = OAuthTokenClient(configuration: configuration, transport: transport)
        let old = OAuthTokens(
            accessToken: "at-1", refreshToken: "rt-1", expiresAt: .distantPast, scope: nil)
        let renewed = try await client.refresh(old)
        #expect(renewed.accessToken == "at-2")
        #expect(renewed.refreshToken == "rt-1")
        #expect(formFields(transport.requests[0])["grant_type"] == "refresh_token")
    }

    @Test func OAuthエラーを構造化して返す() async {
        let transport = StubTransport { _, _ in
            (400, json(["error": "invalid_grant", "error_description": "Token has been expired or revoked."]))
        }
        let client = OAuthTokenClient(configuration: configuration, transport: transport)
        let old = OAuthTokens(
            accessToken: "at", refreshToken: "rt", expiresAt: .distantPast, scope: nil)
        await #expect(
            throws: GooglePhotosError.oauth(
                error: "invalid_grant", description: "Token has been expired or revoked.")
        ) {
            _ = try await client.refresh(old)
        }
    }

    @Test func 期限の少し前から期限切れとみなす() {
        let now = Date(timeIntervalSince1970: 10_000)
        let tokens = OAuthTokens(
            accessToken: "a", refreshToken: nil, expiresAt: now.addingTimeInterval(30), scope: nil)
        #expect(tokens.isExpired(at: now))
        #expect(!tokens.isExpired(at: now, leeway: 0))
    }
}

@Suite("設定（クライアントID未設定なら無効）")
struct ConfigurationTests {
    @Test func 未設定や未展開のビルド変数は無効() {
        #expect(GooglePhotosConfiguration(clientID: nil) == nil)
        #expect(GooglePhotosConfiguration(clientID: "  ") == nil)
        #expect(GooglePhotosConfiguration(clientID: "$(GOOGLE_OAUTH_CLIENT_ID)") == nil)
        #expect(GooglePhotosConfiguration(infoDictionary: [:]) == nil)
        #expect(GooglePhotosConfiguration(infoDictionary: nil) == nil)
    }

    @Test func InfoPlistから読む() {
        let config = GooglePhotosConfiguration(infoDictionary: [
            "GooglePhotosClientID": " id.apps.googleusercontent.com ",
            "GooglePhotosClientSecret": "",
        ])
        #expect(config?.clientID == "id.apps.googleusercontent.com")
        #expect(config?.clientSecret == nil)
    }
}

@Suite("セッション（トークン保存・リフレッシュ）")
struct SessionTests {
    private let configuration = GooglePhotosConfiguration(clientID: "id")!

    @Test func 未接続ならnotSignedIn() async {
        let session = GooglePhotosSession(
            configuration: configuration, store: InMemoryTokenStore(),
            transport: StubTransport { _, _ in (500, Data()) })
        #expect(await session.hasStoredTokens() == false)
        await #expect(throws: GooglePhotosError.notSignedIn) {
            _ = try await session.accessToken(forceRefresh: false)
        }
    }

    @Test func 期限切れなら更新して保存する() async throws {
        let store = InMemoryTokenStore(
            OAuthTokens(accessToken: "old", refreshToken: "rt", expiresAt: .distantPast, scope: nil))
        let transport = StubTransport { _, _ in
            (200, json(["access_token": "new", "expires_in": 3600]))
        }
        let session = GooglePhotosSession(
            configuration: configuration, store: store, transport: transport)
        #expect(try await session.accessToken(forceRefresh: false) == "new")
        #expect(try store.load()?.accessToken == "new")
        #expect(try store.load()?.refreshToken == "rt")
        // 2回目は有効期限内なので通信しない
        #expect(try await session.accessToken(forceRefresh: false) == "new")
        #expect(transport.requests.count == 1)
    }

    @Test func リフレッシュトークンが無効なら未接続に戻す() async throws {
        let store = InMemoryTokenStore(
            OAuthTokens(accessToken: "old", refreshToken: "rt", expiresAt: .distantPast, scope: nil))
        let transport = StubTransport { _, _ in (400, json(["error": "invalid_grant"])) }
        let session = GooglePhotosSession(
            configuration: configuration, store: store, transport: transport)
        await #expect(throws: GooglePhotosError.notSignedIn) {
            _ = try await session.accessToken(forceRefresh: false)
        }
        #expect(try store.load() == nil)
    }

    @Test func 切断でトークンを失効させて削除する() async throws {
        let store = InMemoryTokenStore(
            OAuthTokens(accessToken: "at", refreshToken: "rt", expiresAt: .distantFuture, scope: nil))
        let transport = StubTransport { _, _ in (200, Data()) }
        let session = GooglePhotosSession(
            configuration: configuration, store: store, transport: transport)
        await session.signOut()
        #expect(try store.load() == nil)
        #expect(transport.requests.first?.url == GoogleOAuth.revocationEndpoint)
        #expect(formFields(transport.requests[0])["token"] == "rt")
    }
}

@Suite("ループバックのコールバック解釈")
struct LoopbackCallbackTests {
    @Test func codeとstateを受け取る() {
        let head = "GET /?state=s1&code=4%2F0Abc&scope=x HTTP/1.1\r\nHost: 127.0.0.1:5000\r\n\r\n"
        #expect(LoopbackCallbackParser.parse(requestHead: head, expectedState: "s1") == .code("4/0Abc"))
    }

    @Test func stateが違えば拒否する() {
        let head = "GET /?state=evil&code=abc HTTP/1.1\r\n"
        #expect(
            LoopbackCallbackParser.parse(requestHead: head, expectedState: "s1")
                == .failure(.stateMismatch))
    }

    @Test func 同意拒否を伝える() {
        let head = "GET /?error=access_denied&state=s1 HTTP/1.1\r\n"
        #expect(
            LoopbackCallbackParser.parse(requestHead: head, expectedState: "s1")
                == .failure(.authorizationDenied("access_denied")))
    }

    @Test func 関係ないリクエストは無視する() {
        #expect(
            LoopbackCallbackParser.parse(
                requestHead: "GET /favicon.ico HTTP/1.1\r\n", expectedState: "s1") == .ignored)
        #expect(LoopbackCallbackParser.parse(requestHead: "", expectedState: "s1") == .ignored)
    }
}
