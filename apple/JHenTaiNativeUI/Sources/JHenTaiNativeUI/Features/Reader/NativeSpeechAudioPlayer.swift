import AVFoundation
import Foundation

@MainActor
final class NativeSpeechAudioPlayer: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var onFinished: (@MainActor () -> Void)?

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
