import SwiftUI
import WidgetKit

/// Lo que se dibuja en un momento dado.
struct UnicastEntry: TimelineEntry {
    let date: Date
    let summary: WidgetSummary
    let selectedIDs: [UUID?]
    var browsedID: UUID? = nil
    var page = 0
}

/// Lee el resumen. Solo se recarga cuando la app avisa.
struct UnicastProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> UnicastEntry {
        UnicastEntry(date: .now, summary: .empty, selectedIDs: [nil, nil, nil, nil])
    }

    func snapshot(for configuration: SelectPodcastsIntent, in context: Context) async -> UnicastEntry {
        entry(configuration)
    }

    func timeline(for configuration: SelectPodcastsIntent, in context: Context) async -> Timeline<UnicastEntry> {
        Timeline(entries: [entry(configuration)], policy: .never)
    }

    private func entry(_ configuration: SelectPodcastsIntent) -> UnicastEntry {
        let summary = SharedContainer.summaryFile.map { WidgetSummary.load(from: $0) } ?? .empty
        return UnicastEntry(date: .now, summary: summary, selectedIDs: configuration.selectedIDs,
                            browsedID: BrowseState.podcastID, page: BrowseState.page)
    }
}

@main
struct UnicastWidgetBundle: WidgetBundle {
    var body: some Widget { UnicastWidget() }
}

struct UnicastWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: SharedContainer.widgetKind, intent: SelectPodcastsIntent.self,
                               provider: UnicastProvider()) { entry in
            UnicastWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Unicast")
        .description("Sigue escuchando y lanza tus podcasts.")
        .supportedFamilies([.systemLarge])
    }
}
