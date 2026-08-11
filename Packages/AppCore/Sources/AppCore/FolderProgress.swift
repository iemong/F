import Foundation

/// フォルダ単位の選別進捗。
/// 「撮ったものが溜まっていく」というジョブに対して、起動した瞬間に
/// 「どれがまだ残っているか」を答えるために持つ
public struct FolderProgress: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var path: String
    /// DNG/JPGペアを1として数えたショット数。未計測なら0
    public var totalShots: Int
    /// レート・除外のいずれかが付いたショット数
    public var evaluatedShots: Int
    public var lastOpened: Date

    public var id: String { path }
    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    public var name: String { url.lastPathComponent }

    /// 一度開いて枚数を数えたことがあるか
    public var isMeasured: Bool { totalShots > 0 }
    public var remaining: Int { max(0, totalShots - evaluatedShots) }
    public var isComplete: Bool { isMeasured && evaluatedShots >= totalShots }
    public var isUntouched: Bool { isMeasured && evaluatedShots == 0 }

    public init(
        path: String,
        totalShots: Int = 0,
        evaluatedShots: Int = 0,
        lastOpened: Date
    ) {
        self.path = path
        self.totalShots = totalShots
        self.evaluatedShots = max(0, evaluatedShots)
        self.lastOpened = lastOpened
    }

    public init(url: URL, progress: SelectionProgress, lastOpened: Date) {
        self.init(
            path: url.standardizedFileURL.path,
            totalShots: progress.total,
            evaluatedShots: progress.evaluated,
            lastOpened: lastOpened)
    }
}

/// 積み残し一覧の操作。副作用を持たない純粋関数だけを置く
public enum FolderProgressStore {
    /// 起動画面に出す上限。多すぎると「残りを見渡す」役に立たなくなる
    public static let limit = 8

    /// 開いた・評価が変わったフォルダを反映する。同じパスは置き換える。
    /// 枚数を数える前（totalShots == 0）の更新で、計測済みの値を消さない
    public static func upserted(
        _ entry: FolderProgress, into entries: [FolderProgress], limit: Int = limit
    ) -> [FolderProgress] {
        var updated = entry
        if let existing = entries.first(where: { $0.path == entry.path }), !entry.isMeasured {
            updated.totalShots = existing.totalShots
            updated.evaluatedShots = max(entry.evaluatedShots, existing.evaluatedShots)
        }
        var rest = entries.filter { $0.path != entry.path }
        rest.insert(updated, at: 0)
        return Array(rest.prefix(max(1, limit)))
    }

    /// 消えたフォルダ（カードを抜いた等）を落とす
    public static func pruned(
        _ entries: [FolderProgress], exists: (URL) -> Bool
    ) -> [FolderProgress] {
        entries.filter { exists($0.url) }
    }

    /// 起動画面の並び。残っているものを先に出し、その中では最近開いた順。
    /// 未計測（開いたことはあるが枚数不明）は残り扱いで先に出す
    public static func ordered(_ entries: [FolderProgress]) -> [FolderProgress] {
        entries.sorted { lhs, rhs in
            if lhs.isComplete != rhs.isComplete { return !lhs.isComplete }
            return lhs.lastOpened > rhs.lastOpened
        }
    }

    /// 積み残しの総数。0なら全部片づいている
    public static func remainingTotal(_ entries: [FolderProgress]) -> Int {
        entries.reduce(0) { $0 + $1.remaining }
    }

    // MARK: - 永続化

    public static func decode(_ data: Data) -> [FolderProgress] {
        (try? JSONDecoder().decode([FolderProgress].self, from: data)) ?? []
    }

    public static func encode(_ entries: [FolderProgress]) -> Data? {
        try? JSONEncoder().encode(entries)
    }

    /// パスだけを持っていた旧 recentFolders からの移行。枚数は次に開いたときに入る
    public static func migrated(fromPaths paths: [String], at date: Date) -> [FolderProgress] {
        paths.prefix(limit).map { FolderProgress(path: $0, lastOpened: date) }
    }
}

/// 「選び終わった」をいつ知らせるかの判定。
/// 状態ではなく未完了→完了の変化で1度だけ知らせる（同じ完了で何度も祝わない）
public enum CompletionAnnouncer {
    public enum Decision: Sendable, Equatable {
        /// 完了パネルを出す
        case announce
        /// 完了だが知らせない（XMPからの復元で既に終わっていた場合）
        case markSilently
        /// 未完了に戻った。次に選び終わったらまた知らせる
        case reset
        case none
    }

    /// - Parameters:
    ///   - alreadyAnnounced: このフォルダの完了を既に記録済みか
    ///   - isUserAction: ユーザーの評価操作による変化か（復元・種別切替なら false）
    public static func decide(
        progress: SelectionProgress, alreadyAnnounced: Bool, isUserAction: Bool
    ) -> Decision {
        let isComplete = progress.total > 0 && progress.evaluated >= progress.total
        guard isComplete else { return alreadyAnnounced ? .reset : .none }
        guard !alreadyAnnounced else { return .none }
        return isUserAction ? .announce : .markSilently
    }
}

/// 選別が終わった瞬間に見せる内訳
public struct SelectionCompletion: Sendable, Equatable {
    public let folderName: String
    public let totalShots: Int
    public let keptShots: Int
    public let rejectedShots: Int

    public init(folderName: String, totalShots: Int, keptShots: Int, rejectedShots: Int) {
        self.folderName = folderName
        self.totalShots = totalShots
        self.keptShots = keptShots
        self.rejectedShots = rejectedShots
    }
}

extension LibrarySelection {
    /// 完了パネル用の内訳。ショット単位（DNG/JPGペアは1つ）で数える
    public static func completion(
        _ files: [URL], ratings: [URL: Int], folderName: String
    ) -> SelectionCompletion {
        // selectionProgress と同じく O(n) で数える
        var ratingByShot: [String: Int] = [:]
        ratingByShot.reserveCapacity(files.count)
        for url in files {
            let key = shotKey(url)
            let rating = ratings[url] ?? 0
            if ratingByShot[key] == nil || (ratingByShot[key] == 0 && rating != 0) {
                ratingByShot[key] = rating
            }
        }
        var kept = 0
        var rejected = 0
        for rating in ratingByShot.values {
            if rating == -1 {
                rejected += 1
            } else if rating >= 1 {
                kept += 1
            }
        }
        return SelectionCompletion(
            folderName: folderName,
            totalShots: ratingByShot.count,
            keptShots: kept,
            rejectedShots: rejected)
    }
}
