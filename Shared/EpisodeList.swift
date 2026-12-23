import Foundation

/// Los capítulos que ofrece el widget: los más nuevos y, además, los que estén a medias.
func listEpisodes(from episodes: [EpisodeCandidate], recent: Int = 20) -> [UUID] {
    let newest = episodes.filter(\.hasAudio).sorted { $0.publishedAt > $1.publishedAt }
    return newest.enumerated()
        .filter { $0.offset < recent || ($0.element.position > 0 && !$0.element.isPlayed) }
        .map(\.element.id)
}

/// Un tramo de una lista, porque un widget no se puede deslizar.
struct ListPage<Item: Equatable>: Equatable {
    let items: [Item]
    let index: Int
    let hasPrevious: Bool
    let hasNext: Bool
}

func page<Item>(of all: [Item], at wanted: Int, size: Int) -> ListPage<Item> {
    let last = max(0, (all.count - 1) / size)
    let index = min(max(0, wanted), last)
    let items = Array(all.dropFirst(index * size).prefix(size))
    return ListPage(items: items, index: index, hasPrevious: index > 0, hasNext: index < last)
}
