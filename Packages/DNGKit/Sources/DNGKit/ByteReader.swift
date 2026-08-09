import Foundation

/// 境界チェック付きのエンディアン対応リーダー。オフセットは常にファイル先頭からの絶対位置。
/// 実体の読み出しは `ByteSource` が担い、ファイル由来なら必要な範囲だけ pread する
struct ByteReader {
    let source: ByteSource
    let order: ByteOrder

    init(source: ByteSource, order: ByteOrder) {
        self.source = source
        self.order = order
    }

    init(data: Data, order: ByteOrder) {
        self.init(source: ByteSource(data: data), order: order)
    }

    var count: Int { source.count }

    func u8(at offset: Int) throws -> UInt8 {
        try source.withBytes(at: offset, count: 1) { $0.loadUnaligned(as: UInt8.self) }
    }

    func u16(at offset: Int) throws -> UInt16 {
        let raw = try source.withBytes(at: offset, count: 2) {
            $0.loadUnaligned(as: UInt16.self)
        }
        return order == .little ? UInt16(littleEndian: raw) : UInt16(bigEndian: raw)
    }

    func u32(at offset: Int) throws -> UInt32 {
        let raw = try source.withBytes(at: offset, count: 4) {
            $0.loadUnaligned(as: UInt32.self)
        }
        return order == .little ? UInt32(littleEndian: raw) : UInt32(bigEndian: raw)
    }

    func slice(at offset: Int, count: Int) throws -> Data {
        try source.data(at: offset, count: count)
    }

    func withFlippedOrder() -> ByteReader {
        ByteReader(source: source, order: order == .little ? .big : .little)
    }
}
