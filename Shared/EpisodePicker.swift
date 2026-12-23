import Foundation

/// Lo mínimo de un episodio para decidir cuál sonará desde el widget.
struct EpisodeCandidate {
    let id: UUID
    let publishedAt: Date
    let position: TimeInterval
    let isPlayed: Bool
    let hasAudio: Bool
    let isDownloaded: Bool

    /// Por escuchar, como lo entiende la app: descargado o a medias, y sin terminar. Lo antiguo
    /// que nunca se descargó no cuenta, aunque no esté marcado como escuchado.
    var isPending: Bool { !isPlayed && hasAudio && (isDownloaded || position > 0) }
}

/// Lo que suena; si no, el último que se escuchó de ese podcast; si no, el más nuevo a medias;
/// si no, el más nuevo sin escuchar.
func pickEpisode(from episodes: [EpisodeCandidate], nowPlayingID: UUID?, lastPlayedID: UUID? = nil) -> UUID? {
    let pending = episodes.filter(\.isPending)
    if let playing = pending.first(where: { $0.id == nowPlayingID }) { return playing.id }
    if let last = pending.first(where: { $0.id == lastPlayedID }) { return last.id }
    let started = pending.filter { $0.position > 0 }
    let pool = started.isEmpty ? pending : started
    return pool.max { $0.publishedAt < $1.publishedAt }?.id
}

/// Minutos que quedan, redondeando hacia arriba. Sin duración conocida, nada.
func remainingMinutes(duration: TimeInterval, position: TimeInterval) -> Int? {
    guard duration > 0 else { return nil }
    return Int((max(0, duration - position) / 60).rounded(.up))
}
