import Foundation
import SpyderCommunicationFFI

/// Verify only. The host must provide pinned chain config, locally trusted clock
/// and rollback-protected checkpoint; never accept any of those from a peer.
/// Call off the main thread. Persist checkpoint before promoting peer trust.
public enum SpyderCommunicationBridge {
    public enum Failure: Error { case bounds, invalidResponse, rejected }
    public static func verifyPeer(trustedHost: Data, untrustedProof: Data) throws -> Data {
        guard !trustedHost.isEmpty, trustedHost.count <= 128 * 1024,
              !untrustedProof.isEmpty, untrustedProof.count <= 48 * 1024 * 1024 else { throw Failure.bounds }
        var output = Data(count: 128 * 1024)
        let actual = trustedHost.withUnsafeBytes { host in
            untrustedProof.withUnsafeBytes { proof in
                output.withUnsafeMutableBytes { out in
                    let h = host.bindMemory(to: UInt8.self), p = proof.bindMemory(to: UInt8.self), o = out.bindMemory(to: UInt8.self)
                    return spyder_comm_verify_peer_v1(h.baseAddress, h.count, p.baseAddress, p.count, o.baseAddress, o.count)
                }
            }
        }
        guard actual > 0, actual <= output.count else { throw Failure.bounds }
        output.count = actual
        guard let json = try JSONSerialization.jsonObject(with: output) as? [String: Any], let ok = json["ok"] as? Bool else { throw Failure.invalidResponse }
        guard ok else { throw Failure.rejected }
        return output
    }
}
