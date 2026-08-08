import AppCore
import CoreGraphics
import DNGKit
import DecodeKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 撮って出しJPEGの書き出し。カメラが生成したJPEGを原寸で出す場合は画素を再エンコードせず、
/// メタデータだけ差し替えてコピーする（画質劣化ゼロ）。
/// 元のDNG/JPGには一切書き込まない
enum JPEGDeliverableExporter {
    static func export(
        _ item: JPEGExportPlanItem, settings: JPEGExportSettings, rating: Int
    ) -> JPEGExportOutcome {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: item.target.path) else { return .skippedExisting }

        // 埋め込み原寸JPEGの有無はDNGを開かないと分からない
        var dngFile: DNGFile?
        if let dng = item.dngSource {
            dngFile = try? DNGFile(contentsOf: dng)
        }
        let fullsizePreview = dngFile?.largestPreview.flatMap {
            $0.kind == .fullsize ? $0 : nil
        }
        guard
            let source = JPEGExportPlanner.resolveSource(
                for: item,
                hasEmbeddedFullSizeJPEG: fullsizePreview != nil,
                allowsAppRendered: settings.allowsAppRendered)
        else { return .skippedNoCameraJPEG }

        // 正立後の寸法で長辺上限を判定する
        guard let dimensions = uprightDimensions(of: source, dngFile: dngFile) else {
            return .failed
        }
        let fitted = JPEGExportPlanner.fittedSize(
            width: dimensions.width, height: dimensions.height, limit: settings.size)
        let resizes = fitted.width != dimensions.width || fitted.height != dimensions.height
        let reencode = JPEGExportPlanner.requiresReencode(
            source: source, resizes: resizes, metadata: settings.metadata)

        do {
            try fm.createDirectory(
                at: item.target.deletingLastPathComponent(),
                withIntermediateDirectories: true)
        } catch {
            return .failed
        }

        let staging = item.target.deletingLastPathComponent()
            .appendingPathComponent(".\(item.target.lastPathComponent).partial")
        try? fm.removeItem(at: staging)

        let succeeded: Bool
        if reencode {
            succeeded = writeReencoded(
                source: source, dngFile: dngFile, to: staging,
                longEdge: max(fitted.width, fitted.height),
                resizes: resizes, settings: settings, rating: rating)
        } else {
            succeeded = writeWithoutReencoding(
                source: source, dngFile: dngFile, to: staging,
                settings: settings, rating: rating)
        }
        guard succeeded else {
            try? fm.removeItem(at: staging)
            return .failed
        }
        do {
            try fm.moveItem(at: staging, to: item.target)
        } catch {
            try? fm.removeItem(at: staging)
            return .failed
        }
        return .written(cameraRendered: source.isCameraRendered, reencoded: reencode)
    }

    // MARK: - 元データの寸法

    private static func uprightDimensions(
        of source: JPEGExportSource, dngFile: DNGFile?
    ) -> (width: Int, height: Int)? {
        let stored: (width: Int, height: Int)
        let orientation: Orientation
        switch source {
        case .pairedFile(let url):
            guard let properties = jpegProperties(ofFileAt: url),
                let size = properties.pixelSize
            else { return nil }
            stored = (size.width, size.height)
            orientation = properties.orientation
        case .embeddedFullSize:
            guard let file = dngFile, let preview = file.largestPreview
            else { return nil }
            stored = (preview.pixelSize.width, preview.pixelSize.height)
            orientation = file.orientation
        case .appRendered:
            guard let file = dngFile, let raw = file.raw else { return nil }
            stored = (raw.pixelSize.width, raw.pixelSize.height)
            orientation = file.orientation
        }
        return orientation.swapsDimensions
            ? (stored.height, stored.width) : stored
    }

    // MARK: - 再エンコードなしの書き出し

    /// カメラJPEGの画素をそのまま残し、Orientation とメタデータだけ整えて書き出す
    private static func writeWithoutReencoding(
        source: JPEGExportSource, dngFile: DNGFile?, to target: URL,
        settings: JPEGExportSettings, rating: Int
    ) -> Bool {
        let data: Data
        let orientation: Orientation
        switch source {
        case .pairedFile(let url):
            guard let loaded = try? Data(contentsOf: url, options: [.mappedIfSafe])
            else { return false }
            data = loaded
            orientation = jpegProperties(of: loaded)?.orientation ?? .topLeft
        case .embeddedFullSize:
            guard let file = dngFile, let preview = file.largestPreview
            else { return false }
            data = file.previewData(preview)
            orientation = file.orientation
        case .appRendered:
            return false
        }

        // 埋め込みJPEG（Q3のJpgFromRaw）はExifを持たないので、DNGが持つ撮影情報を載せる。
        // ペアJPGは元ファイルのExifがそのまま残るので合成しない
        let synthesizes =
            settings.metadata.keepsCaptureInfo && !source.isPairedFile
        guard let imageSource = CGImageSourceCreateWithData(data as CFData, nil),
            let destination = CGImageDestinationCreateWithURL(
                target as CFURL, UTType.jpeg.identifier as CFString, 1, nil),
            let metadata = losslessMetadata(
                orientation: orientation,
                rating: settings.embedsRating ? rating : 0,
                capture: synthesizes ? dngFile : nil)
        else { return false }

        var options: [CFString: Any] = [
            kCGImageDestinationMetadata: metadata,
            // 元のExifを残したうえで、上で作ったタグだけ差し替える
            kCGImageDestinationMergeMetadata: true,
        ]
        if !settings.metadata.keepsLocation {
            options[kCGImageMetadataShouldExcludeGPS] = true
        }
        return CGImageDestinationCopyImageSource(
            destination, imageSource, options as CFDictionary, nil)
    }

    // MARK: - 再エンコードする書き出し

    private static func writeReencoded(
        source: JPEGExportSource, dngFile: DNGFile?, to target: URL,
        longEdge: Int, resizes: Bool,
        settings: JPEGExportSettings, rating: Int
    ) -> Bool {
        guard
            let upright = uprightImage(
                source: source, dngFile: dngFile,
                longEdge: resizes ? longEdge : nil)
        else { return false }

        guard
            let destination = CGImageDestinationCreateWithURL(
                target as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }

        var properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: settings.quality,
            // 画素を正立させたので Orientation は常に 1
            kCGImagePropertyOrientation: Orientation.topLeft.rawValue,
        ]
        if settings.metadata.keepsCaptureInfo {
            let captureProperties: [CFString: Any] =
                switch source {
                case .pairedFile(let url):
                    inheritedProperties(
                        ofFileAt: url, keepsLocation: settings.metadata.keepsLocation)
                case .embeddedFullSize, .appRendered:
                    dngFile.map(synthesizedProperties) ?? [:]
                }
            properties.merge(captureProperties) { _, new in new }
        }
        if settings.embedsRating, rating > 0 {
            properties[kCGImagePropertyIPTCDictionary] =
                [kCGImagePropertyIPTCStarRating: rating] as [CFString: Any]
        }
        CGImageDestinationAddImage(destination, upright, properties as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    /// Orientation を焼き込んだ画素。longEdge 指定時は縮小デコードする
    private static func uprightImage(
        source: JPEGExportSource, dngFile: DNGFile?, longEdge: Int?
    ) -> CGImage? {
        switch source {
        case .pairedFile(let url):
            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe])
            else { return nil }
            let orientation = jpegProperties(of: data)?.orientation ?? .topLeft
            guard let decoded = decodeJPEG(data, longEdge: longEdge) else { return nil }
            return uprighted(decoded, orientation)
        case .embeddedFullSize:
            guard let file = dngFile, let preview = file.largestPreview,
                let decoded = decodeJPEG(file.previewData(preview), longEdge: longEdge)
            else { return nil }
            return uprighted(decoded, file.orientation)
        case .appRendered:
            guard let file = dngFile,
                let rendered = try? DNGDecoder.fullSizeImage(from: file),
                let decoded = makeCGImage(rendered)
            else { return nil }
            guard let upright = uprighted(decoded, file.orientation) else { return nil }
            guard let longEdge else { return upright }
            return scaled(upright, longEdge: longEdge)
        }
    }

    // MARK: - 画素の変換

    /// Orientation をテクスチャに焼かない表示経路とは違い、書き出しでは画素へ焼き込む。
    /// 変換行列は「恒等変換で元画像が再現される」座標系を基準に組む
    private static func uprighted(_ image: CGImage, _ orientation: Orientation) -> CGImage? {
        guard orientation != .topLeft else { return image }
        let width = image.width
        let height = image.height
        let outputWidth = orientation.swapsDimensions ? height : width
        let outputHeight = orientation.swapsDimensions ? width : height
        let w = CGFloat(width)
        let h = CGFloat(height)
        let transform: CGAffineTransform =
            switch orientation {
            case .topLeft: .identity
            case .topRight: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
            case .bottomRight: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
            case .bottomLeft: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
            case .leftTop: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
            case .rightTop: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
            case .rightBottom: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
            case .leftBottom: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
            }
        guard
            let context = makeContext(
                width: outputWidth, height: outputHeight, like: image)
        else { return nil }
        context.concatenate(transform)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }

    private static func scaled(_ image: CGImage, longEdge: Int) -> CGImage? {
        let stored = max(image.width, image.height)
        guard stored > longEdge, stored > 0 else { return image }
        let scale = Double(longEdge) / Double(stored)
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = makeContext(width: width, height: height, like: image)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// 元画像の色空間を保つ（Q3のJPEGがsRGB以外でも書き出しで狭めない）。
    /// RGB以外や不明な場合はsRGBへ落とす
    private static func makeContext(
        width: Int, height: Int, like image: CGImage
    ) -> CGContext? {
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue
        if let space = image.colorSpace, space.model == .rgb,
            let context = CGContext(
                data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: bitmapInfo)
        {
            return context
        }
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
            bitmapInfo: bitmapInfo)
    }

    private static func makeCGImage(_ image: RGBA8Image) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: Data(image.pixels) as CFData)
        else { return nil }
        return CGImage(
            width: image.width, height: image.height,
            bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: image.width * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.noneSkipLast.rawValue
                    | CGBitmapInfo.byteOrder32Big.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false,
            intent: .defaultIntent)
    }

    /// Orientation はここでは適用しない（uprighted が焼き込む）
    private static func decodeJPEG(_ data: Data, longEdge: Int?) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        guard let longEdge else {
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: longEdge,
                kCGImageSourceCreateThumbnailWithTransform: false,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }

    // MARK: - メタデータ

    /// ペアJPGを作り直すときは元ファイルのExif/TIFF/IPTCを引き継ぐ
    private static func inheritedProperties(
        ofFileAt url: URL, keepsLocation: Bool
    ) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any]
        else { return [:] }
        var inherited: [CFString: Any] = [:]
        for key in [
            kCGImagePropertyExifDictionary,
            kCGImagePropertyExifAuxDictionary,
            kCGImagePropertyTIFFDictionary,
            kCGImagePropertyIPTCDictionary,
        ] where all[key] != nil {
            inherited[key] = all[key]
        }
        if keepsLocation, let gps = all[kCGImagePropertyGPSDictionary] {
            inherited[kCGImagePropertyGPSDictionary] = gps
        }
        return inherited
    }

    /// DNG由来の画像にはExifが無いため、DNGKitが読んだ撮影情報から組み立てる
    private static func synthesizedProperties(_ file: DNGFile) -> [CFString: Any] {
        var grouped: [CFString: [CFString: Any]] = [:]
        for (dictionary, property, value) in captureFields(
            of: file, rationalsAsStrings: false)
        {
            grouped[dictionary, default: [:]][property] = value
        }
        return grouped.mapValues { $0 as Any }
    }

    /// 再エンコードなしの書き出しで差し替えるメタデータ。
    /// ImageIO は kCGImageDestinationOrientation を kCGImageDestinationMetadata /
    /// ShouldExcludeGPS と併用できないため、Orientation もこのメタデータへ入れる。
    /// 埋め込みJPEG（Q3のJpgFromRaw）はExifを持たないので、Orientationは必ず書く
    private static func losslessMetadata(
        orientation: Orientation, rating: Int, capture dngFile: DNGFile?
    ) -> CGImageMetadata? {
        let metadata = CGImageMetadataCreateMutable()
        guard
            let orientationTag = CGImageMetadataTagCreate(
                "http://ns.adobe.com/tiff/1.0/" as CFString,
                "tiff" as CFString,
                "Orientation" as CFString,
                .default,
                orientation.rawValue as CFNumber),
            CGImageMetadataSetTagWithPath(
                metadata, nil, "tiff:Orientation" as CFString, orientationTag)
        else { return nil }

        if let dngFile {
            // CGImageProperty のキーから対応するXMPタグへ書いてもらう
            for (dictionary, property, value) in captureFields(
                of: dngFile, rationalsAsStrings: true)
            {
                CGImageMetadataSetValueMatchingImageProperty(
                    metadata, dictionary, property, value as CFTypeRef)
            }
        }

        guard rating > 0 else { return metadata }
        // Lightroom / Capture One が読む xmp:Rating
        guard
            let ratingTag = CGImageMetadataTagCreate(
                "http://ns.adobe.com/xap/1.0/" as CFString,
                "xmp" as CFString,
                "Rating" as CFString,
                .string,
                String(rating) as CFString),
            CGImageMetadataSetTagWithPath(
                metadata, nil, "xmp:Rating" as CFString, ratingTag)
        else { return nil }
        return metadata
    }

    /// DNGKitが読んだ撮影情報を (辞書キー, プロパティキー, 値) の並びで返す。
    /// XMP（CGImageMetadata）へ書くときは rational を "1/50" 形式の文字列にしないと
    /// 値が壊れるため、経路に応じて表現を切り替える
    private static func captureFields(of file: DNGFile, rationalsAsStrings: Bool)
        -> [(CFString, CFString, Any)]
    {
        let capture = file.capture
        func rational(_ value: Double) -> Any {
            rationalsAsStrings ? rationalString(value) : value
        }
        var fields: [(CFString, CFString, Any)] = []
        if let value = capture.exposureTimeSeconds {
            fields.append(
                (
                    kCGImagePropertyExifDictionary, kCGImagePropertyExifExposureTime,
                    rational(value)
                ))
        }
        if let value = capture.fNumber {
            fields.append(
                (
                    kCGImagePropertyExifDictionary, kCGImagePropertyExifFNumber,
                    rational(value)
                ))
        }
        if let value = capture.iso {
            fields.append(
                (
                    kCGImagePropertyExifDictionary,
                    kCGImagePropertyExifISOSpeedRatings, [value]
                ))
        }
        if let value = capture.focalLengthMM {
            fields.append(
                (
                    kCGImagePropertyExifDictionary, kCGImagePropertyExifFocalLength,
                    rational(value)
                ))
        }
        if let value = capture.lensModel {
            fields.append(
                (kCGImagePropertyExifDictionary, kCGImagePropertyExifLensModel, value))
        }
        if let value = capture.dateTimeOriginal {
            fields.append(
                (
                    kCGImagePropertyExifDictionary,
                    kCGImagePropertyExifDateTimeOriginal, value
                ))
        }
        if let value = capture.exposureBiasEV {
            fields.append(
                (
                    kCGImagePropertyExifDictionary,
                    kCGImagePropertyExifExposureBiasValue, rational(value)
                ))
        }
        if let model = file.model {
            fields.append(
                (kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFModel, model))
        }
        return fields
    }

    /// XMPのrational表現（"1/50" や "17/10"）。1未満は分子1の分数に寄せる
    private static func rationalString(_ value: Double) -> String {
        if value > 0, value < 1 {
            let denominator = (1 / value).rounded()
            if denominator >= 1, denominator <= 1_000_000 {
                return "1/\(Int(denominator))"
            }
        }
        for denominator in [1, 10, 100, 1000] {
            let numerator = value * Double(denominator)
            if abs(numerator - numerator.rounded()) < 1e-6 {
                return "\(Int(numerator.rounded()))/\(denominator)"
            }
        }
        return "\(Int((value * 1000).rounded()))/1000"
    }

    private static func jpegProperties(ofFileAt url: URL)
        -> (orientation: Orientation, pixelSize: PixelSize?)?
    {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return properties(from: source)
    }

    private static func jpegProperties(of data: Data)
        -> (orientation: Orientation, pixelSize: PixelSize?)?
    {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return properties(from: source)
    }

    private static func properties(from source: CGImageSource)
        -> (orientation: Orientation, pixelSize: PixelSize?)?
    {
        guard
            let all = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any]
        else { return nil }
        let orientation =
            (all[kCGImagePropertyOrientation] as? UInt32)
            .flatMap { Orientation(rawValue: UInt16(clamping: $0)) } ?? .topLeft
        var pixelSize: PixelSize?
        if let width = all[kCGImagePropertyPixelWidth] as? Int,
            let height = all[kCGImagePropertyPixelHeight] as? Int
        {
            pixelSize = PixelSize(width: width, height: height)
        }
        return (orientation, pixelSize)
    }
}
