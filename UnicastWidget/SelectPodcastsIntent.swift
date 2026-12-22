import AppIntents
import WidgetKit

/// Un podcast seguido, tal como aparece al editar el widget.
struct PodcastEntity: AppEntity {
    let id: UUID
    let title: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Podcast"
    static var defaultQuery = PodcastQuery()

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}

/// La lista sale del resumen que deja la app, no de la biblioteca.
struct PodcastQuery: EntityQuery {
    func entities(for identifiers: [UUID]) async throws -> [PodcastEntity] {
        all().filter { identifiers.contains($0.id) }
    }

    func suggestedEntities() async throws -> [PodcastEntity] { all() }

    private func all() -> [PodcastEntity] {
        guard let file = SharedContainer.summaryFile else { return [] }
        return WidgetSummary.load(from: file).podcasts
            .map { PodcastEntity(id: $0.id, title: $0.title) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}

/// "Editar widget": los cuatro podcasts.
struct SelectPodcastsIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Elegir podcasts"

    @Parameter(title: "Podcast 1") var podcast1: PodcastEntity?
    @Parameter(title: "Podcast 2") var podcast2: PodcastEntity?
    @Parameter(title: "Podcast 3") var podcast3: PodcastEntity?
    @Parameter(title: "Podcast 4") var podcast4: PodcastEntity?

    var selectedIDs: [UUID?] { [podcast1?.id, podcast2?.id, podcast3?.id, podcast4?.id] }
}
