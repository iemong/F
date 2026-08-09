import Foundation
import Testing

@testable import DNGKit

@Suite("ByteSource の pread 読み出し")
struct ByteSourceTests {
    /// 64KBブロック境界をまたぐ読み出しが壊れないことを見る。
    /// ByteSource はブロック単位でキャッシュするため、境界がバグの温床になる
    private func makeTemporaryFile(byteCount: Int) throws -> URL {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        for i in 0 ..< byteCount { bytes[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7) }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("bytesource-\(UUID().uuidString).bin")
        try Data(bytes).write(to: url)
        return url
    }

    @Test("ブロック境界をまたぐ u32 がメモリ経由と一致する")
    func acrossBlockBoundary() throws {
        let size = 200 * 1024
        let url = try makeTemporaryFile(byteCount: size)
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try Data(contentsOf: url)

        let fileSource = try #require(ByteSource(fileAt: url))
        defer { fileSource.close() }
        let memorySource = ByteSource(data: expected)

        let block = 64 * 1024
        // 境界の直前・直上・直後、および順序を前後させて再読み込みも試す
        let offsets = [
            0, 1, block - 4, block - 3, block - 1, block, block + 1,
            2 * block - 2, 2 * block, 3 * block - 1, size - 4, block - 2, 0,
        ]
        for offset in offsets {
            let fromFile = try ByteReader(source: fileSource, order: .little).u32(at: offset)
            let fromMemory = try ByteReader(source: memorySource, order: .little).u32(at: offset)
            #expect(fromFile == fromMemory, "offset \(offset) で不一致")
        }
    }

    @Test("大きな連続範囲の切り出しが一致する")
    func sliceParity() throws {
        let size = 200 * 1024
        let url = try makeTemporaryFile(byteCount: size)
        defer { try? FileManager.default.removeItem(at: url) }
        let expected = try Data(contentsOf: url)

        let source = try #require(ByteSource(fileAt: url))
        defer { source.close() }
        // ブロックをまたぐ長さ、ブロック内で完結する長さの両方
        for (offset, count) in [(0, 100 * 1024), (70_000, 80_000), (1024, 512)] {
            let got = try source.data(at: offset, count: count)
            #expect(got == expected.subdata(in: offset ..< offset + count))
        }
    }

    @Test("範囲外は outOfBounds を投げる")
    func outOfBounds() throws {
        let url = try makeTemporaryFile(byteCount: 1024)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = try #require(ByteSource(fileAt: url))
        defer { source.close() }

        #expect(throws: DNGError.self) { try source.data(at: 1020, count: 8) }
        #expect(throws: DNGError.self) { try source.data(at: -1, count: 4) }
        #expect(throws: DNGError.self) {
            try ByteReader(source: source, order: .little).u32(at: 1022)
        }
    }

    @Test("存在しないファイルは nil")
    func missingFile() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("does-not-exist-\(UUID().uuidString).bin")
        #expect(ByteSource(fileAt: url) == nil)
    }
}

@Suite("ファイル経由とメモリ経由のパース一致", .enabled(if: Fixtures.hasSamples))
struct StorageParityTests {
    /// pread 化でパース結果が変わっていないことを実機DNG全件で確認する。
    /// `init(contentsOf:)` は pread、`init(data:)` はメモリ経由の別実装を通る
    @Test("全サンプルでメタデータとプレビュー実体が一致する")
    func parity() throws {
        for url in try Fixtures.allDNGs() {
            let fromFile = try DNGFile(contentsOf: url)
            let fromMemory = try DNGFile(data: try Data(contentsOf: url))
            let name = url.lastPathComponent

            #expect(fromFile.byteOrder == fromMemory.byteOrder, "\(name): byteOrder")
            #expect(fromFile.model == fromMemory.model, "\(name): model")
            #expect(fromFile.orientation == fromMemory.orientation, "\(name): orientation")
            #expect(fromFile.previews == fromMemory.previews, "\(name): previews")
            #expect(fromFile.raw == fromMemory.raw, "\(name): raw")
            #expect(fromFile.capture == fromMemory.capture, "\(name): capture")
            #expect(fromFile.asShotNeutral == fromMemory.asShotNeutral, "\(name): asShotNeutral")
            #expect(fromFile.colorMatrix2 == fromMemory.colorMatrix2, "\(name): colorMatrix2")

            for preview in fromFile.previews {
                let a = fromFile.previewData(preview)
                let b = fromMemory.previewData(preview)
                #expect(a == b, "\(name): previewData \(preview.pixelSize)")
                #expect(a.count == preview.byteRange.count, "\(name): 切り出し長")
                #expect(a.prefix(2) == Data([0xFF, 0xD8]), "\(name): JPEG SOI")
            }

            #expect(fromFile.rawData() == fromMemory.rawData(), "\(name): rawData")
        }
    }
}
