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
/// ## 判定方法について
///
/// 当初は「n と 2n の伸び方」（線形≈2倍 / 二乗≈4倍）で見ようとしたが、
/// **共有CIでは成立しなかった**。入力を倍にすると作業セットも倍になり、
/// キャッシュ境界を跨ぐため線形のコードでも比が 3.1〜3.4 に達して落ちた。
/// 比は二乗の 4.0 と近すぎて、閾値を上げると検出力が無くなる。
///
/// そこで**絶対値で判定する**。線形なら実測 2.2ms、二乗なら 824ms と
/// 40倍以上離れるので、CIマシンの速度差（せいぜい数倍）に埋もれない。
@Suite("性能ガード", .serialized)
struct PerformanceGuardTests {
    /// 実機カード相当。Leica M262 のカード実測 = DNG 624 + JPG 624 = 1248件
    private let realCardShots = 624
    /// 大きめのフォルダ。二乗になっていれば桁で効いてくる
    private let largeShots = 4000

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

    /// 一部のショットに評価を付ける（全件同じだと分岐が偏る）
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

    private func check(
        _ name: String, shots: Int, limitMS: Double,
        _ measure: ([URL], [URL: Int]) -> Void
    ) {
        let files = makeFiles(shots: shots)
        let ratings = makeRatings(files)
        let elapsed = medianMS { measure(files, ratings) }
        #expect(
            elapsed < limitMS,
            """
            \(name) が \(shots)ショット（\(files.count)件）で \
            \(String(format: "%.1f", elapsed))ms（上限 \(Int(limitMS))ms）。
            この関数は再描画のたびに呼ばれるので、対話が目に見えて詰まる。
            ショットごとに全ファイルを走査していないか（O(n^2)になっていないか）、
            URL.deletingPathExtension() や standardizedFileURL を
            ループ内で呼んでいないかを確認すること
            """)
    }

    // MARK: - 実機カード規模（ここが体感に直結する）

    @Test func 選別進捗は実機カード規模で十分速い() {
        // ステータスバーの「選別済み N / M」。最も呼ばれる
        // 実測: 線形 2.2ms / 二乗にすると 824ms
        check("selectionProgress", shots: realCardShots, limitMS: 20) { files, ratings in
            _ = LibrarySelection.selectionProgress(files, ratings: ratings)
        }
    }

    @Test func 表示対象の算出は実機カード規模で十分速い() {
        // グリッド・フィルムストリップ・ナビゲーションの基底
        check("visibleFiles", shots: realCardShots, limitMS: 20) { files, ratings in
            _ = LibrarySelection.visibleFiles(
                files, filter: FilterState(minRating: 1, hideRejected: true),
                ratings: ratings, labels: [:], keywords: [:])
        }
    }

    @Test func ショット化は実機カード規模で十分速い() {
        check("shotFiles", shots: realCardShots, limitMS: 20) { files, _ in
            _ = LibrarySelection.shotFiles(files)
        }
    }

    @Test func 完了の内訳は実機カード規模で十分速い() {
        check("completion", shots: realCardShots, limitMS: 20) { files, ratings in
            _ = LibrarySelection.completion(files, ratings: ratings, folderName: "perf")
        }
    }

    // MARK: - 大きいフォルダ（二乗なら桁で外れる）

    @Test func 大きいフォルダでも線形の範囲に収まる() {
        // 8000件。線形なら十数ms、二乗なら数千ms になる。
        // 上限はCIマシンの速度差（数倍）を吸収できる余裕を取ってある
        check("selectionProgress", shots: largeShots, limitMS: 200) { files, ratings in
            _ = LibrarySelection.selectionProgress(files, ratings: ratings)
        }
        check("visibleFiles", shots: largeShots, limitMS: 200) { files, ratings in
            _ = LibrarySelection.visibleFiles(
                files, filter: FilterState(), ratings: ratings,
                labels: [:], keywords: [:])
        }
        check("completion", shots: largeShots, limitMS: 200) { files, ratings in
            _ = LibrarySelection.completion(files, ratings: ratings, folderName: "perf")
        }
    }
}
