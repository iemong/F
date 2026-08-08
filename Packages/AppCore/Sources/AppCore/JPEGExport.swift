import Foundation

/// JPEG書き出しの元データ。「カメラが描いた絵」を最優先する。
/// Fは現像しないので、Fが自前デコードした絵は別カテゴリとして扱う
public enum JPEGExportSource: Sendable, Equatable {
    /// RAW+JPEG撮影のペアJPG。カメラの撮って出しそのもの
    case pairedFile(URL)
    /// DNG内の原寸級埋め込みJPEG（Q3のJpgFromRaw）。これもカメラの撮って出し
    case embeddedFullSize(dng: URL)
    /// Fが自前デコードして描いた絵（M262でペアJPGが無い場合）。カメラの絵ではない
    case appRendered(dng: URL)

    /// カメラが生成したJPEGをそのまま元データにしているか
    public var isCameraRendered: Bool {
        switch self {
        case .pairedFile, .embeddedFullSize: true
        case .appRendered: false
        }
    }

    /// 元データが独立したJPGファイルか（Exifを既に持っているため合成しなくてよい）
    public var isPairedFile: Bool {
        if case .pairedFile = self { return true }
        return false
    }
}

/// 出力する長辺の上限。原寸より大きくは書き出さない（拡大しない）
public enum JPEGExportSizeLimit: Sendable, Equatable, Hashable {
    case original
    case longEdge(Int)
}

/// 書き出すJPEGへ引き継ぐメタデータの範囲
public enum JPEGMetadataPolicy: String, CaseIterable, Sendable {
    /// 撮影情報をそのまま引き継ぐ
    case keepAll
    /// 撮影情報は引き継ぐが位置情報だけ落とす
    case stripLocation
    /// メタデータを一切付けない
    case stripAll

    public var keepsCaptureInfo: Bool { self != .stripAll }
    public var keepsLocation: Bool { self == .keepAll }
}

/// 出力ファイル名の付け方
public enum JPEGNameStyle: String, CaseIterable, Sendable {
    /// 元の名前のまま（L1007057.jpg）
    case originalName
    /// 接頭辞＋連番（tokyo_0001.jpg）
    case prefixSequence
    /// 接頭辞＋元の名前（tokyo_L1007057.jpg）
    case prefixedOriginalName
}

public struct JPEGExportSettings: Sendable, Equatable {
    /// カメラJPEGが無い写真をFの描画で代替して書き出すか。
    /// falseなら「カメラが描いた絵」だけを書き出す（M262のペア無しはスキップ）
    public var allowsAppRendered: Bool
    public var size: JPEGExportSizeLimit
    /// 0.3...1.0。再エンコードが必要な場合のみ使う
    public var quality: Double
    public var metadata: JPEGMetadataPolicy
    /// レートを★（IPTC StarRating）としてJPEGへ埋め込むか
    public var embedsRating: Bool
    public var nameStyle: JPEGNameStyle
    public var namePrefix: String
    /// 再帰フォルダの相対構造を出力先でも維持するか
    public var keepsFolderStructure: Bool

    public init(
        allowsAppRendered: Bool = false,
        size: JPEGExportSizeLimit = .original,
        quality: Double = 0.9,
        metadata: JPEGMetadataPolicy = .keepAll,
        embedsRating: Bool = true,
        nameStyle: JPEGNameStyle = .originalName,
        namePrefix: String = "",
        keepsFolderStructure: Bool = true
    ) {
        self.allowsAppRendered = allowsAppRendered
        self.size = size
        self.quality = min(1.0, max(0.3, quality))
        self.metadata = metadata
        self.embedsRating = embedsRating
        self.nameStyle = nameStyle
        self.namePrefix = namePrefix
        self.keepsFolderStructure = keepsFolderStructure
    }
}

/// 1ショット分の書き出し計画。DNG＋JPGペアは1件にまとめる
public struct JPEGExportPlanItem: Sendable, Equatable {
    /// 元DNG（DNGが見つかった場合）
    public let dngSource: URL?
    /// 同名のJPG（RAW+JPEG撮影のペア。対象内か同フォルダにあれば）
    public let pairedJPEGSource: URL?
    /// レート参照やログに使う代表URL
    public let representativeSource: URL
    public let target: URL
    public let conflict: Bool

    public init(
        dngSource: URL?,
        pairedJPEGSource: URL?,
        representativeSource: URL,
        target: URL,
        conflict: Bool
    ) {
        self.dngSource = dngSource
        self.pairedJPEGSource = pairedJPEGSource
        self.representativeSource = representativeSource
        self.target = target
        self.conflict = conflict
    }
}

public struct JPEGExportPlan: Sendable, Equatable {
    public let items: [JPEGExportPlanItem]

    public init(items: [JPEGExportPlanItem]) {
        self.items = items
    }

    public var conflictCount: Int { items.count(where: \.conflict) }
}

public enum JPEGExportOutcome: Sendable, Equatable {
    /// 書き出し成功。cameraRendered=false はFが自前デコードした絵
    case written(cameraRendered: Bool, reencoded: Bool)
    case skippedExisting
    /// カメラJPEGを持たず、Fの描画も許可されていない（M262でペアJPG無し）
    case skippedNoCameraJPEG
    case failed
}

public struct JPEGExportResult: Sendable, Equatable {
    public var written = 0
    /// うち画素を再エンコードせずに書き出せた件数
    public var lossless = 0
    /// うちカメラJPEGが無くFの描画で書き出した件数
    public var appRendered = 0
    public var skippedExisting = 0
    public var skippedNoCameraJPEG = 0
    public var failed = 0

    public init() {}

    public mutating func record(_ outcome: JPEGExportOutcome) {
        switch outcome {
        case .written(let cameraRendered, let reencoded):
            written += 1
            if !reencoded { lossless += 1 }
            if !cameraRendered { appRendered += 1 }
        case .skippedExisting: skippedExisting += 1
        case .skippedNoCameraJPEG: skippedNoCameraJPEG += 1
        case .failed: failed += 1
        }
    }
}

/// 撮って出しJPEG書き出しの計画と方針決定。画素に触らない純粋ロジックだけを置く
/// （実際のデコード・エンコードはアプリ側が担当する）
public enum JPEGExportPlanner {
    private static let jpegExtensions: Set<String> = ["jpg", "jpeg"]

    /// 対象URL群を1ショット1件へまとめ、出力先URLを決める。
    /// ペアJPGが対象に含まれていなくても、同フォルダに同名JPGがあれば元データ候補として拾う
    public static func makePlan(
        sources: [URL],
        sourceRoot: URL,
        destination: URL,
        settings: JPEGExportSettings,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> JPEGExportPlan {
        let grouped = Dictionary(grouping: sources) {
            $0.standardizedFileURL.deletingPathExtension().path
        }
        let shots = grouped.keys.sorted()

        var items: [JPEGExportPlanItem] = []
        items.reserveCapacity(shots.count)
        // フォルダ構造を維持しない設定では、別サブフォルダの同名ショットが同じ出力名になる。
        // 選んだ写真を無言で1枚落とさないよう、計画内で連番サフィックスを付けて回避する
        var usedTargets = Set<String>()
        for (offset, key) in shots.enumerated() {
            let members = grouped[key]!.sorted { $0.path < $1.path }
            let dng = members.first { !isJPEG($0) }
            let paired = members.first { isJPEG($0) }
                ?? dng.flatMap { siblingJPEG(of: $0, fileExists: fileExists) }
            let representative = dng ?? members[0]
            let target = disambiguated(
                targetURL(
                    forShot: representative,
                    sourceRoot: sourceRoot,
                    destination: destination,
                    sequence: offset + 1,
                    settings: settings),
                used: &usedTargets)
            items.append(
                JPEGExportPlanItem(
                    dngSource: dng,
                    pairedJPEGSource: paired,
                    representativeSource: representative,
                    target: target,
                    conflict: fileExists(target)))
        }
        return JPEGExportPlan(items: items)
    }

    /// 計画内で出力先が重複しないようにする。重複したら `_2`, `_3` … を付ける。
    /// 出力先に既にあるファイルは従来どおり上書きせずスキップ扱いなので、ここでは避けない
    static func disambiguated(_ target: URL, used: inout Set<String>) -> URL {
        if used.insert(target.standardizedFileURL.path).inserted { return target }
        let directory = target.deletingLastPathComponent()
        let base = target.deletingPathExtension().lastPathComponent
        let pathExtension = target.pathExtension
        var index = 2
        while true {
            let candidate = directory
                .appendingPathComponent("\(base)_\(index)")
                .appendingPathExtension(pathExtension)
            if used.insert(candidate.standardizedFileURL.path).inserted {
                return candidate
            }
            index += 1
        }
    }

    /// 元データを決める。カメラJPEG（ペア → 埋め込み原寸）を優先し、
    /// どちらも無い場合は設定が許可したときだけFの描画へ落とす。
    /// 埋め込み原寸JPEGの有無はDNGを開かないと分からないため、呼び出し側が事実を渡す
    public static func resolveSource(
        for item: JPEGExportPlanItem,
        hasEmbeddedFullSizeJPEG: Bool,
        allowsAppRendered: Bool
    ) -> JPEGExportSource? {
        if let paired = item.pairedJPEGSource {
            return .pairedFile(paired)
        }
        guard let dng = item.dngSource else { return nil }
        if hasEmbeddedFullSizeJPEG {
            return .embeddedFullSize(dng: dng)
        }
        return allowsAppRendered ? .appRendered(dng: dng) : nil
    }

    /// 長辺上限に収めた寸法。原寸以下なら何もしない（拡大しない）。
    /// width/height には正立させた後の寸法を渡す
    public static func fittedSize(
        width: Int, height: Int, limit: JPEGExportSizeLimit
    ) -> (width: Int, height: Int) {
        guard case .longEdge(let maxEdge) = limit, maxEdge > 0 else {
            return (width, height)
        }
        let longEdge = max(width, height)
        guard longEdge > maxEdge else { return (width, height) }
        let scale = Double(maxEdge) / Double(longEdge)
        return (
            max(1, Int((Double(width) * scale).rounded())),
            max(1, Int((Double(height) * scale).rounded()))
        )
    }

    /// 再エンコードが必要か。カメラJPEGを原寸で出すなら不要で、
    /// メタデータの差し替えだけで画質劣化ゼロのまま書き出せる。
    /// メタデータを全て除く場合はExifを持たない画像として作り直すため再エンコードする
    public static func requiresReencode(
        source: JPEGExportSource, resizes: Bool, metadata: JPEGMetadataPolicy
    ) -> Bool {
        guard source.isCameraRendered else { return true }
        return resizes || metadata == .stripAll
    }

    static func isJPEG(_ url: URL) -> Bool {
        jpegExtensions.contains(url.pathExtension.lowercased())
    }

    /// 同フォルダにある同名JPG。RAW+JPEG撮影のペアを拾うために使う
    static func siblingJPEG(of url: URL, fileExists: (URL) -> Bool) -> URL? {
        let base = url.deletingPathExtension()
        for ext in ["JPG", "jpg", "JPEG", "jpeg"] {
            let candidate = base.appendingPathExtension(ext)
            if fileExists(candidate) { return candidate }
        }
        return nil
    }

    static func targetURL(
        forShot source: URL,
        sourceRoot: URL,
        destination: URL,
        sequence: Int,
        settings: JPEGExportSettings
    ) -> URL {
        let base = fileName(
            forShot: source, sequence: sequence, settings: settings)
        guard settings.keepsFolderStructure else {
            return destination.appendingPathComponent(base + ".jpg")
        }
        let sourceComponents = source.standardizedFileURL.pathComponents
        let rootComponents = sourceRoot.standardizedFileURL.pathComponents
        guard sourceComponents.starts(with: rootComponents),
            sourceComponents.count > rootComponents.count
        else {
            return destination.appendingPathComponent(base + ".jpg")
        }
        let subdirectories = sourceComponents
            .dropFirst(rootComponents.count)
            .dropLast()
        return subdirectories
            .reduce(destination) { $0.appendingPathComponent($1) }
            .appendingPathComponent(base + ".jpg")
    }

    static func fileName(
        forShot source: URL, sequence: Int, settings: JPEGExportSettings
    ) -> String {
        let original = source.deletingPathExtension().lastPathComponent
        let prefix = settings.namePrefix.trimmingCharacters(
            in: .whitespacesAndNewlines)
        switch settings.nameStyle {
        case .originalName:
            return original
        case .prefixSequence:
            let number = String(format: "%04d", sequence)
            return prefix.isEmpty ? number : "\(prefix)_\(number)"
        case .prefixedOriginalName:
            return prefix.isEmpty ? original : "\(prefix)_\(original)"
        }
    }
}
