import SwiftUI
import UIKit
import AVFoundation
import UniformTypeIdentifiers
import QuickLook
import PhotosUI
import CoreTransferable
import ImageIO

private func readAttachment(_ url: URL) throws -> Data {
    let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
    var data = Data()
    while data.count <= SpyderChatAttachment.maxBytes {
        let remaining = SpyderChatAttachment.maxBytes + 1 - data.count
        guard let piece = try handle.read(upToCount: min(64 * 1024, remaining)), !piece.isEmpty else { break }
        data.append(piece)
    }
    guard !data.isEmpty, data.count <= SpyderChatAttachment.maxBytes else { throw SpyderChatAttachment.Error.invalid }
    return data
}
/// Keep the native ABI bounded while allowing ordinary camera photos. Large
/// videos/documents are never truncated or silently converted.
private func pickedPhoto(_ url: URL) throws -> (Data, String) {
    let limit = SpyderNativeAttachmentInfo.maxBytes
    if let original = try? readAttachment(url), original.count <= limit {
        let ext = url.pathExtension.lowercased()
        return (original, "photo." + (ext.isEmpty ? "jpg" : ext))
    }
    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard (1...32 * 1024 * 1024).contains(size),
          let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Double, let height = properties[kCGImagePropertyPixelHeight] as? Double,
          width > 0, height > 0, width * height <= 64_000_000 else { throw SpyderChatAttachment.Error.invalid }
    for pixels in [2048, 1600, 1280, 960] {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { continue }
        for quality in [0.82, 0.64, 0.46] {
            let buffer = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(buffer as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(destination), buffer.length > 0, buffer.length <= limit { return (Data(referencing: buffer), "photo.jpg") }
        }
    }
    throw SpyderChatAttachment.Error.invalid
}
private func safeImage(_ data: Data) -> UIImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let width = properties[kCGImagePropertyPixelWidth] as? Double, let height = properties[kCGImagePropertyPixelHeight] as? Double,
          width > 0, height > 0, width * height <= 24_000_000,
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
    return UIImage(cgImage: image)
}
private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("spyder-media-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.protectionKey: FileProtectionType.complete])
    return folder
}
private struct SpyderPickedMedia: Transferable {
    let bytes: Data; let name: String; let kind: SpyderChatAttachment.Kind
    let clientID = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            let (data, name) = try pickedPhoto(file.file)
            return Self(bytes: data, name: name, kind: .photo)
        }
        FileRepresentation(importedContentType: .movie) { file in
            let ext = file.file.pathExtension.lowercased()
            return Self(bytes: try readAttachment(file.file), name: "video." + (ext.isEmpty ? "mov" : ext), kind: .video)
        }
    }
}

/// Explicit user-initiated selection and send, scoped to a single persona and server.
struct SpyderChatMediaComposer: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let peer: String
    @State private var owner: String?
    @State private var server = ""
    @State private var picked: PhotosPickerItem?
    @State private var pending: SpyderPickedMedia?
    @State private var selecting = false
    @State private var transportReady = false
    @State private var checkingTransport = true
    @State private var busy = false
    @State private var error: String?
    @State private var recorder: AVAudioRecorder?
    @State private var folder: URL?
    @State private var job: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var started: Date?
    @State private var previewPlayer: AVAudioPlayer?
    private var validScope: Bool { phase == .active && owner != nil && owner == chat.activePersonaID && server == chat.serverAddress }
    var body: some View {
        NavigationStack {
            List {
                if checkingTransport { ProgressView("Проверяем доступность вложений…") }
                else if !transportReady { Text("Вложения сейчас недоступны. Проверьте подключение.").font(.footnote) }
                Section {
                    PhotosPicker(selection: $picked, matching: .any(of: [.images, .videos])) { Label("Фото или видео", systemImage: "photo.on.rectangle") }.disabled(!transportReady || busy || recorder != nil || pending != nil)
                    Button { selecting = true } label: { Label("Выбрать файл", systemImage: "doc") }.disabled(!transportReady || busy || recorder != nil || pending != nil)
                    if recorder != nil {
                        Button(role: .destructive) { finishRecording() } label: { Label("Остановить запись", systemImage: "stop.circle") }
                        TimelineView(.periodic(from: Date(), by: 1)) { context in
                            Text("Запись · \(Int(context.date.timeIntervalSince(started ?? context.date))) с").monospacedDigit()
                        }
                    } else {
                        Button { startRecording() } label: { Label("Записать голосовое", systemImage: "mic") }.disabled(!transportReady || busy || pending != nil)
                    }
                } footer: { Text(LocalizedStringKey(chat.usesCandidateEvents ? "До 1 МиБ на файл. Получение данных требует доступности устройства отправителя. Крупные вложения пока не поддерживаются." : "Devnet: до 2 МиБ на файл, не более 8 вложений за 7 дней.")) }
                if let pending {
                    Section("Готово к отправке") {
                        Label(pending.name, systemImage: pending.kind.icon).lineLimit(2)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(pending.bytes.count), countStyle: .file)).foregroundStyle(.secondary)
                        if pending.kind == .photo, let image = safeImage(pending.bytes) {
                            Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: 180)
                        }
                        if pending.kind == .audio {
                            Button(LocalizedStringKey(previewPlayer?.isPlaying == true ? "Остановить" : "Прослушать")) { previewVoice(pending.bytes) }.disabled(busy)
                        }
                        Button("Отправить") { send(pending) }.disabled(!transportReady || busy || !validScope || pending.bytes.count > chat.attachmentLimit)
                        if pending.bytes.count > chat.attachmentLimit { Text("Файл превышает допустимый размер.").foregroundStyle(.secondary) }
                        Button("Отменить выбор", role: .cancel) { stopPreview(); self.pending = nil }.disabled(busy)
                    }
                }
                if busy { ProgressView("Обработка…") }
                if chat.usesCandidateEvents, pending != nil { Text("Фотографии могут быть сжаты. Отправка означает сохранение в защищённой очереди, а не доставку собеседнику.").font(.footnote).foregroundStyle(.secondary) }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }.navigationTitle("Вложения").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
            .fileImporter(isPresented: $selecting, allowedContentTypes: [.data]) { result in
                guard validScope, !busy, recorder == nil else { return }
                do { let url = try result.get(); let granted = url.startAccessingSecurityScopedResource(); defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    let type = UTType(filenameExtension: url.pathExtension)
                    let kind: SpyderChatAttachment.Kind = type?.conforms(to: .image) == true ? .photo : type?.conforms(to: .movie) == true ? .video : type?.conforms(to: .audio) == true ? .audio : .document
                    if kind == .photo, chat.usesCandidateEvents {
                        let (data, name) = try pickedPhoto(url)
                        pending = .init(bytes: data, name: name, kind: .photo)
                    } else {
                        pending = .init(bytes: try readAttachment(url), name: String(url.lastPathComponent.prefix(100)), kind: kind)
                    }
                    error = nil
                } catch { self.error = error.localizedDescription }
            }
            .onChange(of: picked) { _, item in
                guard let item, validScope else { return }; let token = generation; busy = true; error = nil
                job = Task {
                    defer { if token == generation { busy = false; picked = nil } }
                    do { let media = try await item.loadTransferable(type: SpyderPickedMedia.self)
                    guard validScope, token == generation, !Task.isCancelled else { return }
                    guard let media else { throw SpyderChatAttachment.Error.invalid }; pending = media
                } catch { if token == generation { self.error = error.localizedDescription } }
                }
            }
            .onAppear { owner = chat.activePersonaID; server = chat.serverAddress }
            .task { transportReady = await chat.mediaSupported(); checkingTransport = false }
            .onDisappear { reset() }
            .onChange(of: chat.activePersonaID) { _, _ in reset(); dismiss() }
            .onChange(of: chat.serverAddress) { _, _ in reset(); dismiss() }
            .onChange(of: chat.candidateMessageEpoch) { old, new in if chat.usesCandidateEvents, old != new { reset(); dismiss() } }
            .onChange(of: phase) { _, value in if value == .background { reset(); dismiss() } }
        }
    }
    private func send(_ media: SpyderPickedMedia) {
        guard validScope, !busy, media.bytes.count <= chat.attachmentLimit else { return }; let token = generation; busy = true; error = nil
        stopPreview()
        job = Task {
            do { try await chat.sendAttachment(to: peer, data: media.bytes, kind: media.kind, name: media.name, clientID: media.clientID)
                guard token == generation, validScope else { return }; pending = nil; busy = false; dismiss()
            } catch { if token == generation { self.error = error.localizedDescription; busy = false } }
        }
    }
    private func startRecording() {
        guard validScope, !busy else { return }; let token = generation; busy = true; error = nil
        job = Task {
            let allowed = await AVAudioApplication.requestRecordPermission()
            guard token == generation, validScope, !Task.isCancelled else { if token == generation { busy = false }; return }
            defer { busy = false }
            guard allowed else { error = "Разрешите микрофон в настройках iOS."; return }
            do {
                let dir = try temporaryFolder(); folder = dir
                let session = AVAudioSession.sharedInstance(); try session.setCategory(.record, mode: .default); try session.setActive(true)
                let recording = try AVAudioRecorder(url: dir.appendingPathComponent("voice.m4a"), settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 24000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000])
                guard recording.record(forDuration: 60) else { throw SpyderChatAttachment.Error.invalid }
                recorder = recording; started = Date()
                job = Task { do { try await Task.sleep(for: .seconds(60)); if token == generation, validScope { finishRecording() } } catch {} }
            } catch { self.error = error.localizedDescription; stopRecording() }
        }
    }
    private func finishRecording() {
        guard let recorder, validScope else { stopRecording(); return }
        recorder.stop()
        defer { stopRecording() }
        do { pending = .init(bytes: try readAttachment(recorder.url), name: "voice.m4a", kind: .audio) }
        catch { self.error = error.localizedDescription }
    }
    private func stopRecording() {
        let hadAudio = recorder != nil || folder != nil
        recorder?.stop(); recorder = nil; started = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }; folder = nil
        if hadAudio { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
    private func previewVoice(_ data: Data) {
        guard validScope else { return }
        if previewPlayer?.isPlaying == true { stopPreview(); return }
        stopPreview()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(data: data)
            guard player.play() else { throw SpyderChatAttachment.Error.invalid }
            previewPlayer = player
        } catch { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation); self.error = error.localizedDescription }
    }
    private func stopPreview() {
        guard let previewPlayer else { return }
        previewPlayer.stop(); self.previewPlayer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    private func reset() { stopPreview(); generation = UUID(); job?.cancel(); job = nil; pending = nil; picked = nil; busy = false; stopRecording() }
}

/// Never automatically downloads, plays, opens links, or writes received bytes.
struct SpyderChatMediaPreview: View {
    @EnvironmentObject private var chat: SpyderChatStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    let item: SpyderChatAttachment?
    let message: SpyderServerMessage
    let peer: String
    @State private var data: Data?
    @State private var player: AVAudioPlayer?
    @State private var file: URL?
    @State private var folder: URL?
    @State private var error: String?
    @State private var owner: String?
    @State private var server = ""
    @State private var job: Task<Void, Never>?
    @State private var busy = false
    @State private var chunksDone = 0
    @State private var chunksTotal = 0
    @State private var generation = UUID()
    private var kind: SpyderChatAttachment.Kind {
        if let item { return item.kind }
        switch message.nativeAttachment?.kind { case "photo": return .photo; case "video": return .video; case "voice": return .audio; default: return .document }
    }
    private var filename: String { item?.name ?? message.nativeAttachment?.filename ?? "" }
    private var byteCount: Int { item?.count ?? message.nativeAttachment?.bytes ?? 0 }
    private var scope: Bool { phase == .active && owner != nil && owner == chat.activePersonaID && server == chat.serverAddress }
    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Label(LocalizedStringKey(kind.title), systemImage: kind.icon).font(.headline)
                Text(filename).lineLimit(2); Text(ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)).font(.caption).foregroundStyle(.secondary)
                if let data {
                    if kind == .photo {
                        if let image = safeImage(data) { Image(uiImage: image).resizable().scaledToFit() }
                        else { Text("Изображение не поддерживается или слишком большое.") }
                    } else if kind == .audio {
                        if let player {
                            TimelineView(.periodic(from: Date(), by: 0.25)) { _ in
                                VStack {
                                    Slider(value: Binding(get: { player.currentTime }, set: { player.currentTime = $0 }), in: 0...max(player.duration, 0.01))
                                    Text("\(Int(player.currentTime)) / \(Int(player.duration)) с").monospacedDigit().font(.caption)
                                    Button(LocalizedStringKey(player.isPlaying ? "Пауза" : "Продолжить")) {
                                        if player.isPlaying { player.pause() }
                                        else { if player.currentTime >= player.duration { player.currentTime = 0 }; _ = player.play() }
                                    }
                                }
                            }
                            HStack {
                                Button("1×") { player.rate = 1 }
                                Button("1.5×") { player.rate = 1.5 }
                                Button("2×") { player.rate = 2 }
                            }.buttonStyle(.bordered)
                            Button("Остановить") { stopPlayback() }
                        } else { Button("Воспроизвести") { play(data) } }
                    } else if let file { SpyderQuickLook(url: file) }
                    else { Button("Открыть локальный просмотр") { openFile(data) } }
                } else if busy {
                    if chunksTotal > 0 { ProgressView(value: Double(chunksDone), total: Double(chunksTotal)) { Text("Получено \(chunksDone) из \(chunksTotal) блоков") } }
                    else { ProgressView("Загрузка и проверка…") }
                    Button("Отменить загрузку") { clear() }
                }
                else { Button("Загрузить и расшифровать") { download() }.disabled(!scope) }
                if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
            }.padding().navigationTitle("Вложение").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
                .onAppear { owner = chat.activePersonaID; server = chat.serverAddress }
                .onDisappear { clear() }
                .onChange(of: phase) { _, value in if value != .active { clear(); dismiss() } }
                .onChange(of: chat.activePersonaID) { _, _ in clear(); dismiss() }
                .onChange(of: chat.serverAddress) { _, _ in clear(); dismiss() }
                .onChange(of: chat.candidateMessageEpoch) { old, new in if chat.usesCandidateEvents, old != new { clear(); dismiss() } }
        }
    }
    private func download() {
        guard scope, !busy else { return }; busy = true; error = nil
        let token = generation
        job = Task {
            defer { if token == generation { busy = false } }
            do {
                let bytes: Data
                if let item { bytes = try await chat.downloadAttachment(item, message: message, peer: peer) }
                else { bytes = try await chat.downloadNativeAttachment(message: message, peer: peer) { done, total in
                    guard token == generation else { return }; chunksDone = done; chunksTotal = total
                } }
                guard scope, token == generation, !Task.isCancelled else { return }; data = bytes
            } catch { if token == generation, !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
    private func play(_ data: Data) {
        guard scope else { return }
        stopPlayback()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            let next = try AVAudioPlayer(data: data)
            next.enableRate = true
            guard next.play() else { throw SpyderChatAttachment.Error.invalid }
            player = next
        } catch {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            self.error = error.localizedDescription
        }
    }
    private func stopPlayback() {
        guard let player else { return }
        player.stop(); self.player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    private func openFile(_ data: Data) {
        guard scope else { return }; do {
            let ext = (filename as NSString).pathExtension.lowercased()
            let allowed = ["pdf", "txt", "rtf", "csv", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "mov", "mp4", "m4v"]
            guard allowed.contains(ext) else { throw SpyderChatAttachment.Error.invalid }
            let dir = try temporaryFolder(); folder = dir
            let url = dir.appendingPathComponent("attachment." + ext, isDirectory: false)
            try data.write(to: url, options: [.atomic, .completeFileProtection]); file = url
        } catch { self.error = error.localizedDescription }
    }
    private func clear() { generation = UUID(); job?.cancel(); job = nil; stopPlayback(); chunksDone = 0; chunksTotal = 0; busy = false; data = nil; file = nil; if let folder { try? FileManager.default.removeItem(at: folder) }; folder = nil }
}
private struct SpyderQuickLook: UIViewControllerRepresentable {
    let url: URL
    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL; init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
    func makeCoordinator() -> Coordinator { Coordinator(url) }
    func makeUIViewController(context: Context) -> QLPreviewController { let c = QLPreviewController(); c.dataSource = context.coordinator; return c }
    func updateUIViewController(_ uiViewController: QLPreviewController, context: Context) {}
}
