import Foundation
import UIKit
import ImageIO

/// Read/write the SAME avatar as the existing Genesis flow, never the Pass DB.
/// A new avatar contains only a downsampled JPEG, with source metadata discarded.
enum SpyderIdentityAvatarStore {
    enum Failure: Error { case invalid, conflict }
    private static func url(identity: String, create: Bool = false) throws -> URL {
        guard SpyderIdentityProfilePolicy.validIdentity(identity) else { throw Failure.invalid }
        guard let parent = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw Failure.invalid
        }
        var folder = parent.appendingPathComponent("SpiderGenesis", isDirectory: true)
        if create {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var flags = URLResourceValues(); flags.isExcludedFromBackup = true
            try folder.setResourceValues(flags)
        }
        if FileManager.default.fileExists(atPath: folder.path) {
            guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw Failure.invalid }
        }
        return folder.appendingPathComponent(identity + ".jpg")
    }
    static func read(identity: String) throws -> Data? {
        let file = try url(identity: identity)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (1...SpyderIdentityProfilePolicy.maxAvatarBytes).contains(size) else { throw Failure.invalid }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        guard data.count <= SpyderIdentityProfilePolicy.maxAvatarBytes else { throw Failure.invalid }
        return data
    }
    static func image(_ data: Data?) -> UIImage? {
        guard let data, data.count <= SpyderIdentityProfilePolicy.maxAvatarBytes else { return nil }
        return thumbnail(data)
    }
    private static func thumbnail(_ data: Data) -> UIImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 256,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
    // Serialize downsampling across the three photo editors. Only JPEG bytes
    // cross the actor boundary. The owning view rechecks its session on return.
    private actor PhotoProcessor {
        func encode(_ data: Data) throws -> Data {
            try Task.checkCancellation()
            return try SpyderIdentityAvatarStore.prepare(data)
        }
    }
    private static let processor = PhotoProcessor()

    static func preparePhoto(_ original: Data) async throws -> Data {
        let jpeg = try await processor.encode(original)
        try Task.checkCancellation()
        return jpeg
    }

    static func prepare(_ original: Data) throws -> Data {
        guard !original.isEmpty, original.count <= 20 * 1024 * 1024,
              let image = thumbnail(original), let jpeg = image.jpegData(compressionQuality: 0.8),
              jpeg.count <= SpyderIdentityProfilePolicy.maxAvatarBytes else { throw Failure.invalid }
        return jpeg
    }
    /// Compare baseline bytes before mutation. An interrupted or stale editor
    /// cannot silently replace a newer photo. Atomic writes use data protection.
    static func save(identity: String, expected: Data?, replacement: Data?) throws {
        guard try read(identity: identity) == expected else { throw Failure.conflict }
        if let replacement {
            guard replacement.count <= SpyderIdentityProfilePolicy.maxAvatarBytes,
                  replacement.starts(with: [0xff, 0xd8]), image(replacement) != nil else { throw Failure.invalid }
            try replacement.write(to: url(identity: identity, create: true), options: [.atomic, .completeFileProtection])
        } else if expected != nil {
            try FileManager.default.removeItem(at: url(identity: identity))
        }
    }
}
