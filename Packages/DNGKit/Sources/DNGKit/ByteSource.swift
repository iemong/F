import Foundation

/// DNG のバイト供給源。ファイル実体からは必要な範囲だけ pread で読む。
///
/// mmap を使わない理由: `Data(contentsOf:options:.mappedIfSafe)` は外部リムーバブル
/// ボリュームを「安全でない」と判定して mmap を拒否し、通常読み込みへフォールバックする。
/// SDカード上ではプレビュー79KBのために24MB全体を読んでいた（実測 383ms/枚 → pread 1.2ms/枚）。
/// `.alwaysMapped` でも直るがカードを抜かれた瞬間に SIGBUS になるため、pread を選ぶ。
///
/// DNGFile の init スコープ内でのみ生存するため Sendable 要件はない。
final class ByteSource {
    private static let blockSize = 64 * 1024
    /// M262 は IFD0(先頭4KB) と MakerNotes 内部IFD(26MB地点) を往復するため、
    /// 1スロットだと走査のたびに再pread になりうる。数スロット持てば往復しても当たる。
    /// なお SDカード上の実測では効果を確認できていない（同一条件でも3倍変動し、
    /// ByteSource を通らないデコード時間まで同率で動くため実装差が埋もれる）。
    /// 4スロットでも一時メモリは256KB／インスタンスなので、保険として持つ判断
    private static let blockSlots = 4

    let count: Int
    /// メモリ由来（テストや `DNGFile(data:)`）ならこちら。ファイル由来なら nil
    private let memory: Data?
    /// close 後に nil にする。deinit と明示 close の二重解放で、
    /// 並列に開かれた別ファイルの fd 番号を巻き添えにしないため
    private var descriptor: Int32?
    /// 先頭が最近使ったもの（LRU）。スロット数が小さいので線形探索で足りる
    private var blocks: [(start: Int, bytes: [UInt8])] = []

    init(data: Data) {
        memory = data
        descriptor = nil
        count = data.count
    }

    /// 開けなければ nil。閉じるのは `close()` の責務（init 完了後に呼ぶ）
    init?(fileAt url: URL) {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        var status = stat()
        guard fstat(fd, &status) == 0, status.st_size > 0 else {
            Darwin.close(fd)
            return nil
        }
        descriptor = fd
        memory = nil
        count = Int(status.st_size)
    }

    deinit { closeDescriptor() }

    func close() { closeDescriptor() }

    private func closeDescriptor() {
        if let fd = descriptor {
            descriptor = nil
            Darwin.close(fd)
        }
    }

    // MARK: - 読み出し

    /// 範囲の妥当性検査。オフセットは常にファイル先頭からの絶対位置
    private func checkBounds(offset: Int, size: Int) throws {
        guard offset >= 0, size >= 0, size <= count, offset <= count - size else {
            throw DNGError.outOfBounds(offset: offset, size: size)
        }
    }

    /// 小さな読み出し（IFD走査）。直近ブロックに収まればキャッシュから返す
    func withBytes<T>(
        at offset: Int, count size: Int,
        _ body: (UnsafeRawBufferPointer) throws -> T
    ) throws -> T {
        try checkBounds(offset: offset, size: size)
        if let memory {
            return try memory.withUnsafeBytes { buffer in
                try body(UnsafeRawBufferPointer(rebasing: buffer[offset ..< offset + size]))
            }
        }
        if let index = slotIndex(containing: offset, size: size) {
            return try withSlot(index, offset: offset, size: size, body)
        }
        // ブロックをまたぐ場合も、まず所属ブロックを読み直せば次から当たる
        try loadBlock(containing: offset)
        if let index = slotIndex(containing: offset, size: size) {
            return try withSlot(index, offset: offset, size: size, body)
        }
        // ブロック境界をまたぐ読み（u32 が4バイト境界で割れた場合など）は直接読む
        let exact = try read(offset: offset, size: size)
        return try exact.withUnsafeBytes(body)
    }

    /// 連続範囲のコピー。プレビューJPEGや raw ストリップのような大きい読み出しに使う
    func data(at offset: Int, count size: Int) throws -> Data {
        try checkBounds(offset: offset, size: size)
        if let memory {
            return memory.subdata(in: offset ..< offset + size)
        }
        if let index = slotIndex(containing: offset, size: size) {
            let slot = blocks[index]
            let local = offset - slot.start
            return Data(slot.bytes[local ..< local + size])
        }
        return try read(offset: offset, size: size)
    }

    /// 範囲を丸ごと含むスロットを探し、見つかれば最近使った位置へ繰り上げる
    private func slotIndex(containing offset: Int, size: Int) -> Int? {
        guard let index = blocks.firstIndex(where: {
            offset >= $0.start && offset + size <= $0.start + $0.bytes.count
        }) else { return nil }
        if index > 0 {
            let slot = blocks.remove(at: index)
            blocks.insert(slot, at: 0)
            return 0
        }
        return index
    }

    private func withSlot<T>(
        _ index: Int, offset: Int, size: Int,
        _ body: (UnsafeRawBufferPointer) throws -> T
    ) throws -> T {
        let slot = blocks[index]
        let local = offset - slot.start
        return try slot.bytes.withUnsafeBytes { buffer in
            try body(UnsafeRawBufferPointer(rebasing: buffer[local ..< local + size]))
        }
    }

    private func loadBlock(containing offset: Int) throws {
        let start = (offset / Self.blockSize) * Self.blockSize
        let size = min(Self.blockSize, count - start)
        guard size > 0 else { throw DNGError.outOfBounds(offset: offset, size: 0) }
        let loaded = try read(offset: start, size: size)
        blocks.insert((start: start, bytes: [UInt8](loaded)), at: 0)
        if blocks.count > Self.blockSlots { blocks.removeLast() }
    }

    /// pread はファイルオフセットを動かさないので、同じ fd を使い回しても状態が壊れない
    private func read(offset: Int, size: Int) throws -> Data {
        guard let descriptor else {
            throw DNGError.outOfBounds(offset: offset, size: size)
        }
        var buffer = [UInt8](repeating: 0, count: size)
        var got = 0
        while got < size {
            let n = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return pread(descriptor, base + got, size - got, off_t(offset + got))
            }
            // 0 は EOF、負値はエラー。どちらも境界外として扱う
            guard n > 0 else { throw DNGError.outOfBounds(offset: offset, size: size) }
            got += n
        }
        return Data(buffer)
    }
}
