import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// A plan is private configuration. Only explicit file selection in Settings
/// may enter this path. The public contact directory never supplies a plan.
struct SpyderMailboxProvisioning: Identifiable, Sendable {
    struct Envelope: Decodable { let payload, signature: Data }
    struct Payload: Decodable {
        let version: Int
        let owner, peer: String
        let issued_ms, expires_ms: Int64
        let plan: Data
    }
    let id = UUID()
    let payload: Payload
    private init(payload: Payload) { self.payload = payload }

    static func authority() -> Data? {
        struct Config: Decodable { let mailbox_authority: Data }
        guard let url = Bundle.main.url(forResource: "SpyderMessengerNetwork", withExtension: "json"),
              let bytes = try? Data(contentsOf: url), bytes.count <= 128 * 1024,
              let key = try? JSONDecoder().decode(Config.self, from: bytes).mailbox_authority,
              key.count == 32, key.contains(where: { $0 != 0 }) else { return nil }
        return key
    }

    func valid(owner: String, now: Int64) -> Bool {
        func canonical(_ id: String) -> Bool {
            id.utf8.count == 64 && id.contains(where: { $0 != "0" }) &&
            id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        guard payload.version == 1, payload.owner == owner, canonical(owner),
              canonical(payload.peer), payload.peer != owner, payload.issued_ms > 0,
              payload.issued_ms <= now, payload.expires_ms > now,
              payload.expires_ms - payload.issued_ms <= 30 * 60_000,
              (1...32768).contains(payload.plan.count),
              let plan = try? JSONSerialization.jsonObject(with: payload.plan) as? [String: Any],
              Set(plan.keys) == ["owner","peer","addresses","read","write"],
              let read = plan["read"] as? [[String:String]], (1...3).contains(read.count),
              let write = plan["write"] as? [[String:String]], (1...3).contains(write.count) else { return false }
        return true
    }

    static func parse(_ bytes: Data, owner: String, at now: Int64,
                      verify: (Data, Data) throws -> Bool) throws -> Self {
        guard bytes.count <= 65536, let envelope = try? JSONDecoder().decode(Envelope.self, from: bytes),
              envelope.signature.count == 64,
              try verify(envelope.signature, Data("SPYDER-MAILBOX-IMPORT-V1\n".utf8) + envelope.payload) else {
            throw SpyderPushFailure.invalid
        }
        let item = Self(payload: try JSONDecoder().decode(Payload.self, from: envelope.payload))
        guard item.valid(owner: owner, now: now) else { throw SpyderPushFailure.invalid }
        return item
    }

    #if canImport(CryptoKit)
    static func verified(_ bytes: Data, owner: String) throws -> Self {
        guard let key = authority() else { throw SpyderPushFailure.invalid }
        let authority = try Curve25519.Signing.PublicKey(rawRepresentation: key)
        return try parse(bytes, owner: owner, at: Int64(Date().timeIntervalSince1970 * 1000)) {
            signature, data in authority.isValidSignature(signature, for: data)
        }
    }
    #endif
}

#if canImport(UIKit)
enum SpyderDeliveryImport {
    static func read(_ url: URL) async throws -> Data {
        guard url.isFileURL else { throw SpyderPushFailure.invalid }
        let task = Task.detached(priority: .userInitiated) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            try Task.checkCancellation()
            let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? 0) <= 65536 else {
                throw SpyderPushFailure.invalid
            }
            let reader = try FileHandle(forReadingFrom: url)
            defer { try? reader.close() }
            var result = Data()
            while result.count <= 65536 {
                try Task.checkCancellation()
                guard let bytes = try reader.read(upToCount: 65537 - result.count), !bytes.isEmpty else { break }
                result.append(bytes)
            }
            guard (1...65536).contains(result.count) else { throw SpyderPushFailure.invalid }
            return result
        }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }
}
#endif
