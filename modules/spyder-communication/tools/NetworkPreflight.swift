import Foundation

/// Runs the same parser used by the app. Does not contact a network, establish
/// trust in the validator set, or imply that a supplied endpoint is deployed.
@main struct NetworkPreflight {
    static func main() {
        do { try validate() }
        catch {
            FileHandle.standardError.write(Data("BLOCKED: invalid or incompatible fresh enrollment configuration\n".utf8))
            exit(1)
        }
    }
    private static func validate() throws {
        guard CommandLine.arguments.count == 2 else { throw SpyderMessengerNetworkConfig.Failure.invalid }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= 128 * 1024 else {
            throw SpyderMessengerNetworkConfig.Failure.invalid
        }
        let config = try SpyderMessengerNetworkConfig.decode(Data(contentsOf: url))
        try config.validateFreshEnrollment()
        guard !(config.relay_addresses ?? []).isEmpty else { throw SpyderMessengerNetworkConfig.Failure.invalid }
        print("PASS configuration schema and fresh enrollment requirements only; no network or consensus verification")
    }
}
