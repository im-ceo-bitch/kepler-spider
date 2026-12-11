#if os(iOS)
import Foundation
import AVFoundation

/// Retain one instance for the lifetime of the UI. Playback is opt-in and never automatic.
/// The host owns its AVAudioSession category, activation and mute policy.
@MainActor public final class NativeSoundPlayer {
    private var player: AVAudioPlayer?
    public var isEnabled = true
    public init() {}
    public enum PlaybackError: Error { case resourceMissing, playbackFailed }
    public static var successChimeURL: URL? { Bundle.module.url(forResource: "success-chime", withExtension: "mp3") }
    public func prepare() throws {
        guard let url = Self.successChimeURL else { throw PlaybackError.resourceMissing }
        let next = try AVAudioPlayer(contentsOf: url)
        guard next.prepareToPlay() else { throw PlaybackError.playbackFailed }
        player = next
    }
    /// Returns false when disabled. Restarts the existing chime rather than stacking copies.
    @discardableResult public func playSuccess(volume: Float = 1) throws -> Bool {
        guard isEnabled else { return false }
        if player == nil { try prepare() }
        guard let player else { throw PlaybackError.playbackFailed }
        player.stop(); player.currentTime = 0
        player.volume = volume.isFinite ? min(1, max(0, volume)) : 1
        guard player.play() else { throw PlaybackError.playbackFailed }
        return true
    }
    public func stop() { player?.stop(); player?.currentTime = 0 }
}
#endif
