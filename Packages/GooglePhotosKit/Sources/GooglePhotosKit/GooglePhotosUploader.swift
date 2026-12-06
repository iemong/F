import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

public struct UploadProgress: Sendable, Equatable {
    public var completed: Int
    public let total: Int

    public init(completed: Int, total: Int) {
        self.completed = completed
        self.total = total
    }
}

public struct UploadFailure: Sendable, Equatable {
    public let url: URL
    public let message: String
}

public struct UploadReport: Sendable, Equatable {
    public var uploaded: [URL] = []
    public var failures: [UploadFailure] = []
    public var cancelled = false

    public init() {}
}

/// 1件ぶんの mediaItems:batchCreate の結果
public struct BatchCreateOutcome: Sendable, Equatable {
    public let uploadToken: String
    /// nil なら成功
    public let errorMessage: String?
}

/// Photos Library API への原本アップロード。
///
/// 1. `POST /v1/uploads` にファイルのバイト列をそのまま送る（raw プロトコル）→ upload token
/// 2. `POST /v1/mediaItems:batchCreate` に upload token を最大50件ずつ渡してメディアを作る
///
/// 元ファイルは読むだけで、変換・再エンコード・メタデータ編集は一切しない
public struct GooglePhotosUploader: Sendable {
    public static let uploadEndpoint = URL(
        string: "https://photoslibrary.googleapis.com/v1/uploads")!
    public static let batchCreateEndpoint = URL(
        string: "https://photoslibrary.googleapis.com/v1/mediaItems:batchCreate")!
    /// batchCreate 1回あたりの上限（API 仕様）
    public static let batchCreateLimit = 50
    /// 写真1枚あたりの上限（API 仕様）
    public static let maxPhotoBytes = 200 * 1024 * 1024

    private let transport: any HTTPTransport
    private let tokens: any AccessTokenProvider
    private let readFile: @Sendable (URL) throws -> Data
    private let sleep: @Sendable (Duration) async throws -> Void
    private let maxRetries: Int

    public init(
        transport: any HTTPTransport,
        tokens: any AccessTokenProvider,
        readFile: @escaping @Sendable (URL) throws -> Data = { try Data(contentsOf: $0) },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        maxRetries: Int = 3
    ) {
        self.transport = transport
        self.tokens = tokens
        self.readFile = readFile
        self.sleep = sleep
        self.maxRetries = maxRetries
    }

    /// まとめてアップロードする。1件の失敗で全体を止めず、結果を件ごとに返す。
    /// `progress` はバイト送信が1件終わる（成功・失敗とも）ごとに呼ばれる
    public func upload(
        _ items: [UploadItem],
        progress: @escaping @Sendable (UploadProgress) async -> Void = { _ in }
    ) async -> UploadReport {
        var report = UploadReport()
        var state = UploadProgress(completed: 0, total: items.count)

        var start = 0
        while start < items.count {
            let chunk = items[start..<min(start + Self.batchCreateLimit, items.count)]
            start += chunk.count

            var pending: [(item: UploadItem, token: String)] = []
            for item in chunk {
                if Task.isCancelled {
                    report.cancelled = true
                    return report
                }
                do {
                    let token = try await uploadBytes(of: item)
                    pending.append((item, token))
                } catch is CancellationError {
                    report.cancelled = true
                    return report
                } catch {
                    report.failures.append(UploadFailure(url: item.url, message: Self.message(error)))
                }
                state.completed += 1
                await progress(state)
            }
            if pending.isEmpty { continue }
            if Task.isCancelled {
                report.cancelled = true
                return report
            }

            do {
                let outcomes = try await batchCreate(
                    pending.map { (uploadToken: $0.token, fileName: $0.item.fileName) })
                let byToken = Dictionary(
                    outcomes.map { ($0.uploadToken, $0) }, uniquingKeysWith: { first, _ in first })
                for (index, entry) in pending.enumerated() {
                    let outcome =
                        byToken[entry.token] ?? (index < outcomes.count ? outcomes[index] : nil)
                    if let outcome, outcome.errorMessage == nil {
                        report.uploaded.append(entry.item.url)
                    } else {
                        report.failures.append(
                            UploadFailure(
                                url: entry.item.url,
                                message: outcome?.errorMessage ?? "メディアの作成結果が返りませんでした"))
                    }
                }
            } catch is CancellationError {
                report.cancelled = true
                return report
            } catch {
                let message = Self.message(error)
                report.failures += pending.map { UploadFailure(url: $0.item.url, message: message) }
            }
        }
        return report
    }

    /// 1ファイルのバイト列を送り、upload token を受け取る
    public func uploadBytes(of item: UploadItem) async throws -> String {
        let data: Data
        do {
            data = try readFile(item.url)
        } catch {
            throw GooglePhotosError.fileUnreadable(item.fileName)
        }
        guard data.count <= Self.maxPhotoBytes else {
            throw GooglePhotosError.fileTooLarge(name: item.fileName, bytes: data.count)
        }
        var request = URLRequest(url: Self.uploadEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(item.kind.mimeType, forHTTPHeaderField: "X-Goog-Upload-Content-Type")
        request.setValue("raw", forHTTPHeaderField: "X-Goog-Upload-Protocol")
        request.httpBody = data
        request.timeoutInterval = 300

        let body = try await sendAuthorized(request)
        let token = String(decoding: body, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw GooglePhotosError.emptyUploadToken }
        return token
    }

    /// upload token からメディアを作る（最大50件）
    public func batchCreate(
        _ entries: [(uploadToken: String, fileName: String)]
    ) async throws -> [BatchCreateOutcome] {
        precondition(entries.count <= Self.batchCreateLimit)
        let payload = BatchCreateRequest(
            newMediaItems: entries.map {
                .init(simpleMediaItem: .init(uploadToken: $0.uploadToken, fileName: $0.fileName))
            })
        var request = URLRequest(url: Self.batchCreateEndpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)

        let body = try await sendAuthorized(request)
        guard let response = try? JSONDecoder().decode(BatchCreateResponse.self, from: body) else {
            throw GooglePhotosError.invalidResponse
        }
        return (response.newMediaItemResults ?? []).map { result in
            // 成功時の status は {"message": "Success"} のように code を持たない
            let code = result.status?.code ?? 0
            return BatchCreateOutcome(
                uploadToken: result.uploadToken ?? "",
                errorMessage: code == 0 ? nil : (result.status?.message ?? "code \(code)"))
        }
    }

    /// Bearer を付けて送る。401 は1回だけトークンを取り直し、429/5xx は指数バックオフで再試行
    private func sendAuthorized(_ base: URLRequest) async throws -> Data {
        var forceRefresh = false
        var attempt = 0
        while true {
            try Task.checkCancellation()
            var request = base
            let token = try await tokens.accessToken(forceRefresh: forceRefresh)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let (data, http) = try await transport.send(request)
            switch http.statusCode {
            case 200..<300:
                return data
            case 401 where !forceRefresh:
                forceRefresh = true
            case 429, 500..<600:
                guard attempt < maxRetries else {
                    throw Self.apiError(from: data, status: http.statusCode)
                }
                attempt += 1
                try await sleep(.milliseconds(500 << attempt))
            default:
                throw Self.apiError(from: data, status: http.statusCode)
            }
        }
    }

    static func apiError(from data: Data, status: Int) -> GooglePhotosError {
        if let body = try? JSONDecoder().decode(APIErrorResponse.self, from: data),
            let message = body.error.message
        {
            return .http(status: status, message: message)
        }
        return .http(status: status, message: String(decoding: data.prefix(512), as: UTF8.self))
    }

    static func message(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

struct BatchCreateRequest: Encodable {
    struct NewMediaItem: Encodable {
        let simpleMediaItem: SimpleMediaItem
    }
    struct SimpleMediaItem: Encodable {
        let uploadToken: String
        let fileName: String
    }
    let newMediaItems: [NewMediaItem]
}

struct BatchCreateResponse: Decodable {
    struct Result: Decodable {
        struct Status: Decodable {
            let code: Int?
            let message: String?
        }
        struct MediaItem: Decodable {
            let id: String?
        }
        let uploadToken: String?
        let status: Status?
        let mediaItem: MediaItem?
    }
    let newMediaItemResults: [Result]?
}

struct APIErrorResponse: Decodable {
    struct Body: Decodable {
        let message: String?
    }
    let error: Body
}
