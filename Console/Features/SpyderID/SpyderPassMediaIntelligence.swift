import Foundation
import Vision
import ImageIO
import AVFoundation
import PDFKit
import UniformTypeIdentifiers

/// Actual local Vision models: OCR and image classification. Bounded work and no network.
enum PassMediaIntelligence {
    struct Evidence: Sendable {
        let kind: String
        let text: String
        let labels: [String]
        let name: String
        let partial: Bool
    }
    static func inspect(data: Data, name: String, locale: String) async throws -> Evidence {
        guard !data.isEmpty, data.count <= 10 * 1024 * 1024 else { throw SpyderIDFailure.tooLarge }
        let worker = Task.detached(priority: .userInitiated) { () throws -> Evidence in
            try Task.checkCancellation()
            if let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
               let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 2048] as CFDictionary) {
                let result = try scan(image)
                let type = CGImageSourceGetType(source).flatMap { UTType($0 as String) }
                let ext = type?.preferredFilenameExtension ?? "image"
                return Evidence(kind: "Media", text: result.0, labels: result.1, name: safeName(name, ext: ext), partial: false)
            }
            if let pdf = PDFDocument(data: data) {
                return Evidence(kind: "Document", text: "", labels: [], name: safeName(name, ext: "pdf"), partial: pdf.pageCount > 10)
            }
            // AVFoundation needs a URL for a movie. A short-lived, Data Protection Complete
            // file is excluded from backup and removed on every exit. No plaintext durable cache.
            guard let type = UTType(filenameExtension: (name as NSString).pathExtension), type.conforms(to: .movie) else { throw SpyderIDFailure.invalidRecord }
            let directory = try PassTemporaryMedia.directory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let url = directory.appendingPathComponent("Original").appendingPathExtension(type.preferredFilenameExtension ?? "mov")
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            let asset = AVURLAsset(url: url)
            let loadedDuration = try await asset.load(.duration)
            let duration = loadedDuration.seconds
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard duration.isFinite, duration > 0, !videoTracks.isEmpty else { throw SpyderIDFailure.invalidRecord }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true; generator.maximumSize = CGSize(width: 1600, height: 1600)
            var texts: [String] = []; var labels: Set<String> = []
            for fraction in [0.05, 0.25, 0.5, 0.75, 0.95] {
                try Task.checkCancellation()
                if let frame = try? generator.copyCGImage(at: CMTime(seconds: duration * fraction, preferredTimescale: 600), actualTime: nil), let result = try? scan(frame) {
                    if !result.0.isEmpty, !texts.contains(result.0) { texts.append(result.0) }; labels.formUnion(result.1)
                }
            }
            if let spoken = await PassVideoSpeech.transcribe(asset: asset, duration: duration, locale: locale, directory: directory), !spoken.isEmpty { texts.append(spoken) }
            try Task.checkCancellation()
            return Evidence(kind: "Video", text: String(texts.joined(separator: "\n").prefix(20000)), labels: Array(labels.sorted().prefix(8)), name: safeName(name, ext: type.preferredFilenameExtension ?? "mov"), partial: true)
        }
        let result = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
        if result.kind == "Document" {
            let text = try await SIDAssistant.extract(data)
            return Evidence(kind: result.kind, text: text, labels: [], name: result.name, partial: result.partial)
        }
        return result
    }
    private static func safeName(_ name: String, ext: String) -> String {
        // Do not include untrusted attachment names in searchable metadata.
        "Original." + ext
    }
    private static func scan(_ image: CGImage) throws -> (String, [String]) {
        let ocr = VNRecognizeTextRequest(); ocr.recognitionLevel = .accurate; ocr.usesLanguageCorrection = false
        let vision = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([ocr]); try Task.checkCancellation()
        // Classification may not be available for every device/revision; OCR remains useful.
        try? handler.perform([vision]); try Task.checkCancellation()
        let text = (ocr.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        let labels = (vision.results ?? []).filter { $0.confidence >= 0.35 }.prefix(5).map(\.identifier)
        return (String(text.prefix(20000)), labels)
    }
}
