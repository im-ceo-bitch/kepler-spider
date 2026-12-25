import Foundation
import CryptoKit
import ImageIO
import UIKit

/// Local storage is separate from Genesis, Keychain, chat and Pass data.
/// One account index is committed atomically; immutable JPEGs are written first.
/// Files absent from the committed index are never displayed or uploaded.
@MainActor final class SpyderSpaceLocalStore {
    typealias P = SpyderSpacePolicy
    private struct Index: Codable {
        let schema: Int
        let identity: String
        var spaces: [P.Local]
    }
    private let identity: String
    private let fm = FileManager.default
    private let folder: URL
    private let indexLimit = 2 * 1024 * 1024
    init(identity: String, storageRoot: URL? = nil) throws {
        guard SpyderIdentityProfilePolicy.validIdentity(identity),
              let parent = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { throw P.Failure.invalid }
        self.identity = identity
        folder = (storageRoot ?? parent.appendingPathComponent("SpyderSpacesV1", isDirectory: true)).appendingPathComponent(identity, isDirectory: true)
    }
    private var indexURL: URL { folder.appendingPathComponent("index.json") }
    private func checkDirectory(_ url: URL, create: Bool) throws {
        if fm.fileExists(atPath: url.path) {
            let info = try url.resourceValues(forKeys: [.isDirectoryKey,.isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else { throw P.Failure.corrupt }
        } else if create {
            try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete])
        }
        if create {
            var protected = url
            var flags = URLResourceValues(); flags.isExcludedFromBackup = true
            try protected.setResourceValues(flags)
        }
    }
    private func checkRoot(create: Bool) throws {
        try checkDirectory(folder.deletingLastPathComponent(), create: create)
        try checkDirectory(folder, create: create)
    }
    private func readFile(_ url: URL, limit: Int) throws -> Data {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, (1...limit).contains(size) else { throw P.Failure.corrupt }
        let data = try Data(contentsOf: url)
        guard (1...limit).contains(data.count) else { throw P.Failure.corrupt }
        return data
    }
    private func readIndex() throws -> Index {
        try checkRoot(create: false)
        guard fm.fileExists(atPath: indexURL.path) else { return Index(schema: 1, identity: identity, spaces: []) }
        let data = try readFile(indexURL, limit: indexLimit)
        guard let object = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              Set(object.keys) == Set(["schema","identity","spaces"]),
              let records = object["spaces"] as? [[String:Any]],
              records.allSatisfy({ record in
                  guard Set(record.keys) == Set(["id","slug","version","archived","draft"]),
                        let draft = record["draft"] as? [String:Any],
                        Set(draft.keys) == Set(["content","visibility"]),let content = draft["content"] else { return false }
                  return P.acceptsWireContent(content)
              }),
              let index = try? JSONDecoder().decode(Index.self, from: data), index.schema == 1, index.identity == identity,
              index.spaces.count <= P.maxSpaces, index.spaces.allSatisfy(\.valid),
              Set(index.spaces.map(\.id)).count == index.spaces.count,
              Set(index.spaces.map(\.slug)).count == index.spaces.count else { throw P.Failure.corrupt }
        return index
    }
    func list() throws -> [P.Local] { try readIndex().spaces }
    private func commit(_ value: Index) throws {
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= indexLimit else { throw P.Failure.limit }
        try checkRoot(create: true)
        try bytes.write(to: indexURL, options: [.atomic, .completeFileProtection])
    }
    private func assetFolder(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true) }
    private func assetURL(_ id: UUID, _ token: String) throws -> URL {
        guard P.assetID(token) else { throw P.Failure.invalid }
        return assetFolder(id).appendingPathComponent(token + ".jpg")
    }
    private func readAsset(_ record: P.Local, _ token: String) throws -> Data {
        guard record.draft.content.assets.contains(token) else { throw P.Failure.denied }
        try checkDirectory(assetFolder(record.id), create: false)
        let data = try readFile(assetURL(record.id, token), limit: P.maxImageBytes)
        guard SpyderSpaceImage.token(data) == token, SpyderSpaceImage.isJPEG(data) else { throw P.Failure.corrupt }
        return data
    }
    func assets(for expected: P.Local) throws -> [String:Data] {
        guard try readIndex().spaces.contains(expected) else { throw P.Failure.conflict }
        var result: [String:Data] = [:]; var count = 0
        for token in expected.draft.content.assets {
            let data = try readAsset(expected, token)
            count += data.count
            guard count <= P.spaceBytes else { throw P.Failure.limit }
            result[token] = data
        }
        return result
    }
    func create(slug: String, content: P.Content) throws -> P.Local {
        guard P.slug(slug), content.valid, content.assets.isEmpty else { throw P.Failure.invalid }
        var index = try readIndex()
        guard index.spaces.count < P.maxSpaces else { throw P.Failure.limit }
        guard !index.spaces.contains(where: { $0.slug == slug }) else { throw P.Failure.conflict }
        try collectUnindexed(keeping:Set(index.spaces.map(\.id)))
        let value = P.Local(slug: slug, draft: .init(content: content))
        index.spaces.append(value)
        try commit(index)
        return value
    }
    func save(expected: P.Local, draft: P.Draft, staged: [String:Data]) throws -> P.Local {
        var index = try readIndex()
        guard let slot = index.spaces.firstIndex(where: { $0.id == expected.id }), index.spaces[slot] == expected,
              !expected.archived else { throw P.Failure.conflict }
        guard draft.valid, draft.content.assets.count <= P.maxAssets else { throw P.Failure.invalid }
        var bytes = 0
        var new: [String:Data] = [:]
        for token in draft.content.assets {
            let data: Data
            if let staged = staged[token] {
                guard SpyderSpaceImage.token(staged) == token, SpyderSpaceImage.isJPEG(staged) else { throw P.Failure.invalid }
                data = staged
            } else { data = try readAsset(expected, token) }
            bytes += data.count; new[token] = data
            guard bytes <= P.spaceBytes else { throw P.Failure.limit }
        }
        for other in index.spaces where other.id != expected.id {
            for token in other.draft.content.assets {
                // Check actual committed file metadata; never count orphan files as assets.
                try checkDirectory(assetFolder(other.id), create: false)
                let info = try assetURL(other.id, token).resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey,.isSymbolicLinkKey])
                guard let size = info.fileSize, (1...P.maxImageBytes).contains(size), info.isRegularFile == true, info.isSymbolicLink != true else { throw P.Failure.corrupt }
                bytes += size
                guard bytes <= P.accountBytes else { throw P.Failure.limit }
            }
        }
        var record = expected
        record.draft = draft; record.version = try P.next(expected.version)
        try checkRoot(create: true)
        try checkDirectory(assetFolder(record.id), create: true)
        try collectUnindexed(keeping:Set(index.spaces.map(\.id)))
        // Reclaim old uncommitted assets before staging. Never delete an indexed JPEG.
        try collect(record: expected, keeping: expected.draft.content.assets)
        do {
            for (token,data) in new where !expected.draft.content.assets.contains(token) {
                try data.write(to: assetURL(record.id,token), options: [.atomic,.completeFileProtection])
            }
            index.spaces[slot] = record
            try commit(index)
        } catch {
            try? collect(record: expected, keeping: expected.draft.content.assets)
            throw error
        }
        // Index is already committed: cleanup failure must not turn a success into a retry.
        try? collect(record: record, keeping: draft.content.assets)
        return record
    }
    private func collectUnindexed(keeping: Set<UUID>) throws {
        try checkRoot(create:false)
        guard fm.fileExists(atPath:folder.path) else { return }
        for url in try fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey]) {
            guard let id = UUID(uuidString:url.lastPathComponent), !keeping.contains(id) else { continue }
            let info = try url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard info.isDirectory == true, info.isSymbolicLink != true else { throw P.Failure.corrupt }
            try fm.removeItem(at:url)
        }
    }
    private func collect(record: P.Local, keeping: Set<String>) throws {
        let directory = assetFolder(record.id)
        try checkDirectory(directory, create: false)
        guard fm.fileExists(atPath: directory.path) else { return }
        for url in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey,.isSymbolicLinkKey]) {
            let token = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "jpg", P.assetID(token), !keeping.contains(token) else { continue }
            let info = try url.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { throw P.Failure.corrupt }
            try fm.removeItem(at: url)
        }
    }
    func archive(expected: P.Local, archived: Bool) throws {
        var index = try readIndex()
        guard let slot = index.spaces.firstIndex(of: expected), expected.archived != archived else { throw P.Failure.conflict }
        var record = expected; record.archived = archived; record.version = try P.next(record.version)
        if archived { record.draft.visibility = .private }
        index.spaces[slot] = record
        try commit(index)
    }
    /// Intentionally local-only; never withdraws a publication.
    func deleteArchived(expected: P.Local) throws {
        var index = try readIndex()
        guard expected.archived, let slot = index.spaces.firstIndex(of: expected) else { throw P.Failure.conflict }
        index.spaces.remove(at: slot)
        try commit(index)
        let directory = assetFolder(expected.id)
        // Safe failure leaves unindexed files inaccessible; no other identity is touched.
        if (try? checkDirectory(directory, create: false)) != nil, fm.fileExists(atPath: directory.path) {
            try? fm.removeItem(at: directory)
        }
    }
}

enum SpyderSpaceImage {
    typealias P = SpyderSpacePolicy
    static func token(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func isJPEG(_ data: Data) -> Bool {
        guard (3...P.maxImageBytes).contains(data.count), data.starts(with:[0xff,0xd8,0xff]),
              let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let type = CGImageSourceGetType(source), (type as String) == "public.jpeg",
              let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0,h > 0,w <= 1600,h <= 1600,w <= 1_500_000 / h else { return false }
        return true
    }
    /// Restricted, bounded decode with no original EXIF/file name. HEIC may be
    /// selected on iOS; only the canonical JPEG is sent to the Web backend.
    static func prepare(_ data: Data) throws -> Data {
        guard (1...(20*1024*1024)).contains(data.count),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache:false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 20_000, h <= 20_000, w <= 80_000_000 / h else { throw P.Failure.invalid }
        let bound = min(1400, Int((1_450_000.0 * Double(max(w,h)) / Double(min(w,h))).squareRoot()))
        guard let image = CGImageSourceCreateThumbnailAtIndex(source,0,[
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:bound,
            kCGImageSourceShouldCacheImmediately:true
        ] as CFDictionary) else { throw P.Failure.invalid }
        let ui = UIImage(cgImage:image)
        for quality in [0.85,0.70,0.55] {
            if let jpeg = ui.jpegData(compressionQuality:quality), SpyderSpaceImage.isJPEG(jpeg) { return jpeg }
        }
        throw P.Failure.limit
    }
    static func preview(_ data: Data?, maxPixel: Int = 720) -> UIImage? {
        guard let data, isJPEG(data),
              let source = CGImageSourceCreateWithData(data as CFData,[kCGImageSourceShouldCache:false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 1600, h <= 1600, w <= 1_500_000 / h,
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:maxPixel
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage:image)
    }
}
