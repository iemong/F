import Foundation
import Testing

@testable import AppCore

@Suite("積み残しの進捗")
struct FolderProgressTests {
    private let day0 = Date(timeIntervalSince1970: 1_000_000)
    private func day(_ n: Int) -> Date { Date(timeIntervalSince1970: 1_000_000 + Double(n) * 86400) }

    private func entry(
        _ name: String, total: Int = 0, evaluated: Int = 0, day n: Int = 0,
        shotDay: Int? = nil, cover: String? = nil, archivedDay: Int? = nil
    ) -> FolderProgress {
        FolderProgress(
            path: "/cards/\(name)", totalShots: total, evaluatedShots: evaluated,
            lastOpened: day(n),
            coverPath: cover,
            newestShotAt: shotDay.map(day),
            archivedAt: archivedDay.map(day))
    }

    // MARK: - 状態

    @Test func 残りと完了の判定() {
        let untouched = entry("a", total: 100, evaluated: 0)
        #expect(untouched.remaining == 100)
        #expect(!untouched.isComplete)
        #expect(untouched.isUntouched)

        let midway = entry("b", total: 100, evaluated: 42)
        #expect(midway.remaining == 58)
        #expect(!midway.isComplete)
        #expect(!midway.isUntouched)

        let done = entry("c", total: 100, evaluated: 100)
        #expect(done.remaining == 0)
        #expect(done.isComplete)
    }

    @Test func 未計測は完了扱いしない() {
        let unmeasured = entry("new")
        #expect(!unmeasured.isMeasured)
        // 0/0 を「終わった」と誤表示しないこと
        #expect(!unmeasured.isComplete)
        #expect(!unmeasured.isUntouched)
        #expect(unmeasured.remaining == 0)
    }

    @Test func 評価数が総数を超えても残りは負にならない() {
        #expect(entry("x", total: 10, evaluated: 99).remaining == 0)
    }

    // MARK: - 追加と更新

    @Test func 同じパスは置き換えて先頭に来る() {
        let entries = [entry("a", total: 10, day: 1), entry("b", total: 20, day: 2)]
        let updated = FolderProgressStore.upserted(
            entry("a", total: 10, evaluated: 7, day: 3), into: entries)
        #expect(updated.count == 2)
        #expect(updated[0].path == "/cards/a")
        #expect(updated[0].evaluatedShots == 7)
    }

    @Test func 未計測の更新で計測済みの枚数を消さない() {
        // フォルダを開いた直後（列挙前）に0で上書きしてしまうと、積み残しが消えて見える
        let entries = [entry("a", total: 500, evaluated: 120, day: 1)]
        let updated = FolderProgressStore.upserted(
            entry("a", day: 2), into: entries)
        #expect(updated[0].totalShots == 500)
        #expect(updated[0].evaluatedShots == 120)
        #expect(updated[0].lastOpened == day(2))
    }

    @Test func 上限を超えたら古いものから落とす() {
        var entries: [FolderProgress] = []
        for n in 0 ..< 12 {
            entries = FolderProgressStore.upserted(
                entry("f\(n)", total: 10, day: n), into: entries, limit: 8)
        }
        #expect(entries.count == 8)
        #expect(entries[0].path == "/cards/f11")
        #expect(!entries.contains { $0.path == "/cards/f0" })
    }

    // MARK: - 並びと集計

    @Test func 残っているフォルダを先に出す() {
        let entries = [
            entry("done", total: 10, evaluated: 10, day: 9),
            entry("old-remaining", total: 10, evaluated: 1, day: 1),
            entry("new-remaining", total: 10, evaluated: 2, day: 5),
        ]
        let ordered = FolderProgressStore.ordered(entries)
        // 完了は最近開いていても後ろ。残りの中では新しい順
        #expect(ordered.map(\.name) == ["new-remaining", "old-remaining", "done"])
    }

    // MARK: - 今日に近い順

    @Test func 撮影日が新しい順に並べる() {
        // 最後に開いた日ではなく、撮影日が今日に近いものを主役にする。
        // 2年前の山を昨日開いていても、今日撮った分より前には出さない
        let entries = [
            entry("2年前の山", total: 10, evaluated: 1, day: 100, shotDay: 1),
            entry("今日撮った", total: 10, evaluated: 0, day: 100, shotDay: 99),
        ]
        #expect(FolderProgressStore.ordered(entries).map(\.name) == ["今日撮った", "2年前の山"])
    }

    @Test func 撮影日が無ければ最後に開いた日で代用する() {
        let entries = [entry("a", total: 10, day: 1), entry("b", total: 10, day: 5)]
        #expect(FolderProgressStore.ordered(entries).map(\.name) == ["b", "a"])
    }

    // MARK: - 塩漬け

    @Test func 棚上げしたフォルダは後ろへ下げる() {
        let entries = [
            entry("archived", total: 10, evaluated: 0, shotDay: 99, archivedDay: 5),
            entry("active", total: 10, evaluated: 0, shotDay: 1),
        ]
        // 撮影日が新しくても棚上げ済みなら後ろ
        #expect(FolderProgressStore.ordered(entries).map(\.name) == ["active", "archived"])
        #expect(FolderProgressStore.active(entries).map(\.name) == ["active"])
        #expect(FolderProgressStore.archived(entries).map(\.name) == ["archived"])
    }

    @Test func 棚上げした分は積み残しの合計に数えない() {
        // 過去の負債に今日の気力を課税させない
        let entries = [
            entry("active", total: 100, evaluated: 40),
            entry("archived", total: 500, evaluated: 0, archivedDay: 1),
        ]
        #expect(FolderProgressStore.remainingTotal(entries) == 60)
    }

    @Test func 棚上げと解除ができる() {
        let entries = [entry("a", total: 10), entry("b", total: 10)]
        let archived = FolderProgressStore.setArchived(
            true, forPath: "/cards/a", in: entries, at: day(3))
        #expect(archived[0].isArchived)
        #expect(archived[0].archivedAt == day(3))
        #expect(!archived[1].isArchived)

        let restored = FolderProgressStore.setArchived(
            false, forPath: "/cards/a", in: archived, at: day(4))
        #expect(!restored[0].isArchived)
    }

    @Test func 開き直したら棚上げは解除される() {
        // 手を付ける気になったということなので、黙って戻す
        let entries = [entry("a", total: 10, archivedDay: 1)]
        let updated = FolderProgressStore.upserted(
            entry("a", total: 10, evaluated: 3, day: 9), into: entries)
        #expect(!updated[0].isArchived)
    }

    // MARK: - 表紙

    @Test func 表紙と撮影日は分かっている値を消さない() {
        let entries = [
            entry("a", total: 10, shotDay: 5, cover: "/cards/a/L1.DNG")
        ]
        // 列挙前の更新（表紙も撮影日も不明）で上書きしない
        let updated = FolderProgressStore.upserted(entry("a", day: 9), into: entries)
        #expect(updated[0].coverPath == "/cards/a/L1.DNG")
        #expect(updated[0].newestShotAt == day(5))
        #expect(updated[0].coverURL?.lastPathComponent == "L1.DNG")
    }

    @Test func 積み残しの総数を数える() {
        let entries = [
            entry("a", total: 100, evaluated: 40),
            entry("b", total: 50, evaluated: 50),
            entry("c", total: 30, evaluated: 0),
        ]
        #expect(FolderProgressStore.remainingTotal(entries) == 90)
    }

    @Test func 消えたフォルダを落とす() {
        let entries = [entry("mounted", total: 10), entry("ejected", total: 10)]
        let pruned = FolderProgressStore.pruned(entries) {
            $0.lastPathComponent == "mounted"
        }
        #expect(pruned.map(\.name) == ["mounted"])
    }

    // MARK: - 永続化と移行

    @Test func 往復してもデータが保たれる() throws {
        let entries = [entry("a", total: 100, evaluated: 40, day: 3)]
        let data = try #require(FolderProgressStore.encode(entries))
        #expect(FolderProgressStore.decode(data) == entries)
    }

    @Test func 壊れたデータは空として扱う() {
        #expect(FolderProgressStore.decode(Data("not json".utf8)).isEmpty)
    }

    @Test func 旧recentFoldersから移行する() {
        let migrated = FolderProgressStore.migrated(
            fromPaths: ["/cards/a", "/cards/b"], at: day0)
        #expect(migrated.map(\.path) == ["/cards/a", "/cards/b"])
        // 枚数は次に開いたときに入る
        #expect(migrated.allSatisfy { !$0.isMeasured })
    }

    // MARK: - 完了をいつ知らせるか

    private func decide(
        _ evaluated: Int, of total: Int, announced: Bool = false, userAction: Bool = true
    ) -> CompletionAnnouncer.Decision {
        CompletionAnnouncer.decide(
            progress: SelectionProgress(evaluated: evaluated, total: total),
            alreadyAnnounced: announced, isUserAction: userAction)
    }

    @Test func 最後の1枚を評価した瞬間に知らせる() {
        #expect(decide(19, of: 20) == .none)
        #expect(decide(20, of: 20) == .announce)
    }

    @Test func 同じ完了で二度は知らせない() {
        #expect(decide(20, of: 20, announced: true) == .none)
    }

    @Test func 復元で既に完了していたら記録だけして黙る() {
        // 選び終わったフォルダを開き直すたびに祝われると邪魔になる
        #expect(decide(20, of: 20, userAction: false) == .markSilently)
    }

    @Test func 取り消して未完了に戻ったらリセットする() {
        #expect(decide(19, of: 20, announced: true) == .reset)
        // リセット後にまた選び終われば知らせる
        #expect(decide(20, of: 20, announced: false) == .announce)
    }

    @Test func 空のフォルダは完了扱いしない() {
        #expect(decide(0, of: 0) == .none)
        #expect(decide(0, of: 0, announced: true) == .reset)
    }

    @Test func 評価数が総数を超えていても完了として扱う() {
        // 種別モードの切替で総数が減った場合など
        #expect(decide(25, of: 20) == .announce)
    }

    // MARK: - 完了の内訳

    @Test func 完了の内訳をショット単位で数える() {
        let base = URL(fileURLWithPath: "/shoot")
        let dng1 = base.appendingPathComponent("L1.DNG")
        let jpg1 = base.appendingPathComponent("L1.JPG")
        let dng2 = base.appendingPathComponent("L2.DNG")
        let dng3 = base.appendingPathComponent("L3.DNG")
        let completion = LibrarySelection.completion(
            [dng1, jpg1, dng2, dng3],
            ratings: [dng1: 4, jpg1: 4, dng2: -1, dng3: 0],
            folderName: "100LEICA")
        // DNG+JPGペアは1ショット
        #expect(completion.totalShots == 3)
        #expect(completion.keptShots == 1)
        #expect(completion.rejectedShots == 1)
        #expect(completion.folderName == "100LEICA")
    }
}
