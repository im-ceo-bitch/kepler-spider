import Foundation

/// Transport adapter, not a second crypto implementation. Rust revalidates every entry.
public struct SpyEntry: Sendable {
    public let name: String
    public let mediaType: String
    public let data: Data
    public init(name: String, mediaType: String, data: Data) { self.name = name; self.mediaType = mediaType; self.data = data }
}
public enum SpyError: Error, LocalizedError {
    case malformed, authentication, unsupported, unavailable, io, internalFailure, busy
    public var errorDescription: String? {
        switch self {
        case .malformed: return "Invalid or oversized SPY data."
        case .authentication: return "Incorrect password or key, invalid recipient card, or damaged file."
        case .unsupported: return "Unsupported SPY version or protection mode."
        case .unavailable: return "SPY engine is unavailable."
        case .io: return "Unable to read the selected file."
        case .internalFailure: return "SPY operation failed."
        case .busy: return "Another SPY operation is running."
        }
    }
}
public enum SpyCodec {
    public static let maxPlain = 64 * 1024 * 1024
    public static let maxFile = maxPlain + 148
    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var v = value.bigEndian; Swift.withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
    }
    // Exact byte equality, not Swift canonical-Unicode String equality.
    private static func validMetadata(_ name: String, _ mime: String) -> Bool {
        guard (1...255).contains(name.utf8.count), name != ".", name != "..",
              !name.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) || [47, 92, 58].contains($0.value) }),
              (3...127).contains(mime.utf8.count) else { return false }
        let parts = mime.utf8.split(separator: 47, omittingEmptySubsequences: false)
        let punctuation = Array("!#$&^_.+-".utf8)
        return parts.count == 2 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || punctuation.contains($0) }
        }
    }
    public enum Profile: UInt8, Sendable { case password = 1, identity = 2 }
    public static func inspect(_ bytes: Data) throws -> Profile {
        guard (158...maxFile).contains(bytes.count) else { throw SpyError.malformed }
        let h = Array(bytes.prefix(44))
        guard Array(h.prefix(8)) == [83,80,89,0,13,10,26,10] else { throw SpyError.malformed }
        guard h[8] == 0, h[9] == 1, h[11] == 1, let profile = Profile(rawValue: h[10]) else { throw SpyError.unsupported }
        let header = profile == .password ? 132 : 124
        let length = h[12..<20].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard bytes.count >= header + 34, length == UInt64(bytes.count - header), bytes.count-header-16 <= maxPlain else { throw SpyError.malformed }
        return profile
    }
    public static func encode(_ entries: [SpyEntry]) throws -> Data {
        guard (1...128).contains(entries.count) else { throw SpyError.malformed }
        var out = Data(); append(UInt16(entries.count), to: &out)
        var names = Set<Data>()
        for e in entries {
            let n = Data(e.name.utf8), m = Data(e.mediaType.utf8)
            guard validMetadata(e.name, e.mediaType), names.insert(n).inserted, e.data.count <= maxPlain - out.count - 12 - n.count - m.count else { throw SpyError.malformed }
            append(UInt16(n.count), to: &out); append(UInt16(m.count), to: &out); append(UInt64(e.data.count), to: &out)
            out.append(n); out.append(m); out.append(e.data)
        }
        return out
    }
    public static func decode(_ bytes: Data) throws -> [SpyEntry] {
        guard (18...maxPlain).contains(bytes.count) else { throw SpyError.malformed }
        var pos = 0
        func take(_ n: Int) throws -> Data {
            guard n >= 0, n <= bytes.count-pos else { throw SpyError.malformed }
            defer { pos += n }; return bytes.subdata(in: (bytes.startIndex+pos)..<(bytes.startIndex+pos+n))
        }
        func uint(_ n: Int) throws -> UInt64 { try take(n).reduce(0) { ($0 << 8) | UInt64($1) } }
        let count = try uint(2); guard (1...128).contains(count) else { throw SpyError.malformed }
        var out: [SpyEntry] = []; var names = Set<Data>()
        for _ in 0..<Int(count) {
            let n = try uint(2), m = try uint(2), d = try uint(8)
            guard (1...255).contains(n), (3...127).contains(m), d <= UInt64(maxPlain),
                  let name = String(data: try take(Int(n)), encoding: .utf8),
                  let mime = String(data: try take(Int(m)), encoding: .ascii) else { throw SpyError.malformed }
            guard validMetadata(name, mime), names.insert(Data(name.utf8)).inserted else { throw SpyError.malformed }
            out.append(SpyEntry(name: name, mediaType: mime, data: try take(Int(d))))
        }
        guard pos == bytes.count else { throw SpyError.malformed }; return out
    }
}
