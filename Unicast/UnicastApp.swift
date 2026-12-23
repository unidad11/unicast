import SwiftUI
import BackgroundTasks
import UserNotifications

/// Punto de entrada de Unicast.
@main
struct UnicastApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// La biblioteca y el reproductor se crean UNA sola vez, aquí, y todo lo demás usa estas
    /// mismas instancias. Antes se creaban en el `@State` y se leían dentro de `init()`, dando por
    /// hecho que era la misma instancia que luego instala SwiftUI — y NO lo es (comprobado el
    /// 2026-09-30 comparando `ObjectIdentifier`): había dos bibliotecas vivas a la vez. Lo que se
    /// hacía de noche (vía `processing`, Atajos, descargas terminadas) iba a una copia fantasma
    /// que machacaba el archivo de la otra; el episodio detectado a las 00:20 se perdía y se
    /// volvía a descargar entero hacia las 5:00.
    private static let sharedStore = AppStore.loadOrSample()
    private static let sharedPlayer = AudioPlayer()

    @State private var store = UnicastApp.sharedStore
    @State private var audioPlayer = UnicastApp.sharedPlayer
    @State private var downloadManager = DownloadManager.shared
    @State private var colorExtractor = ColorExtractor()
    @State private var notificationDelegate = NotificationDelegate()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // BGProcessingTask no tiene atajo en SwiftUI (`.backgroundTask` solo cubre refresco y
        // sesiones URL), así que su handler vive en AppDelegate — sin @Environment ahí, se le
        // pasa el trabajo por esta closure. Se capturan las instancias únicas (ver `sharedStore`),
        // no lo que devuelva el `@State` aquí dentro, que puede ser otra copia.
        let store = Self.sharedStore
        let downloadManager = DownloadManager.shared
        let audioPlayer = Self.sharedPlayer
        AppDelegate.onProcessingTask = {
            // La cita siguiente se pide LO PRIMERO, no al final. Una cita concedida se consume, y
            // si iOS suspende la app a mitad del refresco (cosa que pasa) nunca se llegaba a la
            // línea del final: se gastaba la cita y no quedaba ninguna pedida, así que la vía
            // larga se apagaba sola hasta que el usuario abriera la app a mano.
            BackgroundScheduling.scheduleAll()
            let start = Date()
            let summary = await store.refresh(downloads: downloadManager)
            WakeLog.record(WakeEvent(date: start, trigger: .processing,
                                      podcastsChanged: summary.changed, podcastsFailed: summary.failed,
                                      durationSeconds: Date().timeIntervalSince(start),
                                      networkSeconds: summary.networkSeconds,
                                      fastestDetectionSeconds: summary.fastestDetectionSeconds))
            // Con el guardado en una cola aparte, terminar aquí sin esperar significa que iOS
            // puede suspender el proceso con los 10 MB a medio escribir — y se perdería justo el
            // refresco nocturno, que es el que importa.
            Persistence.flush()
        }
        // Disparo desde la automatización de Atajos (RefreshPodcastsIntent). No toca nada si hay
        // audio sonando: no vale la pena arriesgarse a cortar la reproducción por adelantar un
        // refresco que de todas formas volverá a intentarse en la próxima cita. El candado
        // `isRefreshing` de Store ya evita que esto se pise con las otras tres vías.
        AppDelegate.onShortcutRefresh = {
            // Era la única de las cuatro vías que no pedía cita, y encima corre de madrugada con
            // el móvil quieto: el mejor momento posible para pedirla.
            BackgroundScheduling.scheduleAll()
            guard !audioPlayer.isPlaying else { return }
            let start = Date()
            let summary = await store.refresh(downloads: downloadManager)
            WakeLog.record(WakeEvent(date: start, trigger: .shortcut,
                                      podcastsChanged: summary.changed, podcastsFailed: summary.failed,
                                      durationSeconds: Date().timeIntervalSince(start),
                                      networkSeconds: summary.networkSeconds,
                                      fastestDetectionSeconds: summary.fastestDetectionSeconds))
            Persistence.flush()   // ver arriba: no terminar con el guardado a medias
        }
        // Estas tres tienen que estar listas ANTES de que iOS pueda despertar la app en segundo
        // plano puro (sin montar ninguna pantalla) — por eso van aquí y no en `.onAppear`, que NO
        // se ejecuta en ese caso. Antes vivían en `.onAppear` y esa era la fuga real: una descarga
        // que terminaba de madrugada se guardaba bien en disco pero nunca se marcaba como
        // descargada, así que el siguiente refresco la volvía a bajar ENTERA — y así una y otra
        // vez, varias veces al día, hasta que el usuario abría la app a mano y `.onAppear` corría.
        downloadManager.onFinished = { id in
            store.markDownloaded(id)
            store.save()
        }
        downloadManager.onFailed = { id in store.markDownloadFailed(id) }
        // El orden importa: primero se rescata el audio que quedara en la carpeta vieja (Caches)
        // y se tiran los restos de descargas fallidas, y SOLO DESPUÉS se repasa qué hay en disco.
        // Al revés —que es como estaba, con esto en `.onAppear`— el repaso daba por perdidos
        // episodios cuyo mp3 seguía vivo en la carpeta antigua, los marcaba "no descargado" y los
        // volvía a bajar enteros.
        // Todo esto va aquí y no en `.onAppear`: al arrancar desde el widget no hay pantalla.
        Self.connectPlayer(audioPlayer, to: store)
        // Deja los datos del widget listos con solo abrir la app, sin esperar a que se guarde algo.
        WidgetBridge.publish(store: store, player: audioPlayer)
        DownloadManager.migrateLegacyFiles()
        DownloadManager.cleanUpInvalidFiles()
        // El repaso espera a saber qué tiene iOS en vuelo. Antes se lanzaba justo después de pedir
        // la lista, que llega de forma asíncrona, así que corría con la lista vacía y podía encolar
        // por segunda vez un mp3 que ya se estaba bajando.
        downloadManager.attachBackgroundSession {
            store.reconcileDownloads(using: downloadManager)
        }
    }

    @MainActor private static var widgetRequests = RequestCounter()

    /// Une el reproductor con la biblioteca y con el widget.
    @MainActor
    private static func connectPlayer(_ player: AudioPlayer, to store: AppStore) {
        // Guarda la posición al pausar y cada poco mientras suena.
        player.onPositionUpdate = { id, time in
            store.updatePlaybackPosition(id, time)
            store.save()
        }
        // Los capítulos (JSON aparte) se guardan para no volver a descargarlos.
        player.onChaptersLoaded = { id, chapters in
            store.setChapters(chapters, for: id)
        }
        // Reproducción continua + autoborrado al terminar.
        player.onFinished = { id in
            let next = store.nextEpisode(after: id)
            store.handleFinished(id)
            if let next {
                let episode = store.enrich(next)
                store.nowPlaying = episode
                player.play(episode)
            }
        }
        store.onSaved = { WidgetBridge.publish(store: store, player: player) }
        player.onPlayingChanged = { WidgetBridge.publish(store: store, player: player) }
        WidgetPlayback.handler = { id in await toggleFromWidget(id, player: player, store: store) }
    }

    /// ▶ / pausa pedido desde el widget.
    @MainActor
    private static func toggleFromWidget(_ id: UUID, player: AudioPlayer, store: AppStore) async {
        let request = widgetRequests.next()
        if player.isPlaying, player.currentEpisode?.id == id {
            player.togglePlayPause()
            // iOS puede dormir la app al volver: el punto tiene que estar ya en disco.
            Persistence.flush()
            return
        }
        guard let found = store.episode(id: id) else {
            WidgetBridge.publish(store: store, player: player)
            return
        }
        let episode = store.enrich(found)
        store.nowPlaying = episode
        player.play(episode)
        // Sin conexión y sin descarga no llega a sonar: que no quede marcado como sonando.
        let started = await player.waitUntilPlaying(timeout: 8)
        // Si mientras tanto se pidió otra cosa, esta petición ya no manda.
        guard widgetRequests.isLatest(request), player.currentEpisode?.id == id else { return }
        if !started, player.isPlaying { player.togglePlayPause() }
        store.save()
        Persistence.flush()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(audioPlayer)
                .environment(downloadManager)
                .environment(colorExtractor)
                .preferredColorScheme(.light) // Unicast es clara por diseño (rediseño 2026)
                .onOpenURL { url in
                    // Toque en una carátula del widget. Un podcast que ya no se sigue no hace nada.
                    guard let id = podcastID(from: url), store.podcast(id: id) != nil else { return }
                    store.selectedTab = 0
                    store.isPlayerPresented = false
                    store.pendingPodcastID = id
                }
                .onChange(of: scenePhase) { _, phase in
                    downloadManager.appIsActive = (phase == .active)
                    if phase == .active {
                        // Lo que iOS tenga aparcado se relanza ya, y lo que falte (descargas que
                        // fallaron, audio que desapareció) se vuelve a pedir, aunque no haya
                        // episodios nuevos ni toque refrescar.
                        downloadManager.promoteDeferredDownloads {
                            store.retryMissingDownloads(using: downloadManager)
                        }
                        // Al volver a la app: refresco automático (si el último tiene >5 min).
                        // El aislamiento de verdad lo da `@MainActor` sobre `AppStore`, no este
                        // `Task`: una función `async` no aislada NO hereda el actor de quien la
                        // llama, cosa que este comentario daba por hecha y era falsa.
                        Task { @MainActor in
                            let start = Date()
                            guard let summary = await store.refreshIfStale(downloads: downloadManager) else { return }
                            WakeLog.record(WakeEvent(date: start, trigger: .foreground,
                                                      podcastsChanged: summary.changed, podcastsFailed: summary.failed,
                                                      durationSeconds: Date().timeIntervalSince(start),
                                                      networkSeconds: summary.networkSeconds,
                                                      fastestDetectionSeconds: summary.fastestDetectionSeconds))
                        }
                    } else {
                        if let episode = audioPlayer.currentEpisode {
                            let remaining = audioPlayer.duration - audioPlayer.currentTime
                            if audioPlayer.duration > 0, remaining < 40 {
                                store.handleFinished(episode.id)   // autoborrado si faltan <40s
                            } else {
                                store.updatePlaybackPosition(episode.id, audioPlayer.currentTime)
                            }
                        }
                        store.save()
                        Persistence.flush()   // que no se quede un guardado a medias al suspender
                        // Se vuelven a pedir las dos citas de segundo plano: la corta (~30 s) y
                        // la larga, que iOS reserva para cuando el móvil está quieto. Ninguna de
                        // las dos tiene hora garantizada; son dos oportunidades en vez de una.
                        BackgroundScheduling.scheduleAll()
                    }
                }
                .onAppear {
                    // Se piden las citas de segundo plano en CADA arranque, no solo al mandar la
                    // app al fondo: si el usuario nunca sale de la app "por la puerta buena", o si
                    // iOS ya consumió la cita anterior, antes no quedaba ninguna pedida. Va aquí y
                    // no en `init()` porque el manejador del refresco corto lo registra SwiftUI al
                    // montar la escena: pedirlo antes de eso se lo puede comer el sistema.
                    BackgroundScheduling.scheduleAll()
                    // Carátulas por adelantado, en segundo plano: así cuando se abre la biblioteca ya
                    // están en memoria, reducidas y decodificadas, y no salen "refrescándose" una a una.
                    let caratulas = store.podcasts.compactMap(\.artworkURL)
                    Task(priority: .utility) {
                        await ImageCache.shared.preload(caratulas)
                        guard !store.isSampleLibrary else { return }
                        for podcast in store.podcasts {
                            await store.repairCover(podcast)
                        }
                    }
                    // Huérfanos: audio bien descargado que se quedó sin episodio porque un
                    // refresco se cortó a mitad. Los que están descargándose AHORA se excluyen
                    // (siguen en la lista aunque su fichero final aún no exista o esté a medias).
                    // NUNCA con la biblioteca de ejemplo cargada: ahí TODO el audio real parecería
                    // huérfano y esta línea se llevaría por delante las descargas del usuario.
                    if !store.isSampleLibrary {
                        let validIDs = Set(store.podcasts.flatMap { $0.episodes.map(\.id) })
                            .union(downloadManager.downloading)
                        DownloadManager.cleanUpOrphans(validEpisodeIDs: validIDs)
                    }
                    // Recuerda el último episodio (lo deja listo, en pausa).
                    // Si el widget ya puso algo en marcha, no se toca.
                    if audioPlayer.currentEpisode == nil, let episode = store.nowPlaying {
                        audioPlayer.prepare(store.enrich(store.episode(id: episode.id) ?? episode))
                    }
                    // Al tocar la notificación de descarga, reproduce ese episodio (como Overcast).
                    notificationDelegate.store = store
                    notificationDelegate.audioPlayer = audioPlayer
                    UNUserNotificationCenter.current().delegate = notificationDelegate
                    // Permiso de notificaciones (aviso de descargas). Se omite en capturas de simulador.
                    if ProcessInfo.processInfo.environment["UNICAST_PREVIEW"] == nil {
                        Notifications.requestPermission()
                    }
                }
        }
        .backgroundTask(.appRefresh(BackgroundScheduling.refreshIdentifier)) {
            // iOS ejecuta esto en segundo plano cuando lo cree oportuno: refresca feeds y descarga.
            await refreshInBackground(trigger: .appRefresh)
        }
    }

    /// Quien garantiza que esto no se cruce con nada es `@MainActor` sobre la propia clase
    /// `AppStore`. Marcarlo aquí es solo coherencia: durante mucho tiempo estuvo SOLO aquí, y no
    /// servía de nada porque una función `async` no aislada no hereda el actor del llamante.
    @MainActor
    private func refreshInBackground(trigger: WakeEvent.Trigger) async {
        BackgroundScheduling.scheduleAll()   // primero la siguiente cita (ver onProcessingTask)
        let start = Date()
        let summary = await store.refresh(downloads: downloadManager)
        WakeLog.record(WakeEvent(date: start, trigger: trigger,
                                  podcastsChanged: summary.changed, podcastsFailed: summary.failed,
                                  durationSeconds: Date().timeIntervalSince(start),
                                  networkSeconds: summary.networkSeconds,
                                  fastestDetectionSeconds: summary.fastestDetectionSeconds))
        Persistence.flush()   // ver onProcessingTask: no terminar con el guardado a medias
    }
}
