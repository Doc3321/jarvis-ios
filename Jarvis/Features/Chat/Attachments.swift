import CoreTransferable
import ImageIO
import Observation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A file on a message: "media:<id>" on the server, plus its name (the name's extension says what it is).
struct MediaRef: Codable, Sendable, Hashable, Identifiable {
    enum Kind: Sendable { case image, video, audio, file }
    let id: String
    let name: String

    var kind: Kind {
        guard let t = UTType(filenameExtension: (name as NSString).pathExtension) else { return .image }
        return t.conforms(to: .audio) ? .audio : t.conforms(to: .movie) ? .video : t.conforms(to: .image) ? .image : .file
    }

    var symbol: String {
        switch kind { case .audio: "waveform"; case .video: "video"; case .image: "photo"; case .file: "doc.text" }
    }
}

/// Files that are being sent live here until the server has them; files already on the server are cached in Caches.
enum MediaFiles {
    static func outgoing(_ id: String, ext: String) -> URL {
        let dir = URL.applicationSupportDirectory.appending(path: "outgoing", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "\(id).\(ext)")
    }

    static func cached(_ ref: MediaRef) -> URL {
        let ext = (ref.name as NSString).pathExtension.lowercased()
        return URL.cachesDirectory.appending(path: "media", directoryHint: .isDirectory).appending(path: "\(ref.id).\(ext.isEmpty ? "bin" : ext)")
    }

    /// The local copy, downloaded once.
    static func local(_ ref: MediaRef) async throws -> URL {
        let url = cached(ref)
        if !FileManager.default.fileExists(atPath: url.path) { try await API.shared.download("/api/media/\(ref.id)/file", to: url) }
        return url
    }

    /// Reads an image file at the size needed, without decoding the full picture into memory.
    static func image(at url: URL, maxPixels: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }

    /// iPhone photos are HEIC and large. The server reads JPEG everywhere, so photos go out as JPEG, long side at most 3000.
    static func writeJPEG(from source: URL, to target: URL) -> Bool {
        guard let img = image(at: source, maxPixels: 3000),
              let out = CGImageDestinationCreateWithURL(target as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(out, img, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(out)
    }

    static func size(_ url: URL) -> Int64 { Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
}

/// A photo or video handed over by the picker as a file.
struct PickedFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try PickedFile(copying: $0.file) }
        FileRepresentation(importedContentType: .image) { try PickedFile(copying: $0.file) }
    }

    init(copying source: URL) throws {
        let ext = source.pathExtension.isEmpty ? "bin" : source.pathExtension
        url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ext)")
        try FileManager.default.copyItem(at: source, to: url)
    }
}

/// The files on the message being written. Each one uploads as soon as it is picked, from disk, under an id that never
/// changes: a retry (automatic or tapped) can't create a second copy on the server.
@MainActor @Observable
final class AttachmentBox {
    enum Progress: Equatable { case preparing, uploading(Double), failed(String), done }

    struct Item: Identifiable, Equatable {
        let id: String                  // also the clientUploadId
        var name: String
        var mime = "application/octet-stream"
        var file: URL?
        var progress: Progress = .preparing
        var mediaId: String?
        var ref: MediaRef? { mediaId.map { MediaRef(id: $0, name: name) } }
    }

    private(set) var items: [Item] = []
    var error: String?
    var section: String?
    static let limit = 6
    private static let maxVideo: Int64 = 300 * 1024 * 1024
    private var tasks: [String: Task<Void, Never>] = [:]

    var isEmpty: Bool { items.isEmpty }
    var uploading: Bool { items.contains { if case .uploading = $0.progress { return true }; return $0.progress == .preparing } }
    var failed: Bool { items.contains { if case .failed = $0.progress { return true }; return false } }
    var ready: Bool { !uploading && !failed }

    func add(photo: PhotosPickerItem) {
        guard let id = place("photo.jpg") else { return }
        tasks[id] = Task {
            do {
                guard let picked = try await photo.loadTransferable(type: PickedFile.self) else { throw APIError(status: 0, code: "unreadable", message: "Couldn't read that item.") }
                await prepare(id, source: picked.url, removeSource: true)
            } catch { set(id, .failed(error.localizedDescription)) }
        }
    }

    /// A file from Files, the camera or the recorder. Files from outside the app are copied first.
    /// False when the message is full.
    @discardableResult
    func add(file url: URL, name: String? = nil, removeSource: Bool = false) -> Bool {
        guard let id = place(name ?? url.lastPathComponent) else { return false }
        tasks[id] = Task { await prepare(id, source: url, removeSource: removeSource) }
        return true
    }

    func retry(_ id: String) {
        guard let i = index(id), case .failed = items[i].progress, items[i].file != nil else { return }
        tasks[id] = Task { await upload(id) }
    }

    func remove(_ id: String) {
        tasks.removeValue(forKey: id)?.cancel()
        if let i = index(id) {
            if let f = items[i].file { try? FileManager.default.removeItem(at: f) }
            items.remove(at: i)
        }
    }

    /// Hands the finished files to the message and empties the box.
    func take() -> [MediaRef] {
        let refs = items.compactMap(\.ref)
        items = []; tasks = [:]; error = nil
        return refs
    }

    func removeDone() { items.removeAll { $0.progress == .done } }

    private func index(_ id: String) -> Int? { items.firstIndex { $0.id == id } }
    private func set(_ id: String, _ p: Progress) { if let i = index(id) { items[i].progress = p } }

    private func place(_ name: String) -> String? {
        guard items.count < Self.limit else { error = "At most \(Self.limit) files on one message."; return nil }
        error = nil
        let id = clientId()
        items.append(Item(id: id, name: name))
        return id
    }

    private func prepare(_ id: String, source: URL, removeSource: Bool) async {
        let type = UTType(filenameExtension: source.pathExtension) ?? .data
        let photo = type.conforms(to: .image) && !type.conforms(to: .gif)
        let ext = photo ? "jpg" : source.pathExtension.lowercased()
        let target = MediaFiles.outgoing(id, ext: ext)
        let failure: String? = await Task.detached {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() }; if removeSource { try? FileManager.default.removeItem(at: source) } }
            if photo { return MediaFiles.writeJPEG(from: source, to: target) ? nil : "Couldn't read that photo." }
            do { try FileManager.default.copyItem(at: source, to: target); return nil } catch { return error.localizedDescription }
        }.value
        guard let i = index(id) else { try? FileManager.default.removeItem(at: target); return }      // removed meanwhile
        if let failure { items[i].progress = .failed(failure); return }
        if MediaFiles.size(target) > Self.maxVideo {
            try? FileManager.default.removeItem(at: target)
            items[i].progress = .failed("Over 300 MB. Send a shorter one.")
            return
        }
        items[i].file = target
        items[i].mime = photo ? "image/jpeg" : Self.mime(type, ext: ext)
        if photo || removeSource { items[i].name = ((items[i].name as NSString).deletingPathExtension) + "." + ext }
        await upload(id)
    }

    private static func mime(_ t: UTType, ext: String) -> String {
        if ext == "md" || ext == "markdown" { return "text/markdown" }
        if t.conforms(to: .mpeg4Audio) || t.preferredMIMEType == "audio/x-m4a" { return "audio/mp4" }
        return t.preferredMIMEType ?? "application/octet-stream"
    }

    private func upload(_ id: String) async {
        guard let i = index(id), let file = items[i].file else { return }
        let item = items[i]
        // Keeps going for a while if he leaves the app mid-upload; after that the chip offers a retry.
        let background = UIApplication.shared.beginBackgroundTask(withName: "upload")
        defer { UIApplication.shared.endBackgroundTask(background) }
        set(id, .uploading(0))
        var wait = 2.0
        for attempt in 1...4 {
            do {
                let up = try await Self.send(file, id: id, name: item.name, mime: item.mime, section: section) { [weak self] p in
                    Task { @MainActor in if let self, let i = self.index(id), case .uploading = self.items[i].progress { self.items[i].progress = .uploading(p) } }
                }
                guard let i = index(id) else { return }
                let ref = MediaRef(id: up.id, name: item.name)
                let cache = MediaFiles.cached(ref)
                try? FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? FileManager.default.moveItem(at: file, to: cache)
                items[i].file = cache
                items[i].mediaId = up.id
                items[i].progress = .done
                return
            } catch {
                if Task.isCancelled { return }
                let status = (error as? APIError)?.status
                let worthRetrying = error is URLError || status == 0 || status == 429 || (status ?? 0) >= 500
                if attempt == 4 || !worthRetrying { set(id, .failed(error.localizedDescription)); return }
                set(id, .uploading(0))
                try? await Task.sleep(for: .seconds(wait)); wait *= 2
                if Task.isCancelled { return }
            }
        }
    }

    private static func send(_ file: URL, id: String, name: String, mime: String, section: String?, progress: @escaping @Sendable (Double) -> Void) async throws -> MediaUploaded {
        var c = URLComponents(url: API.shared.url("/api/media"), resolvingAgainstBaseURL: true)!
        c.queryItems = [URLQueryItem(name: "clientUploadId", value: id), URLQueryItem(name: "name", value: name)] + (section.map { [URLQueryItem(name: "section", value: $0)] } ?? [])
        var r = URLRequest(url: c.url!)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("JarvisiOS/1", forHTTPHeaderField: "X-Jarvis-Client")
        r.setValue(mime, forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 120
        let out = try await API.shared.upload(r, file: file, progress: progress)
        return try API.decoder.decode(MediaUploaded.self, from: out)
    }
}

// MARK: Picking

/// Photos, camera and Files, attached to a screen once; the menu opens them.
struct AttachPickers: ViewModifier {
    let box: AttachmentBox
    @Binding var source: AttachSource?
    @State private var picked: [PhotosPickerItem] = []

    private func on(_ s: AttachSource) -> Binding<Bool> { Binding(get: { source == s }, set: { if !$0 && source == s { source = nil } }) }

    /// What the server reads as text (Media.cs).
    private static let documents: [UTType] = [.pdf, .plainText, .commaSeparatedText, .json] + ["md", "docx", "pptx", "xlsx"].compactMap { UTType(filenameExtension: $0) }

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: on(.photos), selection: $picked, maxSelectionCount: AttachmentBox.limit, matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible)
            .onChange(of: picked) { _, new in
                guard !new.isEmpty else { return }
                picked = []
                for i in new { box.add(photo: i) }
            }
            .fileImporter(isPresented: on(.files), allowedContentTypes: [.audio, .movie, .image] + Self.documents, allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { for u in urls { box.add(file: u) } }
            }
            .fullScreenCover(isPresented: on(.camera)) {
                CameraPicker { url in source = nil; if let url { box.add(file: url, name: url.pathExtension == "jpg" ? "photo.jpg" : "video.\(url.pathExtension)", removeSource: true) } }
                    .ignoresSafeArea()
            }
    }
}

enum AttachSource: Hashable { case photos, camera, files }

struct AttachMenu<L: View>: View {
    @Binding var source: AttachSource?
    @ViewBuilder var label: L

    var body: some View {
        Menu {
            Button { source = .photos } label: { Label("Photo or video", systemImage: "photo.on.rectangle") }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { source = .camera } label: { Label("Camera", systemImage: "camera") }
            }
            Button { source = .files } label: { Label("File", systemImage: "folder") }
        } label: { label }
        .accessibilityLabel("Attach")
        .accessibilityIdentifier("composer.attach")
    }
}

/// The system camera: a photo or a video, handed back as a file.
struct CameraPicker: UIViewControllerRepresentable {
    var onDone: (URL?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let c = UIImagePickerController()
        c.sourceType = .camera
        c.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        c.videoQuality = .typeHigh
        c.videoMaximumDuration = 180
        c.delegate = context.coordinator
        return c
    }
    func updateUIViewController(_ c: UIImagePickerController, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator(onDone: onDone) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onDone: (URL?) -> Void
        init(onDone: @escaping (URL?) -> Void) { self.onDone = onDone }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            let dir = FileManager.default.temporaryDirectory
            if let movie = info[.mediaURL] as? URL {
                let copy = dir.appending(path: "\(UUID().uuidString).\(movie.pathExtension.lowercased())")
                do { try FileManager.default.copyItem(at: movie, to: copy); onDone(copy) } catch { onDone(nil) }
            } else if let img = info[.originalImage] as? UIImage, let data = img.jpegData(compressionQuality: 0.9) {
                let file = dir.appending(path: "\(UUID().uuidString).jpg")
                do { try data.write(to: file); onDone(file) } catch { onDone(nil) }
            } else { onDone(nil) }
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onDone(nil) }
    }
}

/// The files on the message being written: a thumbnail each, with progress, retry and remove.
struct AttachmentChips: View {
    let box: AttachmentBox

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let e = box.error { Text(e).font(.footnote).foregroundStyle(Theme.urgent) }
            if !box.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) { ForEach(box.items) { AttachmentChip(item: $0, box: box) } }
                }
                if let why = box.items.compactMap({ if case .failed(let w) = $0.progress { return w } else { return nil } }).first {
                    Text("Not uploaded: \(why) Tap it to try again.").font(.footnote).foregroundStyle(Theme.urgent)
                }
            }
        }
    }
}

private struct AttachmentChip: View {
    let item: AttachmentBox.Item
    let box: AttachmentBox

    private var failed: Bool { if case .failed = item.progress { return true }; return false }

    var body: some View {
        ZStack {
            if let f = item.file, MediaRef(id: item.id, name: item.name).kind == .image { FileThumbnail(url: f) }
            else { Image(systemName: MediaRef(id: item.id, name: item.name).symbol).foregroundStyle(Theme.muted) }
            switch item.progress {
            case .preparing: ProgressView()
            case .uploading(let p): ProgressView(value: p).progressViewStyle(.circular).tint(.white)
            case .failed: Image(systemName: "arrow.clockwise").font(.title3.weight(.semibold)).foregroundStyle(Theme.urgent)
            case .done: EmptyView()
            }
        }
        .frame(width: 64, height: 64)
        .background(Theme.raised)
        .clipShape(.rect(cornerRadius: 16, style: .continuous))
        .onTapGesture { if failed { box.retry(item.id) } }
        .overlay(alignment: .topTrailing) {
            Button { box.remove(item.id) } label: {
                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.black, Theme.text).font(.body).padding(4)
            }
            .accessibilityLabel("Remove \(item.name)")
        }
    }
}

struct FileThumbnail: View {
    let url: URL
    var maxPixels = 300
    @State private var image: CGImage?

    var body: some View {
        Color.clear
            .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
            .clipped()
            .task(id: url) { let u = url, m = maxPixels; image = await Task.detached { MediaFiles.image(at: u, maxPixels: m) }.value }
    }
}

extension Message {
    private struct Link: Decodable { let label: String; let ref: String }
    /// The files on this message (kept by the server as "media:<id>" links).
    var media: [MediaRef] {
        guard let s = linksJson, s.contains("media:"), let links = try? JSONDecoder().decode([Link].self, from: Data(s.utf8)) else { return [] }
        return links.compactMap { $0.ref.hasPrefix("media:") ? MediaRef(id: String($0.ref.dropFirst(6)), name: $0.label) : nil }
    }
}
