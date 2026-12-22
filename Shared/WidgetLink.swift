import Foundation

/// Enlace que abre un podcast dentro de Unicast.
func podcastURL(_ id: UUID) -> URL {
    URL(string: "unicast://podcast/\(id.uuidString)")!
}

/// El podcast al que apunta un enlace del widget, o nada si es otra cosa.
func podcastID(from url: URL) -> UUID? {
    guard url.scheme == "unicast", url.host == "podcast" else { return nil }
    return UUID(uuidString: url.lastPathComponent)
}
