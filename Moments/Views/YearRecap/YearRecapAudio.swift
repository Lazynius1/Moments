import AVFoundation
import Foundation

/// Música original del resumen en bucle. Arranca en `.ambient` (respeta el modo silencio);
/// si la persona activa el sonido a mano pasa a `.playback`.
@MainActor
final class YearRecapMusic: ObservableObject {
    @Published private(set) var isMuted = false

    private var player: AVAudioPlayer?
    private let audioSession = MomentsAudioSessionLease()
    private var activationTask: Task<Void, Never>?
    private var interruptionObserver: NSObjectProtocol?
    private var userInitiated = false
    private var wantsPlayback = false

    init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: MomentsAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.suspend() }
        }
    }

    func start() {
        wantsPlayback = true
        guard !isMuted else { return }
        play()
    }

    func toggleMute() {
        isMuted.toggle()
        if isMuted {
            suspend()
        } else {
            userInitiated = true
            if wantsPlayback { play() }
        }
    }

    /// Pausa temporal (fondo, creador de historias…). `resume()` respeta el mute.
    func suspend() {
        activationTask?.cancel()
        activationTask = nil
        player?.pause()
        audioSession.deactivate()
    }

    func resume() {
        guard wantsPlayback, !isMuted else { return }
        play()
    }

    func stop() {
        wantsPlayback = false
        suspend()
        player?.stop()
        player = nil
    }

    private func play() {
        if player == nil {
            guard let url = Bundle.main.url(forResource: "recap_music", withExtension: "mp3")
                    ?? Bundle.main.url(forResource: "recap_music", withExtension: "mp3", subdirectory: "Audio"),
                  let created = try? AVAudioPlayer(contentsOf: url) else { return }
            created.numberOfLoops = -1
            created.volume = 0.8
            created.prepareToPlay()
            player = created
        }
        activationTask?.cancel()
        let category: AVAudioSession.Category = userInitiated ? .playback : .ambient
        activationTask = Task { @MainActor [weak self] in
            guard let self, await self.audioSession.activate(category: category),
                  !Task.isCancelled, self.wantsPlayback, !self.isMuted else { return }
            self.player?.play()
        }
    }

    deinit {
        activationTask?.cancel()
        player?.stop()
        audioSession.deactivate()
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
    }
}
