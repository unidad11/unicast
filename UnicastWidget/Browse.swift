import AppIntents
import SwiftUI
import WidgetKit

/// Qué podcast se está mirando dentro del widget y en qué página.
enum BrowseState {
    private static let podcastKey = "browsePodcastID"
    private static let pageKey = "browsePage"
    private static var defaults: UserDefaults? { UserDefaults(suiteName: SharedContainer.appGroup) }

    static var podcastID: UUID? { defaults?.string(forKey: podcastKey).flatMap(UUID.init(uuidString:)) }
    static var page: Int { defaults?.integer(forKey: pageKey) ?? 0 }

    static func set(podcastID: String, page: Int) {
        defaults?.set(podcastID, forKey: podcastKey)
        defaults?.set(page, forKey: pageKey)
    }
}

/// Abre la lista de un podcast, pasa de página o vuelve (con el id vacío). No abre la app.
struct BrowseIntent: AppIntent {
    static var title: LocalizedStringResource = "Ver capítulos"
    static var isDiscoverable = false

    @Parameter(title: "Podcast") var podcastID: String
    @Parameter(title: "Página") var page: Int

    init() {}

    init(podcastID: UUID?, page: Int = 0) {
        self.podcastID = podcastID?.uuidString ?? ""
        self.page = page
    }

    func perform() async throws -> some IntentResult {
        BrowseState.set(podcastID: podcastID, page: page)
        return .result()
    }
}

/// La lista de capítulos de un podcast, de cinco en cinco.
struct EpisodeListView: View {
    let podcast: WidgetPodcast
    let pageIndex: Int
    let playingID: UUID?

    private static let pageSize = 5

    var body: some View {
        let shown = page(of: podcast.episodes ?? [], at: pageIndex, size: Self.pageSize)
        VStack(spacing: 4) {
            header
            Divider()
            if shown.items.isEmpty {
                Text("Al día: no te queda ninguno por escuchar")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            ForEach(shown.items) { episode in
                row(episode).frame(maxHeight: .infinity)
            }
            // Los huecos mantienen las filas a la misma altura en la última página.
            ForEach(shown.items.count..<(shown.items.isEmpty ? 0 : Self.pageSize), id: \.self) { _ in
                Color.clear.frame(maxHeight: .infinity)
            }
            footer(shown)
        }
    }

    private var header: some View {
        Button(intent: BrowseIntent(podcastID: nil)) {
            HStack(spacing: 8) {
                Image(systemName: "chevron.left")
                Text(podcast.title).lineLimit(1)
                Spacer()
            }
            .font(.subheadline.bold())
            .frame(height: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Volver")
    }

    private func row(_ episode: WidgetEpisode) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(episode.title)
                    .font(.caption)
                    .lineLimit(2)
                if episode.isStarted {
                    Text("A medias")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            PlayButton(episodeID: episode.id, isPlaying: playingID == episode.id, size: 36)
        }
    }

    private func footer(_ shown: ListPage<WidgetEpisode>) -> some View {
        HStack {
            pageButton("‹ Más nuevos", to: shown.index - 1, enabled: shown.hasPrevious)
            Spacer()
            pageButton("Anteriores ›", to: shown.index + 1, enabled: shown.hasNext)
        }
        .frame(height: 28)
    }

    private func pageButton(_ title: String, to index: Int, enabled: Bool) -> some View {
        Button(intent: BrowseIntent(podcastID: podcast.id, page: index)) {
            Text(title).font(.caption.bold()).frame(width: 110, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0)
        .disabled(!enabled)
    }
}
