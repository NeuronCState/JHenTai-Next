import AVFoundation
import Foundation

/// Identifies the latest speech request of the reader, so results arriving after
/// a page turn, gallery switch, stop or newer request are dropped.
struct ReaderSpeechRequestGate: Sendable {
    struct Ticket: Sendable, Equatable {
        let id: Int
        let sessionId: String?
        let pageIndex: Int
    }

    private var latestId = 0
    private(set) var hasPendingRequest = false

    mutating func begin(sessionId: String?, pageIndex: Int) -> Ticket {
        latestId += 1
        hasPendingRequest = true
        return Ticket(id: latestId, sessionId: sessionId, pageIndex: pageIndex)
    }

    mutating func invalidate() {
        latestId += 1
        hasPendingRequest = false
    }

    func accepts(_ ticket: Ticket, sessionId: String?, pageIndex: Int) -> Bool {
        ticket.id == latestId && ticket.sessionId == sessionId && ticket.pageIndex == pageIndex
    }

    /// Returns false when `ticket` has been superseded.
    mutating func finish(_ ticket: Ticket) -> Bool {
        guard ticket.id == latestId else { return false }
        hasPendingRequest = false
        return true
    }
}

@MainActor
final class NativeSpeechAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var onFinished: (@MainActor () -> Void)?

    var isPlaying: Bool { player?.isPlaying ?? false }

    func play(
        path: String,
        speed: Double = 1.0,
        volume: Double = 1.0,
        onFinished: @escaping @MainActor () -> Void
    ) throws {
        let url = URL(fileURLWithPath: path)
        let audioPlayer: AVAudioPlayer
        do {
            audioPlayer = try AVAudioPlayer(contentsOf: url)
        } catch {
            stop()
            throw error
        }
        try start(audioPlayer, speed: speed, volume: volume, onFinished: onFinished)
    }

    func play(
        data: Data,
        speed: Double = 1.0,
        volume: Double = 1.0,
        onFinished: @escaping @MainActor () -> Void
    ) throws {
        let audioPlayer: AVAudioPlayer
        do {
            audioPlayer = try AVAudioPlayer(data: data)
        } catch {
            stop()
            throw error
        }
        try start(audioPlayer, speed: speed, volume: volume, onFinished: onFinished)
    }

    private func start(
        _ audioPlayer: AVAudioPlayer,
        speed: Double,
        volume: Double,
        onFinished: @escaping @MainActor () -> Void
    ) throws {
        // Replacing a clip keeps the session active, so other audio stays ducked.
        discardPlayer()
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
        #endif
        audioPlayer.delegate = self
        audioPlayer.enableRate = true
        audioPlayer.rate = Float(min(2.0, max(0.5, speed)))
        audioPlayer.volume = Float(min(1.0, max(0.0, volume)))
        audioPlayer.prepareToPlay()
        self.onFinished = onFinished
        self.player = audioPlayer
        guard audioPlayer.play() else {
            stop()
            throw NSError(
                domain: "JHenTai.SpeechPlayer",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: JHL10n.app.t("audioPlaybackFailed")]
            )
        }
    }

    func stop() {
        let hadPlayer = player != nil
        discardPlayer()
        if hadPlayer { deactivateSession() }
    }

    private func discardPlayer() {
        player?.stop()
        player = nil
        onFinished = nil
    }

    /// Lets other apps' audio return to full volume.
    private func deactivateSession() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedId = ObjectIdentifier(player)
        Task { @MainActor in
            guard self.player.map(ObjectIdentifier.init) == finishedId else { return }
            let callback = self.onFinished
            self.player = nil
            self.onFinished = nil
            self.deactivateSession()
            callback?()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let failedId = ObjectIdentifier(player)
        Task { @MainActor in
            guard self.player.map(ObjectIdentifier.init) == failedId else { return }
            let callback = self.onFinished
            self.player = nil
            self.onFinished = nil
            self.deactivateSession()
            callback?()
        }
    }
}
