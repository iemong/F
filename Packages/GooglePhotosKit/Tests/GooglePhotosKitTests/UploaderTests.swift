import Foundation
import Synchronization
import Testing

@testable import GooglePhotosKit

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Suite("アップロード（raw → batchCreate）")
struct UploaderTests {
    private func makeFile(_ name: String, bytes: [UInt8]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GooglePhotosKit-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }

    @Test func 元ファイルのバイト列をそのまま送る() async throws {
        // TIFF/DNG のヘッダー風の任意バイト列（変換されていないことを確かめる）
        let original: [UInt8] = [0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00] + (0..<2048).map {
            UInt8($0 % 251)
        }
        let url = try makeFile("L1000001.DNG", bytes: original)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let before = try Data(contentsOf: url)

        let transport = StubTransport { _, _ in (200, Data("upload-token-1\n".utf8)) }
        let uploader = GooglePhotosUploader(transport: transport, tokens: FixedToken(value: "at"))
        let token = try await uploader.uploadBytes(of: UploadItem(url: url, kind: .dng))

        #expect(token == "upload-token-1")
        let request = try #require(transport.requests.first)
        #expect(request.url == GooglePhotosUploader.uploadEndpoint)
        #expect(request.httpMethod == "POST")
        #expect(request.httpBody == Data(original))
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/octet-stream")
        #expect(request.value(forHTTPHeaderField: "X-Goog-Upload-Protocol") == "raw")
        #expect(request.value(forHTTPHeaderField: "X-Goog-Upload-Content-Type") == "image/x-adobe-dng")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer at")
        // 元ファイルには触れていない
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func batchCreateは50件ずつに分け結果を件ごとに返す() async throws {
        let items = (0..<120).map { index in
            UploadItem(url: URL(fileURLWithPath: "/tmp/F/L\(index).DNG"), kind: .dng)
        }
        let batchSizes = Mutex<[Int]>([])
        let transport = StubTransport { request, _ in
            if request.url == GooglePhotosUploader.uploadEndpoint {
                let name = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                return (200, Data("tok-\(name)".utf8))
            }
            #expect(request.url == GooglePhotosUploader.batchCreateEndpoint)
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as! [String: Any]
            let newItems = body["newMediaItems"] as! [[String: Any]]
            batchSizes.withLock { $0.append(newItems.count) }
            let results: [[String: Any]] = newItems.map { entry in
                let simple = entry["simpleMediaItem"] as! [String: String]
                let token = simple["uploadToken"]!
                // L7.DNG だけサーバー側で失敗させる
                if simple["fileName"] == "L7.DNG" {
                    return ["uploadToken": token, "status": ["code": 3, "message": "Failed: invalid file"]]
                }
                return [
                    "uploadToken": token, "status": ["message": "Success"],
                    "mediaItem": ["id": "id-\(token)", "filename": simple["fileName"]!],
                ]
            }
            return (200, json(["newMediaItemResults": results]))
        }
        let uploader = GooglePhotosUploader(
            transport: transport, tokens: FixedToken(value: "at"),
            readFile: { Data($0.lastPathComponent.utf8) })
        let progressCount = Mutex(0)
        let report = await uploader.upload(items) { _ in progressCount.withLock { $0 += 1 } }

        #expect(batchSizes.withLock { $0 } == [50, 50, 20])
        #expect(report.uploaded.count == 119)
        #expect(report.failures.map(\.url.lastPathComponent) == ["L7.DNG"])
        #expect(report.failures.first?.message == "Failed: invalid file")
        #expect(progressCount.withLock { $0 } == 120)
        #expect(!report.cancelled)
    }

    @Test func 失敗した1件で全体を止めない() async throws {
        let items = ["A.DNG", "B.DNG"].map {
            UploadItem(url: URL(fileURLWithPath: "/tmp/F/\($0)"), kind: .dng)
        }
        let transport = StubTransport { request, _ in
            if request.url == GooglePhotosUploader.uploadEndpoint {
                let name = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                if name == "A.DNG" {
                    return (400, json(["error": ["code": 400, "message": "Bad file"]]))
                }
                return (200, Data("tok-B".utf8))
            }
            return (
                200,
                json([
                    "newMediaItemResults": [
                        ["uploadToken": "tok-B", "status": ["message": "Success"], "mediaItem": ["id": "1"]]
                    ]
                ])
            )
        }
        let uploader = GooglePhotosUploader(
            transport: transport, tokens: FixedToken(value: "at"),
            readFile: { Data($0.lastPathComponent.utf8) })
        let report = await uploader.upload(items)
        #expect(report.uploaded.map(\.lastPathComponent) == ["B.DNG"])
        #expect(report.failures.map(\.url.lastPathComponent) == ["A.DNG"])
        #expect(report.failures.first?.message == "HTTP 400: Bad file")
    }

    @Test func 認証切れは1回だけトークンを取り直して再送する() async throws {
        let transport = StubTransport { request, index in
            index == 0 ? (401, Data()) : (200, Data("tok".utf8))
        }
        let uploader = GooglePhotosUploader(
            transport: transport, tokens: FixedToken(value: "at"),
            readFile: { _ in Data([1, 2, 3]) })
        let token = try await uploader.uploadBytes(
            of: UploadItem(url: URL(fileURLWithPath: "/tmp/x.DNG"), kind: .dng))
        #expect(token == "tok")
        #expect(transport.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == [
            "Bearer at", "Bearer at-refreshed",
        ])
    }

    @Test func 混雑時はバックオフして再試行し上限で諦める() async throws {
        let transport = StubTransport { _, _ in (429, json(["error": ["message": "Quota"]])) }
        let sleeps = Mutex(0)
        let uploader = GooglePhotosUploader(
            transport: transport, tokens: FixedToken(value: "at"),
            readFile: { _ in Data([1]) },
            sleep: { _ in sleeps.withLock { $0 += 1 } },
            maxRetries: 2)
        await #expect(throws: GooglePhotosError.http(status: 429, message: "Quota")) {
            _ = try await uploader.uploadBytes(
                of: UploadItem(url: URL(fileURLWithPath: "/tmp/x.DNG"), kind: .dng))
        }
        #expect(transport.requests.count == 3)
        #expect(sleeps.withLock { $0 } == 2)
    }

    @Test func 上限超えのファイルは送らずに失敗にする() async throws {
        let transport = StubTransport { _, _ in (200, Data("tok".utf8)) }
        let uploader = GooglePhotosUploader(
            transport: transport, tokens: FixedToken(value: "at"),
            readFile: { _ in Data(count: GooglePhotosUploader.maxPhotoBytes + 1) })
        await #expect(throws: GooglePhotosError.self) {
            _ = try await uploader.uploadBytes(
                of: UploadItem(url: URL(fileURLWithPath: "/tmp/big.DNG"), kind: .dng))
        }
        #expect(transport.requests.isEmpty)
    }
}

@Suite("アップロード対象の選び方")
struct UploadPlannerTests {
    private let library = [
        "/p/L1.DNG", "/p/L1.JPG", "/p/L2.DNG", "/p/L3.DNG", "/p/L3.jpg", "/p/L3.xmp", "/p/M.mov",
    ].map { URL(fileURLWithPath: $0) }

    @Test func ペアの片方を選べば種類で絞って両方から拾う() {
        let targets = [URL(fileURLWithPath: "/p/L1.JPG"), URL(fileURLWithPath: "/p/L3.DNG")]
        let dng = UploadPlanner.makeItems(targets: targets, library: library, kinds: [.dng])
        #expect(dng.map(\.fileName) == ["L1.DNG", "L3.DNG"])
        let both = UploadPlanner.makeItems(targets: targets, library: library, kinds: [.dng, .jpeg])
        #expect(both.map(\.fileName) == ["L1.DNG", "L1.JPG", "L3.DNG", "L3.jpg"])
        #expect(both.map(\.kind.mimeType) == ["image/x-adobe-dng", "image/jpeg", "image/x-adobe-dng", "image/jpeg"])
    }

    @Test func 対象外の拡張子と重複は除く() {
        let targets = library + library
        let items = UploadPlanner.makeItems(targets: targets, library: library, kinds: [.dng, .jpeg])
        #expect(items.count == 5)
        #expect(!items.contains { $0.fileName.hasSuffix(".xmp") || $0.fileName.hasSuffix(".mov") })
    }
}
