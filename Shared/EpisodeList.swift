import Foundation

/// Los capítulos que ofrece el widget: solo los que quedan por escuchar, los nuevos primero.
func listEpisodes(from episodes: [EpisodeCandidate]) -> [UUID] {
    episodes.filter(\.isPending).sorted { $0.publishedAt > $1.publishedAt }.map(\.id)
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
