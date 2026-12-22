import UIKit
import WidgetKit

/// Deja en el App Group lo que necesita el widget y le avisa cuando cambia.
@MainActor
enum WidgetBridge {
    private static let coverSize: CGFloat = 180
    private static var isCopyingCovers = false

    /// Escribe el resumen y recarga el widget solo si ha cambiado.
    static func publish(store: AppStore, player: AudioPlayer) {
        // Con la biblioteca de ejemplo no se pisa lo que ya hubiera.
        guard !store.isSampleLibrary, let file = SharedContainer.summaryFile else { return }
        let summary = makeSummary(store: store, player: player)
        if summary != WidgetSummary.load(from: file) {
            try? summary.save(to: file)
            reload()
        }
        copyCovers(of: store.podcasts)
    }

    private static func reload() {
        WidgetCenter.shared.reloadTimelines(ofKind: SharedContainer.widgetKind)
    }

    private static func makeSummary(store: AppStore, player: AudioPlayer) -> WidgetSummary {
        // `nowPlaying` es una copia con la posición vieja: se busca el episodio al día.
        let playingNow = store.nowPlaying?.id
        var current: WidgetItem?
        let podcasts = store.podcasts.map { podcast in
            if let episode = podcast.episodes.first(where: { $0.id == playingNow }), !episode.isPlayed {
                current = item(episode, of: podcast)
            }
            return WidgetPodcast(id: podcast.id, title: podcast.title, colorHex: podcast.colorHex,
                                 next: nextItem(of: podcast, nowPlayingID: playingNow))
        }
        return WidgetSummary(current: current, podcasts: podcasts,
                             playingEpisodeID: player.isPlaying ? player.currentEpisode?.id : nil)
    }

    private static func nextItem(of podcast: Podcast, nowPlayingID: UUID?) -> WidgetItem? {
        let candidates = podcast.episodes.map {
            EpisodeCandidate(id: $0.id, publishedAt: $0.publishedAt, position: $0.playbackPosition,
                             isPlayed: $0.isPlayed, hasAudio: $0.audioURL != nil || $0.isDownloaded)
        }
        let id = pickEpisode(from: candidates, nowPlayingID: nowPlayingID)
        return podcast.episodes.first { $0.id == id }.map { item($0, of: podcast) }
    }

    private static func item(_ episode: Episode, of podcast: Podcast) -> WidgetItem {
        WidgetItem(episodeID: episode.id, podcastID: podcast.id, podcastTitle: podcast.title,
                   episodeTitle: episode.title,
                   remainingMinutes: remainingMinutes(duration: episode.duration,
                                                      position: episode.playbackPosition))
    }

    /// Copia al App Group las carátulas que falten o hayan cambiado, en pequeño.
    private static func copyCovers(of podcasts: [Podcast]) {
        guard !isCopyingCovers, let folder = SharedContainer.directory,
              let defaults = UserDefaults(suiteName: SharedContainer.appGroup) else { return }
        let pending = podcasts.filter { podcast in
            guard let url = podcast.artworkURL else { return false }
            let file = SharedContainer.coverURL(for: podcast.id, in: folder)
            return defaults.string(forKey: file.lastPathComponent) != url.absoluteString
                || !FileManager.default.fileExists(atPath: file.path)
        }
        guard !pending.isEmpty else { return }
        isCopyingCovers = true
        Task {
            var copied = false
            for podcast in pending {
                guard let url = podcast.artworkURL,
                      let image = await ImageCache.shared.image(for: url),
                      let data = small(image) else { continue }
                let file = SharedContainer.coverURL(for: podcast.id, in: folder)
                guard (try? data.write(to: file, options: .atomic)) != nil else { continue }
                defaults.set(url.absoluteString, forKey: file.lastPathComponent)
                copied = true
            }
            isCopyingCovers = false
            if copied { reload() }
        }
    }

    private static func small(_ image: UIImage) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: coverSize, height: coverSize)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.jpegData(compressionQuality: 0.8)
    }
}
