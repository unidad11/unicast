import Foundation

/// Un episodio tal como lo enseña el widget.
struct WidgetItem: Codable, Equatable {
    let episodeID: UUID
    let podcastID: UUID
    let podcastTitle: String
    let episodeTitle: String
    let remainingMinutes: Int?
}

/// Un capítulo en la lista de un podcast.
struct WidgetEpisode: Codable, Equatable, Identifiable {
    let id: UUID
    let title: String
    let isStarted: Bool
    let isPlayed: Bool
}

/// Un podcast seguido y el episodio que sonaría al tocar ▶.
struct WidgetPodcast: Codable, Equatable, Identifiable {
    let id: UUID
    let title: String
    let colorHex: String
    let next: WidgetItem?
    /// Opcional para que un resumen guardado por una versión anterior se siga leyendo.
    var episodes: [WidgetEpisode]? = nil
}

/// Resumen pequeño que la app deja en el App Group para que lo lea el widget.
struct WidgetSummary: Codable, Equatable {
    var current: WidgetItem?
    var podcasts: [WidgetPodcast]
    var playingEpisodeID: UUID?

    static let empty = WidgetSummary(current: nil, podcasts: [], playingEpisodeID: nil)

    /// Lee el resumen; si falta o está dañado, devuelve uno vacío.
    static func load(from file: URL) -> WidgetSummary {
        guard let data = try? Data(contentsOf: file),
              let summary = try? JSONDecoder().decode(WidgetSummary.self, from: data) else { return .empty }
        return summary
    }

    func save(to file: URL) throws {
        try JSONEncoder().encode(self).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// Lo que comparten la app y el widget.
enum SharedContainer {
    static let appGroup = "group.com.jbs.Unicast"
    static let widgetKind = "UnicastWidget"

    static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)
    }

    static var summaryFile: URL? { directory?.appendingPathComponent("widget-summary.json") }

    static func coverURL(for podcastID: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("cover-\(podcastID.uuidString).jpg")
    }
}
