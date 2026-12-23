import Foundation

// Pruebas de la lógica del widget. Se compilan con swiftc en el Mac (no hay simulador).

func check(_ condition: Bool, _ name: String) {
    if !condition { print("FALLA: \(name)"); exit(1) }
}

/// Episodio de prueba: `day` es la antigüedad (mayor = más nuevo).
func candidate(_ day: Double, position: TimeInterval = 0, played: Bool = false,
               audio: Bool = true, downloaded: Bool = true) -> EpisodeCandidate {
    EpisodeCandidate(id: UUID(), publishedAt: Date(timeIntervalSince1970: day * 86_400),
                     position: position, isPlayed: played, hasAudio: audio, isDownloaded: downloaded)
}

let old = candidate(1), new = candidate(3), half = candidate(2, position: 60)

check(pickEpisode(from: [old, new, half], nowPlayingID: old.id) == old.id, "gana lo que suena")
let heard = candidate(1, played: true)
check(pickEpisode(from: [heard, new], nowPlayingID: heard.id) == new.id, "lo ya oído no cuenta")
check(pickEpisode(from: [old, new, half], nowPlayingID: nil) == half.id, "gana el que está a medias")
check(pickEpisode(from: [old, new], nowPlayingID: UUID()) == new.id, "el más nuevo sin escuchar")
check(pickEpisode(from: [candidate(9, audio: false), old], nowPlayingID: nil) == old.id, "sin audio no")
check(pickEpisode(from: [heard], nowPlayingID: nil) == nil, "todo escuchado")
check(pickEpisode(from: [], nowPlayingID: nil) == nil, "sin episodios")

// Varios a medias: gana el último que se escuchó, no el más nuevo.
let listened = candidate(2, position: 300), newerHalf = candidate(5, position: 900)
check(pickEpisode(from: [listened, newerHalf], nowPlayingID: nil, lastPlayedID: listened.id) == listened.id,
      "gana el último escuchado de ese podcast")
check(pickEpisode(from: [listened, newerHalf], nowPlayingID: newerHalf.id, lastPlayedID: listened.id) == newerHalf.id,
      "lo que está cargado manda")
check(pickEpisode(from: [heard, newerHalf], nowPlayingID: nil, lastPlayedID: heard.id) == newerHalf.id,
      "si el último ya se terminó, no cuenta")

check(remainingMinutes(duration: 1500, position: 130) == 23, "minutos redondeados arriba")
check(remainingMinutes(duration: 0, position: 0) == nil, "sin duración")
check(remainingMinutes(duration: 100, position: 200) == 0, "nunca negativo")

let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let file = folder.appendingPathComponent("summary.json")
check(WidgetSummary.load(from: file) == .empty, "sin fichero")
let item = WidgetItem(episodeID: UUID(), podcastID: UUID(), podcastTitle: "P",
                      episodeTitle: "E", remainingMinutes: 5)
let summary = WidgetSummary(current: item,
                            podcasts: [WidgetPodcast(id: item.podcastID, title: "P",
                                                     colorHex: "6B5CE7", next: item)],
                            playingEpisodeID: item.episodeID)
try summary.save(to: file)
check(WidgetSummary.load(from: file) == summary, "guardar y cargar")
try Data("basura".utf8).write(to: file)
check(WidgetSummary.load(from: file) == .empty, "fichero corrupto")
let podcast = UUID()
check(podcastID(from: podcastURL(podcast)) == podcast, "enlace de ida y vuelta")
check(podcastID(from: URL(string: "unicast://otra/\(podcast.uuidString)")!) == nil, "otro destino")
check(podcastID(from: URL(string: "https://podcast/\(podcast.uuidString)")!) == nil, "otro esquema")
check(podcastID(from: URL(string: "unicast://podcast/nada")!) == nil, "id no válido")
check(mustReload(sameEpisode: false, itemFailed: false), "otro episodio se carga")
check(mustReload(sameEpisode: true, itemFailed: true), "tras un fallo de red se vuelve a cargar")
check(!mustReload(sameEpisode: true, itemFailed: false), "el mismo y sano se retoma")

let started = PlaybackSample(itemReady: true, seekPending: false, isPlaying: true, time: 10)
let later = PlaybackSample(itemReady: true, seekPending: false, isPlaying: true, time: 10.5)
check(hasStarted(from: started, to: later), "suena y avanza")
check(!hasStarted(from: started, to: started), "sin avanzar no cuenta")
check(!hasStarted(from: started, to: PlaybackSample(itemReady: false, seekPending: false,
                                                    isPlaying: true, time: 11)), "audio aún sin cargar")
check(!hasStarted(from: started, to: PlaybackSample(itemReady: true, seekPending: true,
                                                    isPlaying: true, time: 11)), "aún colocándose")

var requests = RequestCounter()
let first = requests.next(), second = requests.next()
check(!requests.isLatest(first) && requests.isLatest(second), "solo manda la última petición")
// Solo lo que queda por escuchar: descargado o a medias, y sin terminar.
let ancient = candidate(8, downloaded: false)
let streamed = candidate(1, position: 40, downloaded: false)
check(pickEpisode(from: [ancient], nowPlayingID: nil) == nil, "lo antiguo sin descargar no está pendiente")
check(listEpisodes(from: [ancient, heard]).isEmpty, "al día: lista vacía")
check(listEpisodes(from: [old, ancient, new, heard, streamed]) == [new.id, old.id, streamed.id],
      "descargados y a medias, del más nuevo al más viejo")

let numbers = Array(1...12)
check(page(of: numbers, at: 0, size: 5) == ListPage(items: [1, 2, 3, 4, 5], index: 0, hasPrevious: false, hasNext: true), "primera página")
check(page(of: numbers, at: 2, size: 5) == ListPage(items: [11, 12], index: 2, hasPrevious: true, hasNext: false), "última página")
check(page(of: numbers, at: 9, size: 5).index == 2, "página fuera de rango")
check(page(of: [Int](), at: 0, size: 5).items.isEmpty, "lista vacía")

let previous = "{\"podcasts\":[{\"id\":\"\(UUID().uuidString)\",\"title\":\"P\",\"colorHex\":\"000000\"}]}"
try Data(previous.utf8).write(to: file)
check(WidgetSummary.load(from: file).podcasts.count == 1, "un resumen anterior se sigue leyendo")
print("OK")
