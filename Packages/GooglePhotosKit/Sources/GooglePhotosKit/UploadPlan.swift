import Foundation

/// アップロードする原本の種類
public enum UploadFileKind: String, CaseIterable, Sendable, Hashable {
    case dng
    case jpeg

    public init?(url: URL) {
        switch url.pathExtension.lowercased() {
        case "dng": self = .dng
        case "jpg", "jpeg": self = .jpeg
        default: return nil
        }
    }

    /// X-Goog-Upload-Content-Type に渡す MIME タイプ
    public var mimeType: String {
        switch self {
        case .dng: "image/x-adobe-dng"
        case .jpeg: "image/jpeg"
        }
    }
}

public struct UploadItem: Sendable, Equatable {
    public let url: URL
    public let kind: UploadFileKind

    public init(url: URL, kind: UploadFileKind) {
        self.url = url
        self.kind = kind
    }

    public var fileName: String { url.lastPathComponent }
}

public enum UploadPlanner {
    /// 選ばれたショット（`targets`）に属するファイルを `library` から集める。
    ///
    /// DNG＋JPG のペアは basename が同じ1ショットなので、どちらか一方が選ばれていれば
    /// 両方が候補になり、`kinds` で絞る。並びは `library` の順、重複は除く。
    /// 選択件数に比例する O(n) で済ませる（ショットごとの全走査はしない）
    public static func makeItems(
        targets: [URL], library: [URL], kinds: Set<UploadFileKind>
    ) -> [UploadItem] {
        let shots = Set(targets.map(shotKey))
        var seen = Set<String>()
        var items: [UploadItem] = []
        for url in library {
            guard let kind = UploadFileKind(url: url), kinds.contains(kind),
                shots.contains(shotKey(url)),
                seen.insert(url.standardizedFileURL.path).inserted
            else { continue }
            items.append(UploadItem(url: url, kind: kind))
        }
        return items
    }

    private static func shotKey(_ url: URL) -> String {
        url.standardizedFileURL.deletingPathExtension().path
    }
}
