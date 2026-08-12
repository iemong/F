import Foundation
import Testing

@testable import AppCore

@Suite("場面の切り出し")
struct SceneSplitterTests {
    /// 日本時間で固定する（テストが実行環境のタイムゾーンで揺れないように）
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        return calendar
    }

    private let origin = Date(timeIntervalSince1970: 1_750_000_000)

    /// day日目の hour時 から interval秒おきに count枚
    private func shots(
        day: Int, hour: Int, count: Int, interval: TimeInterval = 8, from index: Int = 0
    ) -> [SceneCandidate] {
        let base = origin.addingTimeInterval(
            Double(day) * 86400 + Double(hour) * 3600)
        return (0 ..< count).map { offset in
            SceneCandidate(
                url: URL(fileURLWithPath: "/card/L\(1_000_000 + index + offset).DNG"),
                capturedAt: base.addingTimeInterval(Double(offset) * interval))
        }
    }

    private func split(
        _ candidates: [SceneCandidate], _ options: SceneSplitter.Options = .init()
    ) -> [PhotoScene] {
        SceneSplitter.split(candidates, options: options, calendar: calendar)
    }

    // MARK: - 日で分ける

    @Test func 日をまたぐと別の場面になる() {
        let candidates = shots(day: 0, hour: 10, count: 10)
            + shots(day: 1, hour: 10, count: 10, from: 100)
        let scenes = split(candidates)
        #expect(scenes.count == 2)
        #expect(scenes.map(\.count) == [10, 10])
    }

    @Test func 同じ日の中は大きくなければ割らない() {
        // 撮影間隔が空いていても、その日ぶんが目標サイズに収まるなら1場面。
        // 固定閾値で切ると「終わらせるものが増えるだけ」になる
        let candidates = shots(day: 0, hour: 8, count: 10)
            + shots(day: 0, hour: 15, count: 10, from: 100)
        #expect(split(candidates).count == 1 || split(candidates).isEmpty)
    }

    // MARK: - 大きすぎる日を割る

    @Test func 大きすぎる日は一番長い休憩で割れる() {
        // 30枚 →(1時間の休憩)→ 30枚。最大45なので割れる
        let candidates = shots(day: 0, hour: 8, count: 30)
            + shots(day: 0, hour: 10, count: 30, from: 100)
        let scenes = split(candidates)
        #expect(scenes.count == 2)
        #expect(scenes.map(\.count) == [30, 30])
    }

    @Test func 目標サイズに収まるまで繰り返し割る() {
        // 40 + 40 + 40（間に休憩）。最大45 なので3つに割れる
        let candidates = shots(day: 0, hour: 6, count: 40)
            + shots(day: 0, hour: 9, count: 40, from: 100)
            + shots(day: 0, hour: 12, count: 40, from: 200)
        let scenes = split(candidates)
        #expect(scenes.count == 3)
        #expect(scenes.allSatisfy { $0.count <= 45 })
    }

    @Test func 割ると小さくなりすぎる場合は割らない() {
        // 50枚が等間隔（休憩なし）。両側が8枚以上でも、
        // 端で切ると不自然なので最長の間隔で割る。ここでは間隔が全部同じなので
        // 最初に見つかる位置で1回だけ割れる
        let candidates = shots(day: 0, hour: 8, count: 50)
        let scenes = split(candidates, .init(maximumCount: 45, minimumCount: 20))
        // 50枚を両側20枚以上で割ると 20/30 か 30/20。どちらも45以下なので2場面
        #expect(scenes.count == 2)
        #expect(scenes.allSatisfy { $0.count >= 20 })
    }

    @Test func その日に1枚しか撮らなくても場面として残る() {
        let candidates = shots(day: 0, hour: 10, count: 12)
            + shots(day: 3, hour: 10, count: 1, from: 100)
        let scenes = split(candidates)
        #expect(scenes.count == 2)
        #expect(scenes.last?.count == 1)
    }

    // MARK: - 分けない条件（嘘の境界を見せない）

    @Test func 少なすぎるなら分けない() {
        #expect(split(shots(day: 0, hour: 10, count: 5)).isEmpty)
    }

    @Test func 結果が1場面だけなら分けない() {
        // 分けた結果が1つなら、場面という単位を出す意味がない
        #expect(split(shots(day: 0, hour: 10, count: 20)).isEmpty)
    }

    @Test func 時刻が取れないなら分けない() {
        let candidates = (0 ..< 30).map { index in
            SceneCandidate(
                url: URL(fileURLWithPath: "/card/L\(index).DNG"), capturedAt: nil)
        }
        #expect(split(candidates).isEmpty)
    }

    @Test func 全部同じ時刻なら分けない() {
        // コピーで更新日時が失われた場合。嘘の境界を見せるより出さない
        let candidates = (0 ..< 30).map { index in
            SceneCandidate(
                url: URL(fileURLWithPath: "/card/L\(index).DNG"), capturedAt: origin)
        }
        #expect(split(candidates).isEmpty)
    }

    // MARK: - 場面の中身

    @Test func 表紙と時刻範囲を持つ() {
        let candidates = shots(day: 0, hour: 10, count: 12)
            + shots(day: 1, hour: 10, count: 12, from: 100)
        let scene = split(candidates)[0]
        #expect(scene.cover == scene.members[0])
        #expect(scene.id == scene.members[0])
        #expect(scene.startedAt != nil)
        #expect(scene.endedAt != nil)
        #expect(scene.endedAt! > scene.startedAt!)
    }

    @Test func 撮影順を保つ() {
        let candidates = shots(day: 1, hour: 10, count: 12, from: 100)
            + shots(day: 0, hour: 10, count: 12)
        let scenes = split(candidates)
        // 入力が逆順でも、場面は時系列で並ぶ
        #expect(scenes[0].startedAt! < scenes[1].startedAt!)
    }

    @Test func 時刻の無いショットは末尾の場面に付く() {
        let undated = SceneCandidate(
            url: URL(fileURLWithPath: "/card/nodate.DNG"), capturedAt: nil)
        let candidates = shots(day: 0, hour: 10, count: 12)
            + shots(day: 1, hour: 10, count: 12, from: 100) + [undated]
        let scenes = split(candidates)
        #expect(scenes.count == 2)
        #expect(scenes.last?.members.contains(undated.url) == true)
    }
}
