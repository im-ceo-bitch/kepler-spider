import Foundation
import SpyderCommunicationFFI

/// Secret local record. No wallet key or recovery phrase is accepted by this API.
/// Preserve the v1 Codable wire format while keeping generic diagnostics opaque.
struct SpyderMessengerKeyMaterial: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let storage_key: String
    let transport_key: String
    let signal_key: String
    let transport_public_key: String
    let signal_identity: String
    enum Failure: Error { case invalid, generation, missing }
    static let recordLimit = 4096

    var description: String { "SpyderMessengerKeyMaterial(<redacted>)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [:], displayStyle: .struct) }

    private static func validHex(_ text: String, min: Int = 1, max: Int) -> Bool {
        let b = text.utf8
        guard b.count.isMultiple(of: 2), b.count / 2 >= min, b.count / 2 <= max else { return false }
        return b.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func bytes(_ text: String, max: Int) throws -> Data {
        guard validHex(text, max: max) else { throw Failure.invalid }
        func digit(_ n: UInt8) -> UInt8 { n <= 57 ? n - 48 : n - 87 }
        var result = Data(capacity: text.utf8.count / 2)
        var input = text.utf8.makeIterator()
        while let high = input.next(), let low = input.next() {
            result.append(digit(high) * 16 + digit(low))
        }
        return result
    }
    /// Envelope validation only. The native providers parse their own serialized
    /// keys and check identity agreement before they can authorize messaging.
    func validate() throws {
        guard Self.validHex(storage_key, min: 32, max: 32),
              Self.validHex(transport_key, min: 32, max: 512),
              Self.validHex(signal_key, min: 32, max: 512),
              Self.validHex(transport_public_key, min: 32, max: 32),
              Self.validHex(signal_identity, min: 33, max: 33), signal_identity.hasPrefix("05"),
              [storage_key, transport_key, signal_key, transport_public_key].allSatisfy({
                  $0.utf8.contains(where: { $0 != 48 })
              }), signal_identity.utf8.dropFirst(2).contains(where: { $0 != 48 }) else {
            throw Failure.invalid
        }
    }
    static func decodeRecord(_ data: Data) throws -> Self {
        // Rust rejects duplicate fields and validates the native formats
        // and both keypairs before the wallet signs any public identity.
        guard !data.isEmpty, data.count <= recordLimit,
              data.withUnsafeBytes({ bytes in
                  spyder_comm_validate_keys_v1(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
              }) == 1,
              let keys = try? JSONDecoder().decode(Self.self, from: data) else { throw Failure.invalid }
        try keys.validate()
        return keys
    }
    static func generate() throws -> Self {
        var output = Data(count: recordLimit)
        defer { output.resetBytes(in: 0..<output.count) }
        let count = output.withUnsafeMutableBytes { raw in spyder_comm_generate_keys_v1(raw.bindMemory(to: UInt8.self).baseAddress, raw.count) }
        guard count > 0, count <= output.count else { throw Failure.generation }
        return try decodeRecord(output.prefix(count))
    }

    /// Only a definite missing item on an explicitly authorized first start
    /// can create keys. The insert must succeed before any key is returned.
    static func open(allowCreate: Bool, databaseExists: Bool,
                     read: () throws -> Data?, insert: (Data) throws -> Void) throws -> Self {
        try Task.checkCancellation()
        if var data = try read() {
            defer { data.resetBytes(in: data.startIndex..<data.endIndex) }
            try Task.checkCancellation()
            let keys = try decodeRecord(data)
            try Task.checkCancellation()
            return keys
        }
        try Task.checkCancellation()
        guard allowCreate, !databaseExists else { throw Failure.missing }
        let keys = try generate()
        var data = try JSONEncoder().encode(keys)
        defer { data.resetBytes(in: 0..<data.count) }
        guard data.count <= recordLimit else { throw Failure.invalid }
        try Task.checkCancellation()
        try insert(data)
        // If the session ended during the write, leave the add-only record
        // intact for a later authorized open. Do not publish it to this task.
        try Task.checkCancellation()
        return keys
    }
}
