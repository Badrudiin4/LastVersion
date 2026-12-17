import Foundation
import GRDB
import ReaderCore

enum JSONColumn {
    static func encode(_ strings: [String]) -> String {
        guard let data = try? JSONEncoder().encode(strings),
              let s = String(data: data, encoding: .utf8) else { return "[]" }
        return s
    }
    static func decode(_ json: String) -> [String] {
        (try? JSONDecoder().decode([String].self, from: Data(json.utf8))) ?? []
    }
}

extension Manga {
    init(row: Row) {
        let genresJSON: String = row["genres"]
        let cover: String? = row["coverURL"]
        let statusRaw: String = row["status"]
        self.init(
            key: ItemKey(sourceId: row["sourceId"], url: row["url"]),
            title: row["title"],
            coverURL: cover.flatMap { URL(string: $0) },
            author: row["author"],
            artist: row["artist"],
            summary: row["summary"],
            genres: JSONColumn.decode(genresJSON),
            status: PublicationStatus(rawValue: statusRaw) ?? .unknown,
            rating: row["rating"])
    }
}

extension Chapter {
    init(row: Row) {
        self.init(
            key: ItemKey(sourceId: row["sourceId"], url: row["url"]),
            mangaUrl: row["mangaUrl"],
            name: row["name"],
            number: row["number"],
            scanlator: row["scanlator"],
            dateUpload: row["dateUpload"])
    }
}
