import Foundation
import Testing

@testable import AppCore

/// 対話（キー送り・選択移動）の応答性を守るためのガード。
///
/// これらの関数はステータスバーやグリッドから**再描画のたびに**呼ばれるため、
/// 計算量が落ちるとキー1回で数百msかかるようになる。実際に
/// selectionProgress をショットごとの全走査（O(n^2)）で書いてしまい、
/// 1000件規模のカードで矢印キーが1秒かかる回帰を出したことがある。
///
/// CIマシンの速度に依存しないよう、**絶対時間ではなく n と 2n の伸び方**で判定する。
/// 線形なら約2倍、二乗なら約4倍になる。
@Suite("性能ガード", .serialized)
struct PerformanceGuardTests {
    /// 線形とみなす上限。線形≈2.0 / 二乗≈4.0 なので、間を取って余裕を持たせる
    private let linearGrowthLimit = 3.0
    /// 破滅的な遅さの網。実機カード（1248件）で数msの処理が対象なので極めて緩い
    private let catastrophicLimitMS = 400.0

    private let baseShots = 2000

    /// DNG+JPGペアで構成した合成ファイル一覧（実データと同じ形）
    private func makeFiles(shots: Int) -> [URL] {
        var files: [URL] = []
        files.reserveCapacity(shots * 2)
        for index in 0 ..< shots {
            let base = "/perf/100LEICA/L\(1_000_000 + index)"
            files.append(URL(fileURLWithPath: base + ".DNG"))
            files.append(URL(fileURLWithPath: base + ".JPG"))
        }
        return files
    }

    /// 半分のショットに評価を付ける（全件同じだと分岐が偏る）
    private func makeRatings(_ files: [URL]) -> [URL: Int] {
        var ratings: [URL: Int] = [:]
        for (index, url) in files.enumerated() where index % 4 == 0 {
            ratings[url] = index % 8 == 0 ? 4 : -1
        }
        return ratings
    }

    /// 中央値。CIの外乱（他ジョブとの競合）で最悪値が跳ねても判定がぶれない
    private func medianMS(iterations: Int = 3, _ body: () -> Void) -> Double {
        body() // ウォームアップ（初回のアロケーションを測らない）
        let clock = ContinuousClock()
        var samples: [Double] = []
        for _ in 0 ..< iterations {
            let start = clock.now
            body()
            samples.append(Double((clock.now - start).components.attoseconds) / 1e15)
        }
        return samples.sorted()[iterations / 2]
    }

    /// n と 2n の所要時間の比を返す
    private func growthRatio(_ measure: ([URL], [URL: Int]) -> Void) -> (
        ratio: Double, doubledMS: Double
    ) {
        let small = makeFiles(shots: baseShots)
        let large = makeFiles(shots: baseShots * 2)
        let smallRatings = makeRatings(small)
        let largeRatings = makeRatings(large)
        let smallMS = medianMS { measure(small, smallRatings) }
        let largeMS = medianMS { measure(large, largeRatings) }
        // 小さすぎる測定値は比が不安定になるので下駄を履かせる
        return (largeMS / max(smallMS, 0.05), largeMS)
    }

    private func check(
        _ name: String, _ measure: @escaping ([URL], [URL: Int]) -> Void
    ) {
        let (ratio, doubledMS) = growthRatio(measure)
        #expect(
            ratio < linearGrowthLimit,
            """
            \(name) の計算量が線形から外れている（比 \(String(format: "%.2f", ratio))倍、\
            許容 \(linearGrowthLimit)倍未満）。
            入力を2倍にして2倍前後で済むはずが増え方が大きい。
            ショットごとに全ファイルを走査していないか確認すること
            """)
        #expect(
            doubledMS < catastrophicLimitMS,
            """
            \(name) が \(String(format: "%.1f", doubledMS))ms かかっている\
            （\(baseShots * 2)ショット）。再描画のたびに呼ばれる経路なので、
            これは対話が目に見えて詰まる水準
            """)
    }

    // MARK: - 再描画のたびに呼ばれる経路

    @Test func 選別進捗は線形で済む() {
        // ステータスバーの「選別済み N / M」。最も呼ばれる
        check("selectionProgress") { files, ratings in
            _ = LibrarySelection.selectionProgress(files, ratings: ratings)
        }
    }

    @Test func 表示対象の算出は線形で済む() {
        // グリッド・フィルムストリップ・ナビゲーションの基底
        check("visibleFiles") { files, ratings in
            _ = LibrarySelection.visibleFiles(
                files, filter: FilterState(minRating: 1, hideRejected: true),
                ratings: ratings, labels: [:], keywords: [:])
        }
    }

    @Test func ショット化は線形で済む() {
        check("shotFiles") { files, _ in
            _ = LibrarySelection.shotFiles(files)
        }
    }

    @Test func 完了の内訳は線形で済む() {
        check("completion") { files, ratings in
            _ = LibrarySelection.completion(files, ratings: ratings, folderName: "perf")
        }
    }

    // MARK: - 実機規模での絶対値

    @Test func 実機カード規模で対話経路が十分速い() {
        // 実測: Leica M262 のカード 1248件（DNG 624 + JPG 624）
        let files = makeFiles(shots: 624)
        let ratings = makeRatings(files)
        let progressMS = medianMS {
            _ = LibrarySelection.selectionProgress(files, ratings: ratings)
        }
        let visibleMS = medianMS {
            _ = LibrarySelection.visibleFiles(
                files, filter: FilterState(), ratings: ratings,
                labels: [:], keywords: [:])
        }
        // 1回のキー入力でこれらが複数回評価されるため、1桁msに収める
        #expect(
            progressMS < 20,
            "selectionProgress が \(String(format: "%.1f", progressMS))ms（実機カード規模）")
        #expect(
            visibleMS < 20,
            "visibleFiles が \(String(format: "%.1f", visibleMS))ms（実機カード規模）")
    }
}
