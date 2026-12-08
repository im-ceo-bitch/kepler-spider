import Foundation
import SpyderLightNodeFFI

/// Local proof verification only. Integrate inside the communication engine after
/// the protected checkpoint store, trusted network pins and sync host are ready.
/// Do not call on the UI thread. Never source trustedConfiguration from a peer.
public enum SpyderLightNodeBridge {
    public enum BridgeError: Error { case inputSize, boundary, invalidResponse }
    public static func verify(trustedConfiguration: Data, proofEnvelope: Data) throws -> Data {
        guard !trustedConfiguration.isEmpty, trustedConfiguration.count <= 128 * 1024,
              !proofEnvelope.isEmpty, proofEnvelope.count <= 48 * 1024 * 1024 else {
            throw BridgeError.inputSize
        }
        return try trustedConfiguration.withUnsafeBytes { trusted in
            try proofEnvelope.withUnsafeBytes { proof in
                let t = trusted.bindMemory(to: UInt8.self)
                let p = proof.bindMemory(to: UInt8.self)
                // A fixed bounded output avoids re-verifying the entire batch just
                // to compute its serialized length.
                var out = Data(count: 128 * 1024)
                let actual = out.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                    let b = raw.bindMemory(to: UInt8.self)
                    return spyder_light_verify_v1(t.baseAddress, t.count, p.baseAddress, p.count, b.baseAddress, b.count)
                }
                guard actual > 0, actual <= out.count else { throw BridgeError.boundary }
                out.count = actual
                guard let response = try JSONSerialization.jsonObject(with: out) as? [String: Any],
                      response["ok"] as? Bool != nil else { throw BridgeError.invalidResponse }
                // This is not session authentication. Caller checks ok, persists a new
                // checkpoint atomically, and never treats freshness as proof of live tip.
                return out
            }
        }
    }
}
