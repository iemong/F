import Foundation
import Synchronization

@testable import GooglePhotosKit

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// 送られたリクエストを記録し、ハンドラが決めた応答を返すテスト用トランスポート
final class StubTransport: HTTPTransport {
    typealias Handler = @Sendable (URLRequest, Int) throws -> (Int, Data)

    private let handler: Handler
    private let recorded = Mutex<[URLRequest]>([])

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var requests: [URLRequest] { recorded.withLock { $0 } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let index = recorded.withLock { list in
            list.append(request)
            return list.count - 1
        }
        let (status, data) = try handler(request, index)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        return (data, response)
    }
}

struct FixedToken: AccessTokenProvider {
    let value: String
    func accessToken(forceRefresh: Bool) async throws -> String {
        forceRefresh ? value + "-refreshed" : value
    }
}

func formFields(_ request: URLRequest) -> [String: String] {
    let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
    var fields: [String: String] = [:]
    for pair in body.split(separator: "&") {
        let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
        let key = parts[0].removingPercentEncoding ?? parts[0]
        let value = parts.count > 1 ? (parts[1].removingPercentEncoding ?? parts[1]) : ""
        fields[key] = value
    }
    return fields
}

func json(_ object: Any) -> Data {
    try! JSONSerialization.data(withJSONObject: object)
}
