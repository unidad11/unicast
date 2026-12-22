import Foundation

/// ¿Hay que cargar el audio de nuevo? Un audio que falló (sin red) no se recupera solo.
func mustReload(sameEpisode: Bool, itemFailed: Bool) -> Bool {
    !sameEpisode || itemFailed
}

/// Cómo está el reproductor en un instante.
struct PlaybackSample {
    let itemReady: Bool
    let seekPending: Bool
    let isPlaying: Bool
    let time: TimeInterval
}

/// Suena de verdad: audio cargado, ya colocado y con el tiempo avanzando.
func hasStarted(from first: PlaybackSample, to latest: PlaybackSample) -> Bool {
    latest.itemReady && !latest.seekPending && latest.isPlaying && latest.time > first.time
}

/// Numera las peticiones del widget para que una antigua no pare lo pedido después.
struct RequestCounter {
    private var latest = 0

    mutating func next() -> Int {
        latest += 1
        return latest
    }

    func isLatest(_ request: Int) -> Bool { request == latest }
}
