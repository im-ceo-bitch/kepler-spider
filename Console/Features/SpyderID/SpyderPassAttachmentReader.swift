import Foundation

enum PassAttachmentReader {
    static let limit = 10 * 1024 * 1024

    /// File providers may report an unknown size or return short reads.
    /// Bound every read and probe one extra byte at the exact limit.
    static func read(_ url: URL) throws -> Data {
        try Task.checkCancellation()
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= limit else { throw SpyderIDFailure.tooLarge }
        try Task.checkCancellation()
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var result = Data()
        result.reserveCapacity(max(0, size))
        repeat {
            try Task.checkCancellation()
            let count = min(256 * 1024, limit + 1 - result.count)
            guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { break }
            guard chunk.count <= limit - result.count else { throw SpyderIDFailure.tooLarge }
            result.append(chunk)
        } while true
        try Task.checkCancellation()
        guard !result.isEmpty else { throw SpyderIDFailure.invalidRecord }
        return result
    }

    static func prepare<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let result = try work()
            try Task.checkCancellation()
            return result
        }
        return try await withTaskCancellationHandler(operation: { try await worker.value },
                                                     onCancel: { worker.cancel() })
    }
}
