import Foundation
import SpyderCommunicationFFI

/// Secret local record. Do not print, upload, or include in crash diagnostics.
/// No wallet key or recovery phrase is accepted by this API.
struct SpyderMessengerKeyMaterial: Codable, Sendable {
    let storage_key: String
    let transport_key: String
    let signal_key: String
    let transport_public_key: String
    let signal_identity: String
    enum Failure: Error { case invalid, generation }
    static func bytes(_ text: String, max: Int) throws -> Data {
        let b = Array(text.utf8)
        guard !b.isEmpty, b.count.isMultiple(of: 2), b.count <= max * 2,
              b.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw Failure.invalid }
        func digit(_ n: UInt8) -> UInt8 { n <= 57 ? n - 48 : n - 87 }
        return Data(stride(from: 0, to: b.count, by: 2).map { digit(b[$0]) * 16 + digit(b[$0+1]) })
    }
    func validate() throws {
        let storage = try Self.bytes(storage_key,max:32)
        guard storage.count == 32, storage.contains(where: { $0 != 0 }),
              !(try Self.bytes(transport_key,max:512)).isEmpty, !(try Self.bytes(signal_key,max:512)).isEmpty,
              try Self.bytes(transport_public_key,max:32).count == 32,
              try Self.bytes(signal_identity,max:33).count == 33, signal_identity.hasPrefix("05") else { throw Failure.invalid }
    }
    static func generate() throws -> Self {
        var output = Data(count: 4096)
        defer { output.resetBytes(in: 0..<output.count) }
        let count = output.withUnsafeMutableBytes { raw in spyder_comm_generate_keys_v1(raw.bindMemory(to: UInt8.self).baseAddress, raw.count) }
        guard count > 0, count <= output.count else { throw Failure.generation }
        let keys = try JSONDecoder().decode(Self.self, from: output.prefix(count)); try keys.validate(); return keys
    }
}
