#if canImport(WebRTC) && os(iOS)
import Foundation
@preconcurrency import WebRTC
import AVFoundation

/// Optional native adapter. The host owns the verified Rust call controller,
/// serialized delegate callbacks, permissions, CallKit audio-session activation,
/// capture and renderer lifecycle. No separate signaling service or plaintext SDP.
/// Compile against a reviewed, pinned upstream WebRTC build before activation.
@MainActor public final class SpyderWebRTCAdapter {
    public enum Failure: Error { case peerConnection, noDescription, closed, permission, cameraUnavailable }
    private let factory: RTCPeerConnectionFactory
    private let peer: RTCPeerConnection
    private let policy: SpyderCallPolicy
    private let audio: RTCAudioTrack
    private var video: RTCVideoTrack?
    private var camera: RTCCameraVideoCapturer?
    private var cameraDevice: AVCaptureDevice?
    private var cameraFormat: AVCaptureDevice.Format?
    private var cameraFPS = 24
    private var cameraWanted = false
    private enum CapturePhase { case stopped, starting, running, stopping }
    private var capturePhase: CapturePhase = .stopped
    private var consent = false
    private var audioActivated = false
    private var microphoneRequested = true
    private var closed = false
    public init(factory: RTCPeerConnectionFactory, policy: SpyderCallPolicy, delegate: RTCPeerConnectionDelegate) throws {
        self.factory = factory; self.policy = policy
        // One active call per process. Manual audio keeps capture/playout off
        // until the platform has activated the audio session and user consent.
        RTCAudioSession.sharedInstance().useManualAudio = true
        RTCAudioSession.sharedInstance().isAudioEnabled = false
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.iceTransportPolicy = policy.privacy == .relayOnly ? .relay : .all
        config.iceServers = policy.servers.map { RTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential) }
        let constraints = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = factory.peerConnection(with: config, constraints: constraints, delegate: delegate) else { throw Failure.peerConnection }
        peer = connection
        let source = factory.audioSource(with: constraints)
        audio = factory.audioTrack(with: source, trackId: "spyder-audio")
        audio.isEnabled = false
        guard connection.add(audio, streamIds: ["spyder-call"]) != nil else { connection.close(); throw Failure.peerConnection }
    }
    /// Called only on outgoing user action or acceptance of authenticated call.
    /// CallKit activation is independent. Keep microphone disabled until both.
    public func grantConsent() { guard !closed else { return }; consent = true; updateAudio() }
    public func setAudioSessionActive(_ active: Bool) { audioActivated = active; updateAudio() }
    public func setMicrophoneEnabled(_ enabled: Bool) { microphoneRequested = enabled; updateAudio() }
    private func updateAudio() {
        let active = !closed && consent && audioActivated && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        RTCAudioSession.sharedInstance().isAudioEnabled = active
        audio.isEnabled = active && microphoneRequested
    }
    /// Host creates track and capturer using WebRTC. It must not start camera
    /// capture without permission and explicit consent. Attach before offer.
    public func attachVideo(_ track: RTCVideoTrack) throws {
        guard !closed, consent, video == nil else { throw SpyderCallConfigurationError.noConsent }
        track.isEnabled = false
        guard peer.add(track, streamIds: ["spyder-call"]) != nil else { throw Failure.peerConnection }
        video = track
    }
    public func setVideoEnabled(_ enabled: Bool) {
        cameraWanted = !closed && consent && enabled && AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        if camera == nil { video?.isEnabled = false; return }
        if !cameraWanted { video?.isEnabled = false }
        updateCamera()
    }
    // Serialize start/stop transitions, including an end call while capture is
    // still starting. A disabled or closed call never sends video frames.
    private func updateCamera() {
        guard let camera else { return }
        switch capturePhase {
        case .stopped where cameraWanted && !closed:
            guard let cameraDevice, let cameraFormat else { return }
            capturePhase = .starting
            camera.startCapture(with: cameraDevice, format: cameraFormat, fps: cameraFPS) { [self] error in
                DispatchQueue.main.async { [self] in
                    if error != nil { capturePhase = .stopped; cameraWanted = false; video?.isEnabled = false; return }
                    capturePhase = .running
                    video?.isEnabled = cameraWanted && !closed
                    updateCamera()
                }
            }
        case .running where !cameraWanted || closed:
            video?.isEnabled = false; capturePhase = .stopping
            camera.stopCapture { [self] in
                DispatchQueue.main.async { [self] in capturePhase = .stopped; updateCamera() }
            }
        default: break
        }
    }
    public func prepare(kind: SpyderCallKind) async throws {
        guard !closed, consent else { throw SpyderCallConfigurationError.noConsent }
        let audioPermission = await AVCaptureDevice.requestAccess(for: .audio)
        guard audioPermission else { throw Failure.permission }
        guard !closed else { throw Failure.closed }; updateAudio()
        guard kind == .video else { return }
        let videoPermission = await AVCaptureDevice.requestAccess(for: .video)
        guard videoPermission else { throw Failure.permission }
        guard !closed else { throw Failure.closed }
        let devices = RTCCameraVideoCapturer.captureDevices()
        guard let device = devices.first(where: { $0.position == .front }) ?? devices.first else { throw Failure.cameraUnavailable }
        // Prefer bounded 720p capture, without assuming a particular camera model.
        let choices = RTCCameraVideoCapturer.supportedFormats(for: device).compactMap { format -> (AVCaptureDevice.Format, Int, Int)? in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let pixels = Int(size.width) * Int(size.height)
            guard pixels > 0, pixels <= 1280 * 720 else { return nil }
            let fps = min(30, Int(format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0))
            guard fps >= 15, format.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= Double(fps) && $0.maxFrameRate >= Double(fps) }) else { return nil }
            return (format, pixels, fps)
        }
        guard let choice = choices.max(by: { $0.1 < $1.1 || ($0.1 == $1.1 && $0.2 < $1.2) }) else { throw Failure.cameraUnavailable }
        let source = factory.videoSource()
        let track = factory.videoTrack(with: source, trackId: "spyder-video")
        try attachVideo(track)
        camera = RTCCameraVideoCapturer(delegate: source); cameraDevice = device; cameraFormat = choice.0; cameraFPS = choice.2
        // Track exists for the SDP, but the camera stays off until explicit
        // video enable. CallKit audio activation is independent.
    }
    /// Callback caller must return to host actor. ICE candidate callbacks can
    /// arrive before the SDP; buffer and send after the matching generation offer.
    public func offer(restart: Bool, completion: @escaping (Result<String, Error>) -> Void) {
        guard !closed, consent else { completion(.failure(SpyderCallConfigurationError.noConsent)); return }
        if restart { peer.restartIce() }
        let constraints = RTCMediaConstraints(mandatoryConstraints: restart ? ["IceRestart": "true"] : nil, optionalConstraints: nil)
        peer.offer(for: constraints) { [weak self] description, error in
            DispatchQueue.main.async {
                guard let self else { completion(.failure(Failure.closed)); return }
                self.finishLocal(description, error, completion)
            }
        }
    }
    public func answer(completion: @escaping (Result<String, Error>) -> Void) {
        guard !closed, consent else { completion(.failure(SpyderCallConfigurationError.noConsent)); return }
        peer.answer(for: RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)) { [weak self] description, error in
            DispatchQueue.main.async {
                guard let self else { completion(.failure(Failure.closed)); return }
                self.finishLocal(description, error, completion)
            }
        }
    }
    private func finishLocal(_ description: RTCSessionDescription?, _ error: Error?, _ completion: @escaping (Result<String, Error>) -> Void) {
        guard !closed else { completion(.failure(Failure.closed)); return }
        if let error = error { completion(.failure(error)); return }
        guard let description = description else { completion(.failure(Failure.noDescription)); return }
        do { try policy.validateLocalSDP(description.sdp) } catch { close(); completion(.failure(error)); return }
        peer.setLocalDescription(description) { error in
            if let error = error { completion(.failure(error)) } else { completion(.success(description.sdp)) }
        }
    }
    /// Only the host's verified, decrypted CallSignal may reach these methods.
    /// WebRTC validates DTLS certificate against the received SDP fingerprint.
    public func applyAuthenticatedRemoteSDP(_ sdp: String, isOffer: Bool, completion: @escaping (Error?) -> Void) {
        guard !closed, consent else { completion(SpyderCallConfigurationError.noConsent); return }
        peer.setRemoteDescription(RTCSessionDescription(type: isOffer ? .offer : .answer, sdp: sdp), completionHandler: completion)
    }
    public func addAuthenticatedRemoteICE(_ candidate: String, mid: String, mline: Int32, completion: @escaping (Error?) -> Void) {
        guard !closed, consent else { completion(SpyderCallConfigurationError.noConsent); return }
        peer.add(RTCIceCandidate(sdp: candidate, sdpMLineIndex: mline, sdpMid: mid), completionHandler: completion)
    }
    /// Must be called by host before sending *any* local candidate. A policy
    /// failure closes the connection; never silently downgrade to direct ICE.
    public func validateLocalICE(_ candidate: String) throws {
        do { try policy.validateLocalCandidate(candidate) } catch { close(); throw error }
    }
    public func close() { guard !closed else { return }; closed = true; updateAudio(); cameraWanted = false; video?.isEnabled = false; updateCamera(); peer.close() }
}

// Native WebRTC port for the foreground coordinator. The application still
// owns delegate routing (token and ICE generation), camera capturer lifetime,
// permissions, renderer setup, and actual WebRTC SDK linkage.
extension SpyderWebRTCAdapter: SpyderCallMediaPort {
    public func makeOffer(restart: Bool) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            offer(restart: restart) { continuation.resume(with: $0) }
        }
    }
    public func makeAnswer() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            answer { continuation.resume(with: $0) }
        }
    }
    public func applyRemote(_ sdp: String, isOffer: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            applyAuthenticatedRemoteSDP(sdp, isOffer: isOffer) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
    public func addRemote(_ ice: SpyderCallICE) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            addAuthenticatedRemoteICE(ice.candidate, mid: ice.mid, mline: Int32(ice.mline)) { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            }
        }
    }
}
#endif
