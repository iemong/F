import Foundation

/// 撮影の「場面」。同じ場所・同じ流れで撮った一続きのカット。
///
/// 520枚の山は心理的に1つの巨大な仕事だが、「あと9つの場面」なら
/// 1つずつ終えられる。見かけの大きさを1桁減らし、
/// 場面ごとに本物の完結感を作るための単位
public struct PhotoScene: Identifiable, Equatable, Sendable {
    /// 先頭ショットのURL。ファイルが増減して境界が変わっても、
    /// 完了判定は評価から導出するので状態を失わない
    public let id: URL
    public let members: [URL]
    public let startedAt: Date?
    public let endedAt: Date?

    public init(id: URL, members: [URL], startedAt: Date?, endedAt: Date?) {
        self.id = id
        self.members = members
        self.startedAt = startedAt
        self.endedAt = endedAt
    }

    /// 場面の顔。F は場所を知らないので、表紙の写真が名前の代わりになる
    public var cover: URL { members[0] }
    public var count: Int { members.count }
}

public struct SceneCandidate: Equatable, Sendable {
    public let url: URL
    public let capturedAt: Date?

    public init(url: URL, capturedAt: Date?) {
        self.url = url
        self.capturedAt = capturedAt
    }
}

/// 撮影時刻から場面を切り出す。
///
/// ## 実データで分かったこと（Leica M262 のカード 624枚で計測）
///
/// 「1フォルダ＝1回の散歩」ではなかった。55日間のうち撮影したのは10日で、
/// 1日あたり 最小1 / 中央18 / 最大284枚。同じ日の中の撮影間隔は中央8秒
/// （連写が主体）で、2分を超える間隔が55箇所あった。
///
/// そのため「一定時間空いたら別の場面」という固定閾値は使えない。
/// 2分で切ると66場面（中央5枚）になり、**終わらせるものが66個に増えるだけ**で
/// 「見かけの大きさを減らす」という目的に反する。
///
/// ## 採った方法
///
/// - **日で分ける。** 調整不要で必ず割れ、記憶とも一致する（「あの日の分」）。
///   624枚が10日になり、これだけで1桁減る
/// - **大きすぎる日だけ、一番長い休憩で割る。** 閾値を決め打ちせず、
///   その日の中で最も長い間隔（＝人が一番「区切り」と感じる場所）で二分し、
///   目標サイズに収まるまで繰り返す。小さい日はそのまま1場面
public enum SceneSplitter {
    public struct Options: Sendable {
        /// これを超える場面は大きすぎるとみなし、一番長い休憩で割る
        public var maximumCount: Int
        /// 割った結果がこれ未満になるなら割らない（1枚の場面が量産されるのを防ぐ）
        public var minimumCount: Int
        /// これ未満のショット数なら場面に分けない（分ける意味がない）
        public var minimumShotsToSplit: Int

        public init(
            maximumCount: Int = 45,
            minimumCount: Int = 8,
            minimumShotsToSplit: Int = 12
        ) {
            self.maximumCount = maximumCount
            self.minimumCount = minimumCount
            self.minimumShotsToSplit = minimumShotsToSplit
        }
    }

    /// 場面に分ける。分ける意味が無い/分けられない場合は空を返す。
    /// **嘘の境界を見せるくらいなら出さない**方がいい
    public static func split(
        _ candidates: [SceneCandidate],
        options: Options = Options(),
        calendar: Calendar = .current
    ) -> [PhotoScene] {
        guard candidates.count >= options.minimumShotsToSplit else { return [] }
        let ordered = candidates.sorted {
            switch ($0.capturedAt, $1.capturedAt) {
            case let (left?, right?) where left != right: left < right
            case (nil, _?): false
            case (_?, nil): true
            default: $0.url.path < $1.url.path
            }
        }
        let dated = ordered.filter { $0.capturedAt != nil }
        // 時刻が取れない、または全部同じ時刻（コピーで日時が失われた等）なら諦める
        guard dated.count >= options.minimumShotsToSplit,
            let first = dated.first?.capturedAt, let last = dated.last?.capturedAt,
            last.timeIntervalSince(first) > 0
        else { return [] }

        var scenes: [PhotoScene] = []
        for day in splitByDay(dated, calendar: calendar) {
            scenes.append(contentsOf: splitOversized(day, options: options).map(makeScene))
        }
        // 時刻の無いショットは末尾の場面に付ける（順序を壊さない）
        let undated = ordered.filter { $0.capturedAt == nil }
        if !undated.isEmpty {
            if let tail = scenes.popLast() {
                scenes.append(
                    PhotoScene(
                        id: tail.id, members: tail.members + undated.map(\.url),
                        startedAt: tail.startedAt, endedAt: tail.endedAt))
            } else {
                scenes.append(makeScene(undated))
            }
        }
        // 1場面しか出来ないなら分けた意味がない
        return scenes.count > 1 ? scenes : []
    }

    // MARK: - 日で分ける

    private static func splitByDay(
        _ candidates: [SceneCandidate], calendar: Calendar
    ) -> [[SceneCandidate]] {
        var groups: [[SceneCandidate]] = []
        var current: [SceneCandidate] = []
        var currentDay: Date?
        for candidate in candidates {
            guard let date = candidate.capturedAt else { continue }
            let day = calendar.startOfDay(for: date)
            if let currentDay, currentDay != day {
                groups.append(current)
                current = []
            }
            currentDay = day
            current.append(candidate)
        }
        if !current.isEmpty { groups.append(current) }
        return groups
    }

    // MARK: - 大きすぎる日を一番長い休憩で割る

    /// 閾値を決め打ちせず、その日の中で最も長い間隔で二分する。
    /// 人が「ここで区切り」と感じる場所は、たいてい一番長く手が止まった場所
    private static func splitOversized(
        _ candidates: [SceneCandidate], options: Options
    ) -> [[SceneCandidate]] {
        guard candidates.count > options.maximumCount else { return [candidates] }
        // 両側が minimumCount 以上になる位置の中から、最も間隔が長いところを選ぶ
        var bestIndex: Int?
        var bestGap: TimeInterval = 0
        for index in options.minimumCount ..< (candidates.count - options.minimumCount) {
            guard let a = candidates[index - 1].capturedAt,
                let b = candidates[index].capturedAt
            else { continue }
            let gap = b.timeIntervalSince(a)
            if gap > bestGap {
                bestGap = gap
                bestIndex = index
            }
        }
        guard let bestIndex, bestGap > 0 else { return [candidates] }
        return splitOversized(Array(candidates[..<bestIndex]), options: options)
            + splitOversized(Array(candidates[bestIndex...]), options: options)
    }

    private static func makeScene(_ candidates: [SceneCandidate]) -> PhotoScene {
        let dates = candidates.compactMap(\.capturedAt)
        return PhotoScene(
            id: candidates[0].url,
            members: candidates.map(\.url),
            startedAt: dates.first,
            endedAt: dates.last)
    }
}
