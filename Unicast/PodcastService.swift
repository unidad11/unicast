import Foundation

/// Servicio de podcasts: buscar en el directorio público de iTunes/Apple Podcasts
/// y descargar/parsear feeds RSS. Todo con URLSession nativo, sin dependencias.
enum PodcastService {

    /// Busca podcasts por nombre en la iTunes Search API.
    static func search(_ term: String, country: String = "US") async -> [SearchResult] {
        let cleaned = term.trimmed
        guard !cleaned.isEmpty,
              var components = URLComponents(string: "https://itunes.apple.com/search")
        else { return [] }
        components.queryItems = [
            URLQueryItem(name: "term", value: cleaned),
            URLQueryItem(name: "media", value: "podcast"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: "25")
        ]
        guard let url = components.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
              let response = try? JSONDecoder().decode(ITunesResponse.self, from: data)
        else { return [] }
        return response.results.filter { $0.feedUrl != nil }
    }

    /// Descarga y parsea un feed RSS, devolviendo el podcast con sus episodios.
    static func fetchPodcast(feedURL: URL, colorHex: String = "5B5BD6",
                             user: String? = nil, password: String? = nil) async -> Podcast? {
        if case .fetched(let podcast, _, _) = await fetchIfChanged(feedURL: feedURL, colorHex: colorHex,
                                                                    user: user, password: password,
                                                                    etag: nil, lastModified: nil) {
            return podcast
        }
        return nil
    }

    /// Igual que `fetchPodcast`, pero condicional: si se pasa el `etag`/`lastModified` que el
    /// servidor dio la última vez, y el feed no ha cambiado desde entonces, responde 304 SIN
    /// mandar el XML — nos ahorramos bajar y parsear el feed entero. Es el mismo truco que usa
    /// Overcast para no repetir descargas cuando no hay nada nuevo (ver overcast.fm/podcasterinfo).
    static func fetchIfChanged(feedURL: URL, colorHex: String = "5B5BD6",
                               user: String? = nil, password: String? = nil,
                               etag: String?, lastModified: String?) async -> FeedFetchResult {
        // Algunos feeds antiguos van en http:// (iOS los bloquea por seguridad); casi todos
        // responden igual de bien por https, así que probamos esa versión primero.
        let secureURL = feedURL.securedHTTPS
        var request = URLRequest(url: secureURL)
        request.cachePolicy = .reloadIgnoringLocalCacheData   // feed SIEMPRE fresco (como Overcast)
        // Límite corto: en el refresco en segundo plano, un solo feed caído no debe comerse
        // todo el tiempo que el sistema da (por defecto son 60s, demasiado para eso).
        request.timeoutInterval = 20
        // Podcast privado: autenticación básica (usuario y contraseña).
        if let user, let password, !user.isEmpty,
           let credentials = "\(user):\(password)".data(using: .utf8) {
            request.setValue("Basic \(credentials.base64EncodedString())", forHTTPHeaderField: "Authorization")
        }
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse else { return .failed }
        if http.statusCode == 304 { return .notModified }
        guard (200...299).contains(http.statusCode),
              let podcast = RSSParser(feedURL: secureURL, colorHex: colorHex).parse(data: data)
        else { return .failed }
        return .fetched(podcast, etag: http.value(forHTTPHeaderField: "ETag"),
                        lastModified: http.value(forHTTPHeaderField: "Last-Modified"))
    }

    /// Descarga y decodifica un archivo de capítulos "Podcasting 2.0" (`podcast:chapters` del RSS).
    static func fetchChapters(from url: URL, colorHex: String) async -> [Chapter] {
        guard let (data, _) = try? await URLSession.shared.data(from: url.securedHTTPS),
              let document = try? JSONDecoder().decode(ChaptersDocument.self, from: data)
        else { return [] }
        return document.chapters.map {
            Chapter(title: $0.title, start: $0.startTime, colorHex: colorHex,
                    imageURL: $0.img.flatMap { URL(string: $0)?.securedHTTPS },
                    linkURL: $0.url.flatMap(URL.init(string:)))
        }
    }

    /// Detecta las categorías de lo que sigue el usuario y, por cada una, propone podcasts de
    /// esa categoría que aún no sigue. `country` elige la tienda (ES = español, US = inglés).
    /// ⚠️ SUSTITUIDA el 24/11/2026 por `DescubrirEngine.recomendar` (esta solo buscaba el nombre de la categoría).
    /// Se conserva por si hiciera falta volver atrás; ya no la llama ninguna pantalla.
    static func discover(from podcasts: [Podcast], country: String) async -> [GenreSection] {
        // Categorías de hasta 6 seguidos (con el nombre en el idioma de la tienda consultada).
        var genreCounts: [String: Int] = [:]
        for podcast in podcasts.prefix(6) {
            if let match = await search(podcast.title, country: country).first,
               let genre = match.primaryGenreName {
                genreCounts[genre, default: 0] += 1
            }
        }
        // Hasta 4 categorías, las más repetidas primero.
        let topGenres = genreCounts.sorted { $0.value > $1.value }.prefix(4).map(\.key)
        guard !topGenres.isEmpty else { return [] }
        // Por cada categoría, podcasts de ese estilo que el usuario aún NO sigue (sin repetir).
        let followed = Set(podcasts.map(\.title))
        var seen = Set<Int>()
        var sections: [GenreSection] = []
        for genre in topGenres {
            var results: [SearchResult] = []
            for result in await search(genre, country: country)
            where !followed.contains(result.collectionName) && seen.insert(result.id).inserted {
                results.append(result)
            }
            if !results.isEmpty {
                sections.append(GenreSection(genre: genre, results: Array(results.prefix(8))))
            }
        }
        return sections
    }
}

/// Resultado de comprobar un feed contra la copia que ya se tenía (refresco condicional).
enum FeedFetchResult {
    case notModified                                                  // 304: nada que hacer
    case fetched(Podcast, etag: String?, lastModified: String?)       // hay podcast nuevo que fusionar
    case failed                                                       // error de red, timeout, etc.
}

/// Un grupo de recomendaciones de Descubrir, bajo el nombre de su categoría.
struct GenreSection: Identifiable {
    let genre: String
    let results: [SearchResult]
    var id: String { genre }
}

/// Formato "Podcasting 2.0" de capítulos en JSON aparte (https://podcastindex.org/namespace/1.0#chapters).
struct ChaptersDocument: Decodable {
    let chapters: [ChapterJSON]
}

struct ChapterJSON: Decodable {
    let title: String
    let startTime: TimeInterval
    let img: String?
    let url: String?
}

/// Respuesta de la iTunes Search API.
struct ITunesResponse: Decodable {
    let results: [SearchResult]
}

/// Un podcast encontrado en el directorio de iTunes.
struct SearchResult: Decodable, Identifiable, Hashable {
    let collectionId: Int
    let collectionName: String
    let artistName: String
    let feedUrl: String?
    let artworkUrl100: String?
    let artworkUrl600: String?
    let primaryGenreName: String?
    // Datos extra (opcionales; solo vienen de la búsqueda/consulta de Apple): los usa Descubrir.
    let genreIds: [String]?
    let genres: [String]?
    let releaseDate: String?     // última publicación (ISO 8601)
    let trackCount: Int?         // nº de episodios

    var id: Int { collectionId }
    var artwork: URL? { [artworkUrl600, artworkUrl100].compactMap { $0.flatMap { URL.cover($0) } }.first }
    var feed: URL? { feedUrl.flatMap(URL.init(string:)) }
}
