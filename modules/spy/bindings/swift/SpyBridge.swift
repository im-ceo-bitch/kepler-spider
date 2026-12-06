import Foundation
import SpyCoreFFI

/// Actor serializes memory-hard KDF across every screen. Never invokes the network.
public actor SpyBridge {
    public static let shared = SpyBridge()
    private init() {}
    private typealias Call = (UnsafePointer<UInt8>?, Int, UnsafePointer<UInt8>?, Int, UnsafeMutablePointer<SpyBuffer>?) -> Int32
    private func invoke(_ f: Call, _ input: Data, _ key: Data) throws -> Data {
        var output = SpyBuffer(ptr: nil, len: 0)
        defer { spy_buffer_free(&output) }
        let status = input.withUnsafeBytes { i in key.withUnsafeBytes { k in
            f(i.bindMemory(to: UInt8.self).baseAddress, i.count, k.bindMemory(to: UInt8.self).baseAddress, k.count, &output)
        }}
        switch status {
        case 0:
            guard let ptr = output.ptr, output.len > 0, output.len <= SpyCodec.maxFile else { throw SpyError.internalFailure }
            return Data(bytes: ptr, count: output.len)
        case 1: throw SpyError.malformed
        case 2: throw SpyError.authentication
        case 5: throw SpyError.unsupported
        case 6: throw SpyError.busy
        default: throw SpyError.internalFailure
        }
    }
    public func seal(_ entries: [SpyEntry], password: String) throws -> Data {
        var clear = try SpyCodec.encode(entries), key = Data(password.utf8)
        defer { clear.resetBytes(in: 0..<clear.count); key.resetBytes(in: 0..<key.count) }
        try Task.checkCancellation(); return try invoke(spy_seal_password, clear, key)
    }
    public func sealRecipient(_ entries: [SpyEntry], verifiedPublicKey: Data) throws -> Data {
        guard verifiedPublicKey.count == 32 else { throw SpyError.malformed }
        try Task.checkCancellation()
        var clear = try SpyCodec.encode(entries)
        defer { clear.resetBytes(in: 0..<clear.count) }
        return try invoke(spy_seal_identity, clear, verifiedPublicKey)
    }
    public func openRecipient(_ blob: Data, privateKey: Data) throws -> [SpyEntry] {
        guard privateKey.count == 32, try SpyCodec.inspect(blob) == .identity else { throw SpyError.unsupported }
        try Task.checkCancellation()
        var clear = try invoke(spy_open_identity, blob, privateKey)
        defer { clear.resetBytes(in: 0..<clear.count) }
        return try SpyCodec.decode(clear)
    }
    public func open(_ blob: Data, password: String) throws -> [SpyEntry] {
        var key = Data(password.utf8); defer { key.resetBytes(in: 0..<key.count) }
        try Task.checkCancellation(); var clear = try invoke(spy_open_password, blob, key)
        defer { clear.resetBytes(in: 0..<clear.count) }; return try SpyCodec.decode(clear)
    }
}
