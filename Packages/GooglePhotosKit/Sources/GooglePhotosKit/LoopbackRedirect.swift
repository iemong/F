import Foundation

#if canImport(Network)
    import Network
#endif

/// ループバックリダイレクト（http://127.0.0.1:<port>/）に届いた HTTP リクエストの解釈。
/// Google のデスクトップアプリ向けフローは、ブラウザがこのURLへ code と state を付けて戻ってくる
public enum LoopbackCallbackParser {
    public enum Outcome: Equatable, Sendable {
        /// 認可コードを受け取った（state 検証済み）
        case code(String)
        case failure(GooglePhotosError)
        /// コールバックではないリクエスト（favicon など）。無視して待ち続ける
        case ignored
    }

    /// `requestHead` は HTTP リクエストの先頭（"GET /?code=…&state=… HTTP/1.1" を含む）
    public static func parse(requestHead: String, expectedState: String) -> Outcome {
        guard let line = requestHead.split(whereSeparator: \.isNewline).first else {
            return .ignored
        }
        let parts = line.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET",
            let components = URLComponents(string: String(parts[1])),
            components.path == "/" || components.path.isEmpty
        else { return .ignored }

        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }

        if let error = value("error") {
            return .failure(.authorizationDenied(error))
        }
        guard let code = value("code") else { return .ignored }
        guard value("state") == expectedState else { return .failure(.stateMismatch) }
        return .code(code)
    }

    static func responseHTML(success: Bool) -> Data {
        let message =
            success
            ? "Google フォトとの接続が完了しました。このタブを閉じて F に戻ってください。"
            : "Google フォトとの接続に失敗しました。F に戻ってもう一度お試しください。"
        let body = """
            <!doctype html><html lang="ja"><head><meta charset="utf-8"><title>F</title></head>\
            <body style="font-family:-apple-system,sans-serif;padding:3em;">\
            <p>\(message)</p></body></html>
            """
        let bodyData = Data(body.utf8)
        let head =
            "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Content-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + bodyData
    }

    static let notFoundResponse = Data(
        "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
}

#if canImport(Network)
    /// 127.0.0.1 の空きポートで1回だけ認可コードを受け取る使い捨てHTTPサーバー。
    ///
    /// 可変状態はすべて `queue` 上でのみ触る（NWListener/NWConnection のコールバックも同じ
    /// キューで走らせる）。その契約のもとで `@unchecked Sendable`
    public final class LoopbackRedirectServer: @unchecked Sendable {
        private let queue = DispatchQueue(label: "F.GooglePhotosKit.loopback")
        private var listener: NWListener?
        private var expectedState = ""
        private var readyContinuation: CheckedContinuation<URL, any Error>?
        private var codeContinuation: CheckedContinuation<String, any Error>?
        private var pendingResult: Result<String, any Error>?
        private var finished = false

        public init() {}

        /// 待ち受けを開始し、リダイレクトURI（http://127.0.0.1:<port>/）を返す
        public func start(expectedState: String, timeout: Duration = .seconds(300)) async throws
            -> URL
        {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            parameters.acceptLocalOnly = true
            let listener = try NWListener(using: parameters)

            return try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    self.expectedState = expectedState
                    self.listener = listener
                    self.readyContinuation = continuation
                    listener.stateUpdateHandler = { [weak self] state in
                        self?.handleListenerState(state)
                    }
                    listener.newConnectionHandler = { [weak self] connection in
                        self?.handle(connection)
                    }
                    listener.start(queue: self.queue)
                    let seconds = Double(timeout.components.seconds)
                    self.queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
                        self?.finish(.failure(GooglePhotosError.authorizationTimedOut))
                    }
                }
            }
        }

        /// ブラウザからのリダイレクトを待つ。タスクがキャンセルされたら待ち受けも止める
        public func waitForCode() async throws -> String {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    queue.async {
                        if let result = self.pendingResult {
                            continuation.resume(with: result)
                        } else {
                            self.codeContinuation = continuation
                        }
                    }
                }
            } onCancel: {
                self.queue.async { self.finish(.failure(CancellationError())) }
            }
        }

        public func stop() {
            queue.async { self.finish(.failure(CancellationError())) }
        }

        private func handleListenerState(_ state: NWListener.State) {
            switch state {
            case .ready:
                guard let port = listener?.port?.rawValue,
                    let url = URL(string: "http://127.0.0.1:\(port)/")
                else {
                    failReady(GooglePhotosError.invalidResponse)
                    return
                }
                readyContinuation?.resume(returning: url)
                readyContinuation = nil
            case .failed(let error):
                failReady(error)
                finish(.failure(error))
            default:
                break
            }
        }

        private func failReady(_ error: any Error) {
            readyContinuation?.resume(throwing: error)
            readyContinuation = nil
        }

        private func handle(_ connection: NWConnection) {
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) {
                [weak self] data, _, _, _ in
                guard let self else {
                    connection.cancel()
                    return
                }
                let head = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                let outcome = LoopbackCallbackParser.parse(
                    requestHead: head, expectedState: self.expectedState)
                let response: Data
                switch outcome {
                case .ignored:
                    response = LoopbackCallbackParser.notFoundResponse
                case .code(let code):
                    response = LoopbackCallbackParser.responseHTML(success: true)
                    self.finish(.success(code))
                case .failure(let error):
                    response = LoopbackCallbackParser.responseHTML(success: false)
                    self.finish(.failure(error))
                }
                connection.send(
                    content: response,
                    completion: .contentProcessed { _ in connection.cancel() })
            }
        }

        /// 結果は最初の1回だけ確定させる
        private func finish(_ result: Result<String, any Error>) {
            guard !finished else { return }
            finished = true
            if case .failure(let error) = result { failReady(error) }
            if let continuation = codeContinuation {
                continuation.resume(with: result)
                codeContinuation = nil
            } else {
                pendingResult = result
            }
            // 応答の送信が終わるまで少し待ってから閉じる
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                self?.listener?.cancel()
                self?.listener = nil
            }
        }
    }
#endif
