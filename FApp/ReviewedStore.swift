import Foundation

/// 「見終わった」写真の記録。
///
/// 選別は「残す1枚に印をつける」行為であって、残り全部に「捨てる」と
/// 宣言する行為ではない。23枚の場面で20回 ✕ を押させるのは、
/// kill your darlings を1枚ずつ手で執行させているのと同じで、
/// これが「山を見返す気が起きない」を作っている。
///
/// そこで「場面を終える」という1操作を用意し、選ばなかった写真は
/// **除外(✕)にせず「見終わった」とだけ記録する**。
/// ✕ は「捨てたい」という明示の意思表示のまま残す（ゴミ箱移動の対象）。
///
/// 記録先は Caches ではなく Application Support。
/// Caches は OS がいつでも消せるので、選別の記録を置く場所ではない。
/// DNG にも XMP にも書かない（選ばなかったことは Lightroom へは渡さない）
actor ReviewedStore {
    private let fileURL: URL
    /// 見終わった写真のパス
    private var reviewed: Set<String>

    init() {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        fileURL = base
            .appendingPathComponent("jp.iemong.F", isDirectory: true)
            .appendingPathComponent("reviewed-v1.json")
        if let data = try? Data(contentsOf: fileURL),
            let decoded = try? JSONDecoder().decode([String].self, from: data)
        {
            reviewed = Set(decoded)
        } else {
            reviewed = []
        }
    }

    /// 指定したフォルダ配下の記録だけを返す（フォルダを開いたときに読む）
    func reviewedURLs(under folder: URL) -> Set<URL> {
        let prefix = folder.standardizedFileURL.path
        return Set(
            reviewed
                .filter { $0.hasPrefix(prefix) }
                .map { URL(fileURLWithPath: $0) })
    }

    func markReviewed(_ urls: [URL]) {
        let paths = urls.map(\.standardizedFileURL.path)
        guard paths.contains(where: { !reviewed.contains($0) }) else { return }
        reviewed.formUnion(paths)
        persist()
    }

    func markUnreviewed(_ urls: [URL]) {
        let paths = Set(urls.map(\.standardizedFileURL.path))
        guard paths.contains(where: { reviewed.contains($0) }) else { return }
        reviewed.subtract(paths)
        persist()
    }

    /// 消えたフォルダの記録を落とす（カードを抜いた等で無限に溜まらないように）
    func prune(keeping folders: [URL]) {
        let prefixes = folders.map(\.standardizedFileURL.path)
        let kept = reviewed.filter { path in
            prefixes.contains { path.hasPrefix($0) }
        }
        guard kept.count != reviewed.count else { return }
        reviewed = kept
        persist()
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Array(reviewed).sorted())
            try data.write(to: fileURL, options: .atomic)
        } catch {
            // 記録できなくても選別自体は続けられる。次回は評価済みだけが復元される
        }
    }
}
