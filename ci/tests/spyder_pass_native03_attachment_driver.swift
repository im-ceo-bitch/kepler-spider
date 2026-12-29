import Foundation

enum SpyderIDFailure: Error { case tooLarge, invalidRecord }

@main struct PassAttachmentTests {
    static func main() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for size in [0, 1, 256 * 1024 + 1, PassAttachmentReader.limit, PassAttachmentReader.limit + 1] {
            let data = Data(repeating: 42, count: size)
            try data.write(to: file)
            do {
                let result = try await PassAttachmentReader.prepare {
                    try PassAttachmentReader.read(file)
                }
                precondition((1...PassAttachmentReader.limit).contains(size))
                precondition(data == result)
            } catch SpyderIDFailure.tooLarge {
                precondition(size > PassAttachmentReader.limit)
            } catch SpyderIDFailure.invalidRecord {
                precondition(size == 0)
            }
        }

        // Hold the worker until the owning editor cancels. No provider I/O
        // or result should reach the cancelled import after that point.
        let (began, signal) = AsyncStream.makeStream(of: Bool.self)
        let job = Task {
            try await PassAttachmentReader.prepare {
                signal.yield(true)
                let deadline = Date().addingTimeInterval(3)
                while !Task.isCancelled && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.001)
                }
                return try PassAttachmentReader.read(file)
            }
        }
        for await _ in began {
            job.cancel()
            break
        }
        signal.finish()
        do {
            _ = try await job.value
            preconditionFailure("cancelled read returned data")
        } catch is CancellationError {}
        try Data([9]).write(to: file)
        let next = try await PassAttachmentReader.prepare { try PassAttachmentReader.read(file) }
        precondition(next == Data([9]))
        print("PASS bounded attachment, cancellation, retry")
    }
}
