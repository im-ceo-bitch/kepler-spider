#if os(iOS) && canImport(CallKit)
import CallKit
import AVFAudio
import Foundation
#if canImport(WebRTC)
@preconcurrency import WebRTC
#endif

/// CallKit shell only. Host owns mapping UUID <-> authenticated live call,
/// permission checks and network state; never trust a push payload as caller ID.
/// No PushKit registration or APNs provider secrets in this module.
public final class SpyderCallKitAdapter: NSObject, CXProviderDelegate {
    private let provider: CXProvider
    public var onAnswer: ((UUID, @escaping (Bool) -> Void) -> Void)?
    public var onEnd: ((UUID, @escaping (Bool) -> Void) -> Void)?
    public var onAudioActive: ((Bool) -> Void)?
    public var onReset: (() -> Void)?
    public override init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = true
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.generic]
        config.includesCallsInRecents = false
        provider = CXProvider(configuration: config)
        super.init()
        provider.setDelegate(self, queue: .main)
    }
    /// A VoIP push must be reported promptly per Apple policy. If trust has not
    /// been verified, report a generic incoming call, then resolve or terminate
    /// promptly. Never activate the microphone or reveal an unverified identity.
    public func reportIncoming(uuid: UUID, verifiedName: String?, video: Bool, completion: @escaping (Error?) -> Void) {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: verifiedName ?? "Spyder")
        update.hasVideo = video
        update.supportsHolding = false; update.supportsGrouping = false; update.supportsUngrouping = false; update.supportsDTMF = false
        provider.reportNewIncomingCall(with: uuid, update: update, completion: completion)
    }
    public func reportEnded(uuid: UUID, reason: CXCallEndedReason) { provider.reportCall(with: uuid, endedAt: Date(), reason: reason) }
    public func providerDidReset(_ provider: CXProvider) { onAudioActive?(false); onReset?() }
    public func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        guard let handler = onAnswer else { action.fail(); return }
        handler(action.callUUID) { ok in if ok { action.fulfill() } else { action.fail() } }
    }
    public func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        guard let handler = onEnd else { action.fail(); return }
        handler(action.callUUID) { ok in if ok { action.fulfill() } else { action.fail() } }
    }
    public func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        #if canImport(WebRTC)
        RTCAudioSession.sharedInstance().audioSessionDidActivate(audioSession)
        #endif
        onAudioActive?(true)
    }
    public func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        onAudioActive?(false)
        #if canImport(WebRTC)
        RTCAudioSession.sharedInstance().audioSessionDidDeactivate(audioSession)
        #endif
    }
    public func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) { onAudioActive?(false); onReset?() }
}
#endif
