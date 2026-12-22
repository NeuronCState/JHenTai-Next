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
        let audioPlayer = try AVAudioPlayer(contentsOf: url)
        try start(audioPlayer, speed: speed, volume: volume, onFinished: onFinished)
    }

    func play(
        data: Data,
        speed: Double = 1.0,
        volume: Double = 1.0,
        onFinished: @escaping @MainActor () -> Void
    ) throws {
        let audioPlayer = try AVAudioPlayer(data: data)
        try start(audioPlayer, speed: speed, volume: volume, onFinished: onFinished)
    }

    private func start(
        _ audioPlayer: AVAudioPlayer,
        speed: Double,
        volume: Double,
        onFinished: @escaping @MainActor () -> Void
    ) throws {
        stop()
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
            self.player = nil
            self.onFinished = nil
            throw NSError(
                domain: "JHenTai.SpeechPlayer",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "音频播放启动失败"]
            )
        }
    }

    func stop() {
        player?.stop()
        player = nil
        onFinished = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedId = ObjectIdentifier(player)
        Task { @MainActor in
            guard self.player.map(ObjectIdentifier.init) == finishedId else { return }
            let callback = self.onFinished
            self.player = nil
            self.onFinished = nil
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
            callback?()
        }
    }
}
