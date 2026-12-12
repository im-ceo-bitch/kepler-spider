#if !canImport(CryptoKit)
import Foundation
// Test-only SHA-256 provider. Production uses CryptoKit; never ships this process code.
enum WalletTronHash {
    static func sha256(_ data: Data) -> Data {
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        p.arguments = ["dgst", "-sha256", "-binary"]
        p.standardInput = input; p.standardOutput = output
        try! p.run(); input.fileHandleForWriting.write(data); try! input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        precondition(p.terminationStatus == 0 && result.count == 32); return result
    }
}
#else
import Foundation
import CryptoKit
enum WalletTronHash { static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) } }
#endif
