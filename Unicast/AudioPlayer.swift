import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import Observation

/// Motor de reproducción de audio (AVFoundation). Reproduce el episodio, lleva el tiempo,
/// y publica la info en la pantalla de bloqueo / isla (MPNowPlayingInfoCenter) y atiende
/// los controles del sistema y AirPods (MPRemoteCommandCenter): play/pausa y ±30 s.
@Observable
final class AudioPlayer {
    private(set) var currentEpisode: Episode?
    private(set) var isPlaying = false {
        didSet { if oldValue != isPlaying { onPlayingChanged?() } }
    }
    private(set) var currentTime: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    /// ¿Lo que suena sale de internet en vez del archivo descargado? Se enseña en el reproductor
    /// para que se pueda comprobar de un vistazo, sin tener que fiarse de la impresión.
    private(set) var isStreaming = false

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    /// Se llama al empezar o dejar de sonar (lo usa el widget).
    @ObservationIgnored var onPlayingChanged: (() -> Void)?
    /// Se llama cuando un episodio llega al final (para autoborrarlo).
    @ObservationIgnored var onFinished: ((UUID) -> Void)?
    /// Se llama para ir guardando la posición: al pausar y cada poco mientras suena.
    @ObservationIgnored var onPositionUpdate: ((UUID, TimeInterval) -> Void)?
    /// Se llama cuando se han descargado los capítulos de un episodio, para que se guarden en disco.
    @ObservationIgnored var onChaptersLoaded: ((UUID, [Chapter]) -> Void)?
    @ObservationIgnored private var artworkImage: UIImage?
    /// El objeto de portada ya construido para el Now Playing (pantalla de bloqueo / isla): se crea
    /// una sola vez por imagen, no en cada actualización (cada medio segundo), para que un cambio
    /// de imagen entre capítulos se vea limpio en vez de reconstruirse sin necesidad.
    @ObservationIgnored private var nowPlayingArtwork: MPMediaItemArtwork?
    @ObservationIgnored private var lastArtworkURL: URL?
    /// Salto pendiente hasta que el audio esté listo, y el vigía que avisa de que ya lo está.
    @ObservationIgnored private var pendingSeek: TimeInterval?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    /// ¿Hay que empezar a sonar en cuanto termine ese salto pendiente?
    @ObservationIgnored private var playWhenSeekCompletes = false
    /// Última posición que se mandó guardar (para no escribir en disco a cada instante).
    @ObservationIgnored private var lastSavedTime: TimeInterval = 0

    /// Imagen de la sección que suena ahora mismo (según el minuto actual), si el episodio trae capítulos con imagen.
    var currentChapterArtworkURL: URL? {
        guard let chapters = currentEpisode?.chapters, !chapters.isEmpty else { return nil }
        return chapters.filter { $0.start <= currentTime }.max(by: { $0.start < $1.start })?.imageURL
    }

    init() {
        configureSession()
        addTimeObserver()
        setupRemoteCommands()
        NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self, let id = self.currentEpisode?.id else { return }
            // Hay que mirar QUÉ item ha terminado. La notificación la manda el propio AVPlayerItem
            // y puede llegar con retraso; si en ese hueco el usuario ha cambiado de episodio, sin
            // este filtro se daba por terminado —y se BORRABA— el episodio recién elegido, que no
            // había sonado ni un segundo.
            guard let item = notification.object as? AVPlayerItem,
                  item === self.player.currentItem else { return }
            self.isPlaying = false
            self.onFinished?(id)
        }
        // Al quitarse los AirPods (o quedarse sin batería, o salir de rango) iOS pasa la salida al
        // altavoz del iPhone. Sin esto, el podcast seguía sonando a todo volumen por el altavoz:
        // el susto clásico en el metro. La categoría .playback NO hace esto sola.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self,
                  let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable else { return }
            self.player.pause()
            self.isPlaying = false
            self.savePosition()
            self.updateNowPlaying()
        }
        // Llamadas, avisos de Siri, etc.: sin esto, al colgar el sistema puede darle el control
        // a otra app (Apple Music) en vez de devolvérselo a Unicast.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] notification in
            self?.handleInterruption(notification)
        }
        // Quitarse los AirPods o desconectar el coche: iOS pausa el audio por su cuenta, sin
        // pasar por el botón de pausa. Antes la app seguía creyendo que sonaba y no apuntaba
        // dónde se había quedado.
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let self,
                  let value = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  AVAudioSession.RouteChangeReason(rawValue: value) == .oldDeviceUnavailable else { return }
            if let time = self.player.currentItem?.currentTime().seconds, time.isFinite, self.pendingSeek == nil {
                self.currentTime = time
            }
            self.isPlaying = false
            self.savePosition()
            self.updateNowPlaying()
        }
    }

    /// Carga un episodio sin reproducir (para "recordar el último" al abrir la app).
    func prepare(_ episode: Episode) {
        // Guarda dónde se quedó el anterior ANTES de cambiar. Sin esto, cambiar de episodio sin
        // pausar perdía hasta 30 s de progreso (lo que va de un guardado automático al siguiente).
        if let current = currentEpisode, current.id != episode.id { savePosition() }
        currentEpisode = episode
        lastArtworkURL = nil
        duration = episode.duration
        currentTime = episode.playbackPosition
        // Si está descargado, reproduce el archivo local; si no, hace streaming.
        let isLocal = DownloadManager.isDownloaded(episode.id)
        let source = isLocal ? DownloadManager.localURL(for: episode.id) : episode.audioURL
        isStreaming = !isLocal && source != nil
        if let url = source {
            let item = Self.makeItem(url: url, isLocal: isLocal)
            player.replaceCurrentItem(with: item)
            observeStatus(of: item, seekTo: episode.playbackPosition)
        } else {
            // Un episodio sin audio (feed sin <enclosure>, o URL ilegible) NO puede dejar cargado
            // el item anterior: seguiría sonando el episodio de antes con la identidad del nuevo,
            // y el autoborrado acabaría borrando un episodio que el usuario no ha escuchado.
            clearPlayerItem()
        }
        lastSavedTime = episode.playbackPosition
        isPlaying = false
        refreshArtworkIfNeeded()
        updateNowPlaying()
        loadChaptersIfNeeded()
    }

    /// Actualiza los capítulos del episodio en curso (p.ej. tras descargarlos del JSON aparte)
    /// y refresca la portada al momento si toca cambiar de imagen.
    func updateChapters(_ chapters: [Chapter], for episodeID: UUID) {
        guard currentEpisode?.id == episodeID else { return }
        currentEpisode?.chapters = chapters
        refreshArtworkIfNeeded()
    }

    /// Si el episodio trae capítulos en un JSON aparte (Podcasting 2.0) que aún no se han pedido,
    /// los descarga ya al prepararlo. Antes solo se pedían al abrir la hoja de "Capítulos", así que
    /// hasta que el usuario la abría, la portada (también la del Now Playing: pantalla de bloqueo
    /// e isla) se quedaba siempre con el logo del podcast en vez de la imagen de cada sección.
    private func loadChaptersIfNeeded() {
        guard let episode = currentEpisode, episode.chapters.isEmpty, let url = episode.chaptersURL else { return }
        let episodeID = episode.id
        let colorHex = episode.colorHex
        Task { [weak self] in
            let chapters = await PodcastService.fetchChapters(from: url, colorHex: colorHex)
            guard !chapters.isEmpty else { return }
            await MainActor.run {
                self?.onChaptersLoaded?(episodeID, chapters)
                self?.updateChapters(chapters, for: episodeID)
            }
        }
    }

    /// Reproduce un episodio (desde donde se quedó).
    func play(_ episode: Episode) {
        try? AVAudioSession.sharedInstance().setActive(true)
        let sameEpisode = currentEpisode?.id == episode.id
        if mustReload(sameEpisode: sameEpisode, itemFailed: itemFailed) {
            var episode = episode
            if sameEpisode, currentTime > 0 { episode.playbackPosition = currentTime }
            prepare(episode)
        } else {
            switchToLocalFileIfAvailable()
        }
        // Sin nada cargado no hay nada que reproducir: no dejes la app diciendo que suena.
        guard player.currentItem != nil else {
            isPlaying = false
            updateNowPlaying()
            return
        }
        // Si aún falta colocar el episodio donde se dejó, espera a ese salto para sonar: si no,
        // se oiría un instante del principio y después el brinco.
        if pendingSeek != nil {
            playWhenSeekCompletes = true
        } else {
            player.playImmediately(atRate: 1.0)   // arranca en cuanto el audio esté listo
        }
        isPlaying = true
        updateNowPlaying()
    }

    private var itemFailed: Bool { player.currentItem?.status == .failed }

    private var sample: PlaybackSample {
        PlaybackSample(itemReady: player.currentItem?.status == .readyToPlay, seekPending: pendingSeek != nil,
                       isPlaying: player.timeControlStatus == .playing, time: player.currentTime().seconds)
    }

    /// Espera a que el audio suene de verdad. Desde el widget hay que hacerlo antes de
    /// devolver el control a iOS, o puede dormir la app sin que haya empezado.
    @MainActor
    func waitUntilPlaying(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var first: PlaybackSample?
        while Date() < deadline, !itemFailed {
            let latest = sample
            if let first, hasStarted(from: first, to: latest) { return true }
            // La referencia es la primera muestra con el audio ya cargado y colocado.
            if first == nil, latest.itemReady, !latest.seekPending { first = latest }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    func togglePlayPause() {
        if !isPlaying, itemFailed, let episode = currentEpisode { return play(episode) }
        if !isPlaying { switchToLocalFileIfAvailable() }
        isPlaying.toggle()
        if isPlaying {
            // Recién abierta la app, el episodio puede estar aún colocándose: sonar ya haría
            // oír un trozo del principio. Se espera a que termine el salto.
            if pendingSeek != nil { playWhenSeekCompletes = true } else { player.play() }
        } else {
            playWhenSeekCompletes = false
            player.pause()
            savePosition()   // al pausar, apunta ya dónde se quedó
        }
        updateNowPlaying()
    }

    /// Lleva la reproducción a un segundo concreto (la barra de progreso).
    func seek(to seconds: TimeInterval) {
        currentTime = min(max(0, seconds), duration)
        // Si el episodio aún se está colocando donde se dejó, el nuevo punto sustituye a ese.
        if pendingSeek != nil {
            pendingSeek = currentTime
        } else {
            seekPlayer(to: currentTime)
        }
        refreshArtworkIfNeeded()
        updateNowPlaying()
    }

    /// Salta hacia delante o atrás (±30 s).
    func skip(by seconds: TimeInterval) {
        seek(to: currentTime + seconds)
    }

    // MARK: - Privado

    /// El origen del audio (archivo o internet) se decidía UNA vez, al preparar el episodio, y
    /// no se volvía a mirar. Caso real: al abrir la app se prepara el último episodio mientras
    /// su descarga aún está en marcha → queda preparado por streaming. La descarga termina, la
    /// lista ya muestra la marca verde... y al darle al play seguía sonando desde internet.
    /// Ahora, al reanudar, si el archivo ya está en el móvil se cambia a él en el mismo punto.
    private func switchToLocalFileIfAvailable() {
        guard isStreaming, var episode = currentEpisode, DownloadManager.isDownloaded(episode.id) else { return }
        episode.playbackPosition = currentTime
        prepare(episode)
    }

    /// Crea el elemento de audio. Con el archivo descargado se pide TIEMPO PRECISO
    /// (`AVURLAssetPreferPreciseDurationAndTimingKey`), y esa es la causa de fondo de que al
    /// retomar un episodio días después "volviera atrás" 5-6 minutos:
    ///
    /// Casi todos los podcasts son mp3 de bitrate variable (VBR). Sin tiempo preciso, iOS no sabe
    /// en qué byte cae el minuto 35: lo ESTIMA con el bitrate medio y salta ahí. El marcador dice
    /// 35:00 (y así se sigue guardando), pero lo que suena es el minuto 29-30. Mientras la app
    /// sigue viva no pasa nada, porque el audio no se recoloca; pero tras unos días iOS la ha
    /// cerrado, al abrirla hay que saltar a la posición guardada... y ahí aparece el desfase.
    /// Pedir tiempo preciso obliga a iOS a leer el archivo de verdad (en un mp3 local tarda
    /// un instante) y el salto cae en el segundo exacto. Al streaming no se le aplica: le
    /// obligaría a bajarse el episodio entero antes de empezar a sonar.
    private static func makeItem(url: URL, isLocal: Bool) -> AVPlayerItem {
        guard isLocal else { return AVPlayerItem(url: url) }
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        return AVPlayerItem(asset: asset)
    }

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
    }

    /// Lleva el reproductor a un segundo concreto. `precise` (sin margen de tolerancia) se usa al
    /// retomar un episodio: con el margen por defecto iOS puede dejarlo caer unos segundos antes,
    /// que es justo lo que se notaba en los episodios largos.
    private func seekPlayer(to seconds: TimeInterval, precise: Bool = false, completion: (() -> Void)? = nil) {
        let target = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        if precise {
            player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                DispatchQueue.main.async { completion?() }
            }
        } else {
            player.seek(to: target)
            completion?()
        }
    }

    /// Salta a la posición guardada, pero SOLO cuando el audio esté de verdad listo.
    /// A un mp3 de varias horas le lleva un instante leer su índice interno; si se le pide el salto
    /// antes de tiempo, iOS lo descarta sin avisar y el episodio arranca donde le parece.
    private func observeStatus(of item: AVPlayerItem, seekTo seconds: TimeInterval) {
        statusObservation?.invalidate()
        statusObservation = nil
        pendingSeek = seconds > 0 ? seconds : nil
        // El vigía se instala SIEMPRE, también cuando el episodio empieza desde cero. Antes solo se
        // ponía si había una posición guardada a la que saltar, así que un archivo corrupto o una
        // URL caída en un episodio que se estrenaba dejaban la app diciendo "reproduciendo" para
        // siempre: sin sonido, sin barra que avanzara y sin ningún aviso.
        statusObservation = item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            guard status == .readyToPlay || status == .failed else { return }
            DispatchQueue.main.async {
                // Si mientras tanto se ha cambiado de episodio, esto ya no va con nosotros.
                guard let self, self.player.currentItem === item else { return }
                self.statusObservation?.invalidate()
                self.statusObservation = nil
                // Si el archivo no se puede abrir, no dejes la app diciendo que suena.
                guard status == .readyToPlay else {
                    self.pendingSeek = nil
                    self.playWhenSeekCompletes = false
                    self.isPlaying = false
                    self.updateNowPlaying()
                    return
                }
                guard self.pendingSeek != nil else {
                    // Listo y sin salto pendiente: si estaba esperando para sonar, que suene.
                    if self.playWhenSeekCompletes {
                        self.playWhenSeekCompletes = false
                        self.player.playImmediately(atRate: 1.0)
                    }
                    return
                }
                self.performPendingSeek(on: item)
            }
        }
    }

    /// Hace el salto pendiente (preciso) y, al terminar, arranca si se había pedido play.
    /// `pendingSeek` sigue puesto hasta que el salto TERMINA: así el reloj de la app no se pisa
    /// con el 0:00 que marca el reproductor mientras se coloca. Si mientras tanto se pidió otro
    /// punto (barra, ±30 s), se encadena un salto más hasta ese.
    private func performPendingSeek(on item: AVPlayerItem) {
        guard let target = pendingSeek, player.currentItem === item else { return }
        seekPlayer(to: target, precise: true) { [weak self] in
            guard let self, self.player.currentItem === item, let latest = self.pendingSeek else { return }
            guard latest == target else { self.performPendingSeek(on: item); return }
            self.pendingSeek = nil
            self.currentTime = target
            guard self.playWhenSeekCompletes else { return }
            self.playWhenSeekCompletes = false
            self.player.playImmediately(atRate: 1.0)
        }
    }

    /// Vacía el reproductor y cancela lo que estuviera pendiente.
    private func clearPlayerItem() {
        statusObservation?.invalidate()
        statusObservation = nil
        pendingSeek = nil
        playWhenSeekCompletes = false
        player.replaceCurrentItem(with: nil)
    }

    /// Manda guardar dónde va la reproducción (la app lo escribe en disco).
    private func savePosition() {
        guard let id = currentEpisode?.id, currentTime > 0 else { return }
        lastSavedTime = currentTime
        onPositionUpdate?(id, currentTime)
    }

    /// Al empezar la interrupción (llamada, etc.) el sistema ya pausa el audio por su cuenta;
    /// aquí solo reflejamos ese pausado. Al terminar, si el sistema dice que es buen momento
    /// para seguir (`.shouldResume`), Unicast recupera el control y sigue sonando solo.
    private func handleInterruption(_ notification: Notification) {
        guard let info = notification.userInfo,
              let typeValue = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue)
        else { return }
        switch type {
        case .began:
            isPlaying = false
            savePosition()   // una llamada puede acabar con la app cerrada: apunta el sitio ya
            updateNowPlaying()
        case .ended:
            let optionsValue = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            guard AVAudioSession.InterruptionOptions(rawValue: optionsValue).contains(.shouldResume) else { return }
            try? AVAudioSession.sharedInstance().setActive(true)
            player.play()
            isPlaying = true
            updateNowPlaying()
        @unknown default:
            break
        }
    }

    private func addTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            guard let self else { return }
            // Mientras el episodio aún no se ha colocado donde se dejó, el reproductor marca 0:00.
            // Si se copiara aquí, al salir de la app en ese instante se guardaría 0 (o un punto
            // intermedio) encima de la posición buena y se perdería el sitio.
            guard self.pendingSeek == nil else { return }
            self.currentTime = time.seconds.isFinite ? time.seconds : 0
            if let itemDuration = self.player.currentItem?.duration.seconds,
               itemDuration.isFinite, itemDuration > 0 {
                self.duration = itemDuration
            }
            // Guarda la posición cada 30 s: si la app se cierra de golpe, no se pierde el sitio.
            if self.isPlaying, abs(self.currentTime - self.lastSavedTime) >= 30 { self.savePosition() }
            self.refreshArtworkIfNeeded()
            self.updateNowPlaying()
        }
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        // Play y pausa son órdenes concretas, no un interruptor: si ambas alternaban, unos AirPods
        // o el coche podían mandar "play" estando ya sonando... y pausarlo.
        center.playCommand.addTarget { [weak self] _ in
            guard let self, !self.isPlaying else { return .success }
            self.togglePlayPause()
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            guard let self, self.isPlaying else { return .success }
            self.togglePlayPause()
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak self] _ in self?.skip(by: 30); return .success }
        center.skipBackwardCommand.preferredIntervals = [30]
        center.skipBackwardCommand.addTarget { [weak self] _ in self?.skip(by: -30); return .success }
        // Algunos AirPods/mandos mandan next/previous: los tratamos como ±30 s.
        center.nextTrackCommand.addTarget { [weak self] _ in self?.skip(by: 30); return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.skip(by: -30); return .success }
        // Arrastrar la barra desde la pantalla de bloqueo, el centro de control o el coche. iOS
        // pintaba la barra igualmente (porque se publican tiempo y duración), pero al arrastrarla
        // volvía sola a su sitio: no había nadie atendiendo la orden.
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let self, let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            self.seek(to: event.positionTime)
            return .success
        }
    }

    /// Decide qué imagen toca mostrar ahora (la de la sección en curso, o si no, la del episodio)
    /// y solo recarga si de verdad ha cambiado (evita pedir la misma imagen cada medio segundo).
    private func refreshArtworkIfNeeded() {
        let target = currentChapterArtworkURL ?? currentEpisode?.artworkURL
        guard target != lastArtworkURL else { return }
        lastArtworkURL = target
        loadArtwork(target)
    }

    /// Descarga la carátula (pasando por la caché de disco compartida, para no repetir la
    /// petición si ya se había visto esa imagen antes) y refresca la info de la pantalla de
    /// bloqueo / isla.
    private func loadArtwork(_ url: URL?) {
        artworkImage = nil
        nowPlayingArtwork = nil
        guard let url else { updateNowPlaying(); return }
        Task { [weak self] in
            guard let image = await ImageCache.shared.image(for: url) else { return }
            await MainActor.run {
                // Si mientras bajaba ya tocaba mostrar otra imagen (cambio de capítulo), se descarta.
                guard let self, self.lastArtworkURL == url else { return }
                self.artworkImage = image
                self.nowPlayingArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                self.updateNowPlaying()
            }
        }
    }

    private func updateNowPlaying() {
        guard let episode = currentEpisode else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: episode.title,
            MPMediaItemPropertyArtist: episode.podcastTitle,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        if let artwork = nowPlayingArtwork {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
