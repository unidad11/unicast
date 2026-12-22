import SwiftUI
import WidgetKit

/// Widget grande: "Sigues con" arriba y cuatro podcasts debajo.
struct UnicastWidgetView: View {
    let entry: UnicastEntry

    var body: some View {
        if entry.summary.podcasts.isEmpty {
            Text("Abre Unicast una vez")
                .foregroundStyle(.secondary)
        } else {
            VStack(spacing: 6) {
                currentRow
                Divider()
                ForEach(Array(entry.selectedIDs.enumerated()), id: \.offset) { _, id in
                    PodcastRow(podcast: entry.summary.podcasts.first { $0.id == id },
                               playingID: entry.summary.playingEpisodeID)
                        .frame(maxHeight: .infinity)
                }
            }
        }
    }

    private var currentRow: some View {
        HStack(spacing: 10) {
            if let item = entry.summary.current {
                Link(destination: podcastURL(item.podcastID)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sigues con").font(.caption).foregroundStyle(.secondary)
                        Text(item.episodeTitle).font(.subheadline.bold()).lineLimit(1)
                        Text(detail(item)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                PlayButton(episodeID: item.episodeID,
                           isPlaying: entry.summary.playingEpisodeID == item.episodeID)
            } else {
                Text("Nada a medias")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(height: 52)
    }

    private func detail(_ item: WidgetItem) -> String {
        guard let minutes = item.remainingMinutes else { return item.podcastTitle }
        return "\(item.podcastTitle) · quedan \(minutes) min"
    }
}

/// Una fila de podcast elegido (o el hueco para elegirlo).
struct PodcastRow: View {
    let podcast: WidgetPodcast?
    let playingID: UUID?

    var body: some View {
        if let podcast {
            HStack(spacing: 10) {
                Link(destination: podcastURL(podcast.id)) {
                    HStack(spacing: 10) {
                        Cover(podcast: podcast)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(podcast.title).font(.subheadline.bold()).lineLimit(1)
                            Text(podcast.next?.episodeTitle ?? "Al día")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let next = podcast.next {
                    PlayButton(episodeID: next.episodeID, isPlaying: playingID == next.episodeID)
                }
            }
        } else {
            Text("Mantén pulsado y elige")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Carátula pequeña copiada por la app; si falta, un cuadro del color del podcast.
struct Cover: View {
    let podcast: WidgetPodcast

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color(hex: podcast.colorHex)
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var image: UIImage? {
        SharedContainer.directory.flatMap {
            UIImage(contentsOfFile: SharedContainer.coverURL(for: podcast.id, in: $0).path)
        }
    }
}

struct PlayButton: View {
    let episodeID: UUID
    let isPlaying: Bool

    var body: some View {
        Button(intent: TogglePlaybackIntent(episodeID: episodeID)) {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.body)
                .frame(width: 44, height: 44)
                .background(Circle().fill(.quaternary))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isPlaying ? "Pausar" : "Reproducir")
    }
}

/// Enlace que abre un podcast dentro de Unicast.
func podcastURL(_ id: UUID) -> URL {
    URL(string: "unicast://podcast/\(id.uuidString)")!
}

private extension Color {
    init(hex: String) {
        let value = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x6B5CE7
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}
