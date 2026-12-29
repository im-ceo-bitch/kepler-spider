import SwiftUI
import UIKit
import PhotosUI
import VisionKit
import PDFKit
import UniformTypeIdentifiers
import CoreTransferable

/// Only validated bytes and display strings cross back into the editor.
struct PassAttachment: Transferable, Sendable {
    let data: Data
    let name: String
    let suggestedTitle: String

    private init(data: Data, name: String, title: String) throws {
        try Task.checkCancellation()
        guard data.count <= PassAttachmentReader.limit else { throw SpyderIDFailure.tooLarge }
        guard !data.isEmpty, PDFDocument(data: data) != nil || UIImage(data: data) != nil else {
            throw SpyderIDFailure.invalidRecord
        }
        self.data = data
        self.name = name
        self.suggestedTitle = String(title.prefix(500))
    }

    static func file(_ url: URL, securityScoped: Bool = true) async throws -> Self {
        try await PassAttachmentReader.prepare {
            let scoped = securityScoped && url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try PassAttachmentReader.read(url)
            return try Self(data: data, name: url.lastPathComponent,
                            title: securityScoped ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent)
        }
    }

    static var transferRepresentation: some TransferRepresentation {
        // The provider's temporary URL is valid only within this callback.
        FileRepresentation(importedContentType: .image) { received in
            try await Self.file(received.file, securityScoped: false)
        }
    }

    /// Access VisionKit on the main actor. Resize and encode a single immutable
    /// page at a time off the main actor, then assemble and validate the PDF.
    @MainActor static func scanned(_ scan: VNDocumentCameraScan) async throws -> Self {
        guard (1...10).contains(scan.pageCount) else { throw SpyderIDFailure.tooLarge }
        var pages = [Data]()
        var remaining = PassAttachmentReader.limit
        for index in 0..<scan.pageCount {
            try Task.checkCancellation()
            let original = scan.imageOfPage(at: index)
            let bytes = try await PassAttachmentReader.prepare {
                try autoreleasepool { try encodePage(original) }
            }
            guard bytes.count <= remaining else { throw SpyderIDFailure.tooLarge }
            remaining -= bytes.count
            pages.append(bytes)
        }
        return try await PassAttachmentReader.prepare { [pages] in
            let bounds = CGRect(x: 0, y: 0, width: 595, height: 842)
            let renderer = UIGraphicsPDFRenderer(bounds: bounds)
            var rendered = 0
            let data = renderer.pdfData { context in
                for bytes in pages {
                    guard !Task.isCancelled else { return }
                    autoreleasepool {
                        guard let image = UIImage(data: bytes) else { return }
                        let size = image.size
                        let fit = min((bounds.width - 24) / size.width, (bounds.height - 24) / size.height)
                        let width = size.width * fit, height = size.height * fit
                        context.beginPage()
                        image.draw(in: CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2,
                                              width: width, height: height))
                        rendered += 1
                    }
                }
            }
            try Task.checkCancellation()
            guard rendered == pages.count else { throw SpyderIDFailure.invalidRecord }
            return try Self(data: data, name: "Scan.pdf", title: "Scan.pdf")
        }
    }

    private static func encodePage(_ original: UIImage) throws -> Data {
        guard original.size.width > 0, original.size.height > 0 else { throw SpyderIDFailure.invalidRecord }
        let scale = min(1, 1500 / max(original.size.width, original.size.height))
        let size = CGSize(width: max(1, original.size.width * scale), height: max(1, original.size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            original.draw(in: CGRect(origin: .zero, size: size))
        }
        try Task.checkCancellation()
        guard let bytes = resized.jpegData(compressionQuality: 0.76) ?? resized.pngData() else {
            throw SpyderIDFailure.invalidRecord
        }
        return bytes
    }
}

struct PassDocumentScanner: UIViewControllerRepresentable {
    typealias Completion = (Result<VNDocumentCameraScan, Error>?) -> Void
    let completion: Completion
    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController(); controller.delegate = context.coordinator; return controller
    }
    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: VNDocumentCameraViewController, coordinator: Coordinator) { controller.delegate = nil }
    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        private let completion: Completion
        private var completed = false
        init(completion: @escaping Completion) { self.completion = completion }
        private func finish(_ result: Result<VNDocumentCameraScan, Error>?) {
            guard !completed else { return }
            completed = true
            completion(result)
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { finish(nil) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) { finish(.failure(error)) }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            finish(.success(scan))
        }
    }
}
