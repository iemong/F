import AppCore
import CacheKit
import CoreGraphics
import DNGKit
import Foundation
import ImageIO

/// グリッド用サムネイル。CGImage は生成後不変利用の契約で @unchecked Sendable
struct ThumbImage: @unchecked Sendable {
    let cgImage: CGImage
    /// 表示時に適用する回転（度、時計回り）
    let rotationDegrees: Double

    var byteCost: Int { cgImage.width * cgImage.height * 4 }
}

private struct ThumbnailCacheKey: Hashable, Sendable {
    let url: URL
    let byteCount: Int
    let modifiedAt: TimeInterval
    /// 同じ写真でも解像度が違えば別物として持つ
    let maxPixelSize: Int

    init(url: URL, maxPixelSize: Int) {
        self.maxPixelSize = maxPixelSize
        self.url = url
        let values = try? url.resourceValues(forKeys: [
            .fileSizeKey, .contentModificationDateKey,
        ])
        byteCount = values?.fileSize ?? -1
        modifiedAt = values?.contentModificationDate?.timeIntervalSince1970 ?? -1
    }
}

/// DNGの埋め込みプレビューからサムネイルを生成しLRUキャッシュする。
/// ソースはIFD0サムネ or MakerNotesプレビュー（bestPreviewが機種差を吸収）
final class ThumbnailProvider: Sendable {
    private let cache = LRUByteCache<ThumbnailCacheKey, ThumbImage>(
        byteLimit: 320 * 1024 * 1024
    ) { $0.byteCost }

    func image(for url: URL, maxPixelSize: Int) async -> ThumbImage? {
        let key = ThumbnailCacheKey(url: url, maxPixelSize: maxPixelSize)
        return try? await cache.value(for: key) {
            try Task.checkCancellation()
            return try Self.makeThumbnail(for: url, maxPixelSize: maxPixelSize)
        }
    }

    /// 選別アシストの解析用。表示要求ではないので prefetch 経路（.utility）で取り、
    /// スクロールで発生する本要求（.userInitiated）に道を譲る。
    /// 結果はグリッドと同じキャッシュに入るので、後で表示するときは再デコードにならない
    func analysisImage(for url: URL) async -> ThumbImage? {
        // dHashは9×8、品質メトリクスは160×160に落とすので最小段で足りる
        let key = ThumbnailCacheKey(url: url, maxPixelSize: Self.minimumPixelSize)
        let task = await cache.prefetch(key: key) {
            try Task.checkCancellation()
            return try Self.makeThumbnail(for: url, maxPixelSize: Self.minimumPixelSize)
        }
        return try? await task.value
    }

    /// グリッドのセル寸法から生成解像度を決める。Retina(2x)を賄える最小の段を選ぶ。
    /// 段を粗くしてあるのは、スライダーを少し動かすたびに全再生成しないため
    static func pixelSize(forCellSize cellSize: CGFloat) -> Int {
        switch cellSize {
        case ..<180: minimumPixelSize
        case ..<320: 480
        default: 960
        }
    }

    /// 120ptセル×Retina2x をちょうど賄う。これ未満に落とすと拡大でぼやける
    static let minimumPixelSize = 240

    private static func makeThumbnail(for url: URL, maxPixelSize: Int) throws -> ThumbImage {
        if url.isJPEGFile {
            // 撮って出しJPGは原寸1枚しか持たないので、480pxが欲しくても18MPをデコードするしかない。
            // ペアDNGは同じ絵の小さいプレビューを内蔵しているのでそちらから作る
            // （SDカード実測 414ms → 15ms。画素差は実測0.26%で目視不可）
            if let dng = pairedDNG(of: url),
                let thumb = try? makeDNGThumbnail(for: dng, maxPixelSize: maxPixelSize)
            {
                return thumb
            }
            return try makeJPEGThumbnail(for: url, maxPixelSize: maxPixelSize)
        }
        return try makeDNGThumbnail(for: url, maxPixelSize: maxPixelSize)
    }

    /// 同名のDNG。JPGのほうが明確に新しい場合は別アプリで編集された可能性があるので使わない
    private static func pairedDNG(of url: URL) -> URL? {
        let base = url.deletingPathExtension()
        let fm = FileManager.default
        for ext in ["DNG", "dng"] {
            let candidate = base.appendingPathExtension(ext)
            guard fm.fileExists(atPath: candidate.path) else { continue }
            if let jpeg = modificationDate(of: url), let dng = modificationDate(of: candidate),
                jpeg > dng.addingTimeInterval(60)
            {
                return nil
            }
            return candidate
        }
        return nil
    }

    private static func modificationDate(of url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
    }

    private static func makeDNGThumbnail(for url: URL, maxPixelSize: Int) throws -> ThumbImage {
        let file = try DNGFile(contentsOf: url)
        // セルサイズ(~200pt=400px)を満たす最小のプレビューを選ぶ
        guard
            let preview = file.bestPreview(fitting: PixelSize(width: maxPixelSize, height: maxPixelSize))
                ?? file.largestPreview
        else { throw ImagePipelineError.undecodable("プレビューなし") }

        let data = file.previewData(preview)
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        else { throw ImagePipelineError.undecodable("サムネ生成失敗") }

        let rotation: Double =
            switch file.orientation {
            case .bottomRight: 180
            case .rightTop: 90
            case .leftBottom: 270
            default: 0
            }
        return ThumbImage(cgImage: thumbnail, rotationDegrees: rotation)
    }

    /// JPGはImageIOがExif orientationを織り込んでくれる（WithTransform）ので回転は0
    private static func makeJPEGThumbnail(for url: URL, maxPixelSize: Int) throws -> ThumbImage {
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        else { throw ImagePipelineError.undecodable("JPGサムネ生成失敗") }
        return ThumbImage(cgImage: thumbnail, rotationDegrees: 0)
    }
}

enum ThumbnailAnalysis {
    /// 9×8の輝度差から64bit dHashを作る。大規模モデルを使わない軽量な類似度補正。
    static func perceptualHash(of image: CGImage) -> UInt64? {
        let width = 9
        let height = 8
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.linearGray) else { return nil }
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        var hash: UInt64 = 0
        var bit = 0
        for y in 0 ..< height {
            for x in 0 ..< (width - 1) {
                if pixels[y * width + x] > pixels[y * width + x + 1] {
                    hash |= UInt64(1) << UInt64(bit)
                }
                bit += 1
            }
        }
        return hash
    }

    static func qualityMetrics(of image: CGImage) -> QualityMetrics? {
        let width = 160
        let height = 160
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.linearGray) else { return nil }
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return TechnicalQualityAnalyzer.analyze(luma: pixels, width: width, height: height)
    }
}

/// 将来Vision顔検出を追加する際の差し込み口。初期版では実装を注入しない。
protocol OptionalFaceAnalysisProviding {
    func faceCount(in thumbnail: CGImage) -> Int?
}

/// セルの `.task(id:)` 用。URLだけだと解像度を変えても再取得されない
struct ThumbnailRequest: Hashable, Sendable {
    let url: URL
    let maxPixelSize: Int
}
