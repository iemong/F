import Foundation
import Testing

@testable import AppCore

@Suite("撮って出しJPEG書き出しの計画")
struct JPEGExportTests {
    private let root = URL(fileURLWithPath: "/shoot", isDirectory: true)

    private func url(_ path: String) -> URL {
        URL(fileURLWithPath: "/shoot/" + path)
    }

    private let destination = URL(fileURLWithPath: "/out", isDirectory: true)

    // MARK: - 元データの優先順

    @Test func ペアJPGがあればカメラ撮って出しを使う() {
        let item = JPEGExportPlanItem(
            dngSource: url("L1.DNG"),
            pairedJPEGSource: url("L1.JPG"),
            representativeSource: url("L1.DNG"),
            target: destination.appendingPathComponent("L1.jpg"),
            conflict: false)
        let source = JPEGExportPlanner.resolveSource(
            for: item, hasEmbeddedFullSizeJPEG: true, allowsAppRendered: true)
        #expect(source == .pairedFile(url("L1.JPG")))
        #expect(source?.isCameraRendered == true)
        // ペアJPGは元ファイルのExifを持つのでFが合成しない
        #expect(source?.isPairedFile == true)
    }

    @Test func 埋め込みと自前デコードはペアファイルではない() {
        #expect(!JPEGExportSource.embeddedFullSize(dng: url("Q1.DNG")).isPairedFile)
        #expect(!JPEGExportSource.appRendered(dng: url("M1.DNG")).isPairedFile)
    }

    @Test func ペアが無ければ埋め込み原寸JPEGを使う() {
        let item = JPEGExportPlanItem(
            dngSource: url("Q1.DNG"),
            pairedJPEGSource: nil,
            representativeSource: url("Q1.DNG"),
            target: destination.appendingPathComponent("Q1.jpg"),
            conflict: false)
        let source = JPEGExportPlanner.resolveSource(
            for: item, hasEmbeddedFullSizeJPEG: true, allowsAppRendered: false)
        #expect(source == .embeddedFullSize(dng: url("Q1.DNG")))
        #expect(source?.isCameraRendered == true)
    }

    @Test func カメラJPEGが無い写真は既定でスキップする() {
        let item = JPEGExportPlanItem(
            dngSource: url("M1.DNG"),
            pairedJPEGSource: nil,
            representativeSource: url("M1.DNG"),
            target: destination.appendingPathComponent("M1.jpg"),
            conflict: false)
        #expect(
            JPEGExportPlanner.resolveSource(
                for: item, hasEmbeddedFullSizeJPEG: false, allowsAppRendered: false)
                == nil)
        let allowed = JPEGExportPlanner.resolveSource(
            for: item, hasEmbeddedFullSizeJPEG: false, allowsAppRendered: true)
        #expect(allowed == .appRendered(dng: url("M1.DNG")))
        #expect(allowed?.isCameraRendered == false)
    }

    // MARK: - 計画

    @Test func DNGとJPGのペアを1ショットにまとめる() {
        let plan = JPEGExportPlanner.makePlan(
            sources: [url("L1.DNG"), url("L1.JPG"), url("L2.DNG")],
            sourceRoot: root,
            destination: destination,
            settings: JPEGExportSettings(),
            fileExists: { _ in false })
        #expect(plan.items.count == 2)
        let first = plan.items[0]
        #expect(first.dngSource == url("L1.DNG"))
        #expect(first.pairedJPEGSource == url("L1.JPG"))
        #expect(first.target == destination.appendingPathComponent("L1.jpg"))
        #expect(plan.items[1].pairedJPEGSource == nil)
    }

    @Test func 対象に含まれない同名JPGも同フォルダから拾う() {
        let plan = JPEGExportPlanner.makePlan(
            sources: [url("L9.DNG")],
            sourceRoot: root,
            destination: destination,
            settings: JPEGExportSettings(),
            fileExists: { $0.lastPathComponent == "L9.JPG" })
        #expect(plan.items[0].pairedJPEGSource == url("L9.JPG"))
    }

    @Test func 相対フォルダ構造を維持する() {
        let plan = JPEGExportPlanner.makePlan(
            sources: [url("100LEICA/day1/L1.DNG")],
            sourceRoot: root,
            destination: destination,
            settings: JPEGExportSettings(),
            fileExists: { _ in false })
        #expect(
            plan.items[0].target
                == destination.appendingPathComponent("100LEICA/day1/L1.jpg"))
    }

    @Test func フォルダ構造を維持しない設定では平たく出す() {
        let plan = JPEGExportPlanner.makePlan(
            sources: [url("100LEICA/day1/L1.DNG")],
            sourceRoot: root,
            destination: destination,
            settings: JPEGExportSettings(keepsFolderStructure: false),
            fileExists: { _ in false })
        #expect(plan.items[0].target == destination.appendingPathComponent("L1.jpg"))
    }

    @Test func フラット化で同名になるショットに連番サフィックスを付ける() {
        let plan = JPEGExportPlanner.makePlan(
            sources: [
                url("100LEICA/L1.DNG"), url("101LEICA/L1.DNG"), url("102LEICA/L1.DNG"),
            ],
            sourceRoot: root,
            destination: destination,
            settings: JPEGExportSettings(keepsFolderStructure: false),
            fileExists: { _ in false })
        // 3枚とも書き出される（無言で落とさない）
        #expect(plan.items.count == 3)
        #expect(Set(plan.items.map(\.target)).count == 3)
        #expect(plan.items.map(\.target.lastPathComponent) == ["L1.jpg", "L1_2.jpg", "L1_3.jpg"])
    }

    @Test func 接頭辞つき元名でも重複を回避する() {
        let plan = JPEGExportPlanner.makePlan(
            sources: [url("a/L1.DNG"), url("b/L1.DNG")],
            sourceRoot: root,
            destination: destination,
            settings: JPEGExportSettings(
                nameStyle: .prefixedOriginalName, namePrefix: "tokyo",
                keepsFolderStructure: false),
            fileExists: { _ in false })
        #expect(
            plan.items.map(\.target.lastPathComponent)
                == ["tokyo_L1.jpg", "tokyo_L1_2.jpg"])
    }

    @Test func フォルダ構造を維持すれば同名でも衝突しない() {
        let plan = JPEGExportPlanner.makePlan(
            sources: [url("100LEICA/L1.DNG"), url("101LEICA/L1.DNG")],
            sourceRoot: root,
            destination: destination,
            settings: JPEGExportSettings(),
            fileExists: { _ in false })
        #expect(
            plan.items.map(\.target)
                == [
                    destination.appendingPathComponent("100LEICA/L1.jpg"),
                    destination.appendingPathComponent("101LEICA/L1.jpg"),
                ])
    }

    @Test func 出力先の同名ファイルを事前検出する() {
        let plan = JPEGExportPlanner.makePlan(
            sources: [url("L1.DNG")],
            sourceRoot: root,
            destination: destination,
            settings: JPEGExportSettings(),
            fileExists: { $0.pathExtension == "jpg" })
        #expect(plan.items[0].conflict)
        #expect(plan.conflictCount == 1)
    }

    // MARK: - ファイル名

    @Test func 接頭辞と連番で名前を振る() {
        let plan = JPEGExportPlanner.makePlan(
            sources: [url("L2.DNG"), url("L1.DNG")],
            sourceRoot: root,
            destination: destination,
            settings: JPEGExportSettings(
                nameStyle: .prefixSequence, namePrefix: "tokyo"),
            fileExists: { _ in false })
        // 連番はパス順（安定順）で振る
        #expect(plan.items[0].target.lastPathComponent == "tokyo_0001.jpg")
        #expect(plan.items[0].representativeSource == url("L1.DNG"))
        #expect(plan.items[1].target.lastPathComponent == "tokyo_0002.jpg")
    }

    @Test func 接頭辞つき元名で名前を振る() {
        let name = JPEGExportPlanner.fileName(
            forShot: url("L1007057.DNG"), sequence: 3,
            settings: JPEGExportSettings(
                nameStyle: .prefixedOriginalName, namePrefix: " tokyo "))
        #expect(name == "tokyo_L1007057")
    }

    @Test func 接頭辞が空なら連番だけにする() {
        let name = JPEGExportPlanner.fileName(
            forShot: url("L1.DNG"), sequence: 12,
            settings: JPEGExportSettings(nameStyle: .prefixSequence, namePrefix: ""))
        #expect(name == "0012")
    }

    // MARK: - サイズと再エンコード

    @Test func 長辺上限に収める() {
        let fitted = JPEGExportPlanner.fittedSize(
            width: 8000, height: 6000, limit: .longEdge(4000))
        #expect(fitted == (4000, 3000))
    }

    @Test func 縦位置でも長辺基準で収める() {
        let fitted = JPEGExportPlanner.fittedSize(
            width: 3000, height: 6000, limit: .longEdge(1500))
        #expect(fitted == (750, 1500))
    }

    @Test func 原寸より大きくは書き出さない() {
        #expect(
            JPEGExportPlanner.fittedSize(
                width: 1200, height: 800, limit: .longEdge(4000)) == (1200, 800))
        #expect(
            JPEGExportPlanner.fittedSize(
                width: 1200, height: 800, limit: .original) == (1200, 800))
    }

    @Test func カメラJPEGを原寸で出すときは再エンコードしない() {
        #expect(
            !JPEGExportPlanner.requiresReencode(
                source: .pairedFile(url("L1.JPG")), resizes: false, metadata: .keepAll))
        #expect(
            !JPEGExportPlanner.requiresReencode(
                source: .embeddedFullSize(dng: url("Q1.DNG")), resizes: false,
                metadata: .stripLocation))
        #expect(
            JPEGExportPlanner.requiresReencode(
                source: .embeddedFullSize(dng: url("Q1.DNG")), resizes: true,
                metadata: .keepAll))
        #expect(
            JPEGExportPlanner.requiresReencode(
                source: .appRendered(dng: url("M1.DNG")), resizes: false,
                metadata: .keepAll))
    }

    @Test func メタデータを全て除く場合は作り直す() {
        #expect(
            JPEGExportPlanner.requiresReencode(
                source: .pairedFile(url("L1.JPG")), resizes: false, metadata: .stripAll))
    }

    @Test func メタデータ方針の意味() {
        #expect(JPEGMetadataPolicy.keepAll.keepsCaptureInfo)
        #expect(JPEGMetadataPolicy.keepAll.keepsLocation)
        #expect(JPEGMetadataPolicy.stripLocation.keepsCaptureInfo)
        #expect(!JPEGMetadataPolicy.stripLocation.keepsLocation)
        #expect(!JPEGMetadataPolicy.stripAll.keepsCaptureInfo)
        #expect(!JPEGMetadataPolicy.stripAll.keepsLocation)
    }

    @Test func 画質は0_3から1_0に丸める() {
        #expect(JPEGExportSettings(quality: 2.0).quality == 1.0)
        #expect(JPEGExportSettings(quality: 0.0).quality == 0.3)
    }
}
