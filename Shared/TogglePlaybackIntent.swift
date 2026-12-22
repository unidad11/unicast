import AppIntents

/// Lo que hará la app cuando el widget pida reproducir o pausar un episodio.
enum WidgetPlayback {
    @MainActor static var handler: ((UUID) async -> Void)?
}

/// Botón ▶ / pausa del widget. iOS lo ejecuta en la app, sin abrirla.
struct TogglePlaybackIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "Reproducir o pausar en Unicast"
    static var isDiscoverable = false

    @Parameter(title: "Episodio") var episodeID: String

    init() {}

    init(episodeID: UUID) {
        self.episodeID = episodeID.uuidString
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        if let id = UUID(uuidString: episodeID) { await WidgetPlayback.handler?(id) }
        return .result()
    }
}
