import AVFoundation
import Combine
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Extensión de compartir: copia lo que llega al App Group, deja elegir destino
/// (Momento, Historia o Mensaje) y abre Moments en ese creador.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        let root = ShareSheetView(
            model: model,
            onCancel: { [weak self] in self?.cancel() },
            onChoose: { [weak self] target in self?.choose(target) }
        )
        let host = UIHostingController(rootView: root)
        host.view.backgroundColor = .clear
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
            .flatMap { $0.attachments ?? [] }
        model.load(providers: providers)
    }

    private func cancel() {
        model.discard()
        extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }

    private func choose(_ target: SharedInboxManifest.Target) {
        guard let id = model.commit(target: target), let url = SharedInbox.openURL(id: id, target: target) else {
            cancel()
            return
        }
        // Aunque el enlace no abra la app, el paquete queda pendiente y se abre al entrar.
        SharedInbox.markPending(id: id, target: target)
        openContainingApp(url)
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// Las extensiones de compartir no pueden abrir su app por API pública: se busca la
    /// UIApplication en la cadena de respuesta y se llama a `openURL:options:completionHandler:`.
    private func openContainingApp(_ url: URL) {
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current.isKind(of: NSClassFromString("UIApplication") ?? NSObject.self),
               current.responds(to: selector) {
                typealias OpenURL = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
                let implementation = current.method(for: selector)
                let open = unsafeBitCast(implementation, to: OpenURL.self)
                open(current, selector, url as NSURL, NSDictionary(), nil)
                return
            }
            responder = current.next
        }
    }
}

// MARK: - Modelo

struct SharedPreviewItem: Identifiable {
    let id = UUID()
    let kind: SharedInboxManifest.Item.Kind
    let thumbnail: UIImage?
    let duration: Double?
}

@MainActor
final class ShareModel: ObservableObject {
    enum Phase {
        case loading
        case ready
        case failed
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var previews: [SharedPreviewItem] = []
    @Published private(set) var skippedCount = 0

    private let packageId = UUID().uuidString
    private var items: [SharedInboxManifest.Item] = []

    var lastTarget: SharedInboxManifest.Target? { SharedInbox.lastTarget }

    var photoCount: Int { items.filter { $0.kind == .image }.count }
    var videoCount: Int { items.filter { $0.kind == .video }.count }

    func load(providers: [NSItemProvider]) {
        SharedInbox.purge()
        Task {
            guard let folder = SharedInbox.folderURL(for: packageId) else {
                phase = .failed
                return
            }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let usable = providers.filter { Self.mediaType(of: $0) != nil }
            skippedCount = max(0, usable.count - SharedInbox.maxItems)

            for (index, provider) in usable.prefix(SharedInbox.maxItems).enumerated() {
                guard let loaded = await Self.copy(provider, index: index, into: folder) else { continue }
                items.append(loaded.item)
                previews.append(SharedPreviewItem(kind: loaded.item.kind, thumbnail: loaded.thumbnail, duration: loaded.item.duration))
            }
            phase = items.isEmpty ? .failed : .ready
        }
    }

    /// Motivo por el que un destino no admite esta selección (nil si la admite).
    func unavailableReason(for target: SharedInboxManifest.Target) -> String? {
        switch target {
        case .story:
            if items.count > 1 { return L("share.reason.storySingle") }
            if let video = items.first, video.kind == .video, (video.duration ?? 0) > SharedInbox.maxStoryVideoDuration {
                return L("share.reason.storyVideoLong")
            }
        case .moment:
            if items.contains(where: { $0.kind == .video && ($0.duration ?? 0) > SharedInbox.maxMomentVideoDuration }) {
                return L("share.reason.momentVideoLong")
            }
        case .message:
            break
        }
        return nil
    }

    func commit(target: SharedInboxManifest.Target) -> String? {
        guard phase == .ready, unavailableReason(for: target) == nil else { return nil }
        let manifest = SharedInboxManifest(id: packageId, createdAt: Date(), target: target, items: items)
        do {
            try SharedInbox.writeManifest(manifest)
            return packageId
        } catch {
            return nil
        }
    }

    func discard() {
        SharedInbox.remove(id: packageId)
    }

    // MARK: Lectura de adjuntos

    private struct Loaded {
        let item: SharedInboxManifest.Item
        let thumbnail: UIImage?
    }

    private static func mediaType(of provider: NSItemProvider) -> UTType? {
        let types = provider.registeredTypeIdentifiers.compactMap(UTType.init)
        if let movie = types.first(where: { $0.conforms(to: .movie) }) { return movie }
        if let image = types.first(where: { $0.conforms(to: .image) }) { return image }
        return nil
    }

    private static func copy(_ provider: NSItemProvider, index: Int, into folder: URL) async -> Loaded? {
        guard let type = mediaType(of: provider) else { return nil }
        let isVideo = type.conforms(to: .movie)
        let ext = type.preferredFilenameExtension ?? (isVideo ? "mov" : "jpg")
        let fileName = "\(index).\(ext)"
        let destination = folder.appendingPathComponent(fileName)

        var copied = await copyFileRepresentation(provider, type: type, to: destination)
        if !copied, !isVideo {
            // Algunas apps (capturas, editores) solo ofrecen la imagen en memoria.
            copied = await writeInMemoryImage(provider, to: folder.appendingPathComponent("\(index).jpg"))
            if copied {
                return await describe(fileURL: folder.appendingPathComponent("\(index).jpg"), kind: .image)
            }
        }
        guard copied else { return nil }
        return await describe(fileURL: destination, kind: isVideo ? .video : .image)
    }

    private static func copyFileRepresentation(_ provider: NSItemProvider, type: UTType, to destination: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url else {
                    continuation.resume(returning: false)
                    return
                }
                do {
                    try? FileManager.default.removeItem(at: destination)
                    try FileManager.default.copyItem(at: url, to: destination)
                    continuation.resume(returning: true)
                } catch {
                    continuation.resume(returning: false)
                }
            }
        }
    }

    private static func writeInMemoryImage(_ provider: NSItemProvider, to destination: URL) async -> Bool {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.image.identifier, options: nil) { item, _ in
                var data: Data?
                if let image = item as? UIImage {
                    data = image.jpegData(compressionQuality: 0.92)
                } else if let raw = item as? Data {
                    data = raw
                } else if let url = item as? URL {
                    data = try? Data(contentsOf: url)
                }
                guard let data, (try? data.write(to: destination, options: .atomic)) != nil else {
                    continuation.resume(returning: false)
                    return
                }
                continuation.resume(returning: true)
            }
        }
    }

    private static func describe(fileURL: URL, kind: SharedInboxManifest.Item.Kind) async -> Loaded {
        switch kind {
        case .image:
            let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil)
            var width: Int?
            var height: Int?
            if let source,
               let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                width = properties[kCGImagePropertyPixelWidth] as? Int
                height = properties[kCGImagePropertyPixelHeight] as? Int
                // EXIF 5–8: la foto está girada 90°, ancho y alto van al revés.
                if let orientation = properties[kCGImagePropertyOrientation] as? Int, orientation >= 5 {
                    swap(&width, &height)
                }
            }
            let item = SharedInboxManifest.Item(file: fileURL.lastPathComponent, kind: .image, duration: nil, pixelWidth: width, pixelHeight: height)
            return Loaded(item: item, thumbnail: source.flatMap(thumbnail(from:)))
        case .video:
            let asset = AVURLAsset(url: fileURL)
            let duration = (try? await asset.load(.duration)).map(CMTimeGetSeconds)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 360, height: 360)
            let frame = try? await generator.image(at: CMTime(seconds: 0.1, preferredTimescale: 600)).image
            let item = SharedInboxManifest.Item(file: fileURL.lastPathComponent, kind: .video, duration: duration, pixelWidth: nil, pixelHeight: nil)
            return Loaded(item: item, thumbnail: frame.map { UIImage(cgImage: $0) })
        }
    }

    /// Miniatura reducida sin descodificar la foto entera (las extensiones tienen poca memoria).
    private static func thumbnail(from source: CGImageSource) -> UIImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 360,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

func L(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}

// MARK: - Vista

private enum ShareStyle {
    static let ink = Color(red: 11 / 255, green: 18 / 255, blue: 21 / 255)
    static let cream = Color(red: 250 / 255, green: 249 / 255, blue: 246 / 255)
}

struct ShareSheetView: View {
    @ObservedObject var model: ShareModel
    let onCancel: () -> Void
    let onChoose: (SharedInboxManifest.Target) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var appeared = false

    private var background: Color { colorScheme == .dark ? ShareStyle.ink : ShareStyle.cream }
    private var foreground: Color { colorScheme == .dark ? ShareStyle.cream : ShareStyle.ink }

    var body: some View {
        // iOS ya presenta la extensión en su propia hoja: el contenido la ocupa entera.
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            PreviewFan(previews: model.previews, isLoading: model.phase == .loading)
                .frame(height: 230)
                .scaleEffect(appeared ? 1 : 0.86)
                .opacity(appeared ? 1 : 0)

            Text(L("share.title"))
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(foreground)
                .padding(.top, 26)

            Text(summary)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(foreground.opacity(0.55))
                .padding(.top, 6)
                .animation(.easeOut(duration: 0.2), value: model.previews.count)

            Spacer(minLength: 24)

            VStack(spacing: 10) {
                ForEach([SharedInboxManifest.Target.moment, .story, .message], id: \.self) { target in
                    DestinationRow(
                        target: target,
                        reason: model.phase == .ready ? model.unavailableReason(for: target) : nil,
                        isLast: model.lastTarget == target,
                        isEnabled: model.phase == .ready && model.unavailableReason(for: target) == nil,
                        foreground: foreground,
                        onTap: {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            onChoose(target)
                        }
                    )
                }
            }
            .padding(.horizontal, 16)
            .offset(y: appeared ? 0 : 40)
            .opacity(appeared ? 1 : 0)

            Button(action: onCancel) {
                Text(L("share.cancel"))
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(foreground.opacity(0.7))
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
            }
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background.ignoresSafeArea())
        .onAppear {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.84)) { appeared = true }
        }
    }

    private var summary: String {
        switch model.phase {
        case .loading:
            return L("share.loading")
        case .failed:
            return L("share.error")
        case .ready:
            var parts: [String] = []
            if model.photoCount > 0 {
                parts.append(model.photoCount == 1 ? L("share.summary.photo") : String(format: L("share.summary.photos"), model.photoCount))
            }
            if model.videoCount > 0 {
                parts.append(model.videoCount == 1 ? L("share.summary.video") : String(format: L("share.summary.videos"), model.videoCount))
            }
            var text = parts.joined(separator: " · ")
            if model.skippedCount > 0 {
                text += " · " + String(format: L("share.summary.limit"), SharedInbox.maxItems)
            }
            return text
        }
    }
}

private struct DestinationRow: View {
    let target: SharedInboxManifest.Target
    let reason: String?
    let isLast: Bool
    let isEnabled: Bool
    let foreground: Color
    let onTap: () -> Void

    private var icon: String {
        switch target {
        case .moment: return "square.on.square"
        case .story: return "circle.dashed"
        case .message: return "paperplane"
        }
    }

    private var title: String {
        switch target {
        case .moment: return L("share.target.moment.title")
        case .story: return L("share.target.story.title")
        case .message: return L("share.target.message.title")
        }
    }

    private var subtitle: String {
        if let reason { return reason }
        switch target {
        case .moment: return L("share.target.moment.subtitle")
        case .story: return L("share.target.story.subtitle")
        case .message: return L("share.target.message.subtitle")
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(isLast ? foreground : foreground.opacity(0.08))
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(isLast ? (foreground == ShareStyle.ink ? ShareStyle.cream : ShareStyle.ink) : foreground)
                }
                .frame(width: 46, height: 46)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(foreground)
                        if isLast && isEnabled {
                            Text(L("share.last"))
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(foreground.opacity(0.6))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(foreground.opacity(0.08)))
                        }
                    }
                    Text(subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(foreground.opacity(reason == nil ? 0.55 : 0.75))
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(foreground.opacity(0.3))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(foreground.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(foreground.opacity(isLast && isEnabled ? 0.22 : 0.08), lineWidth: 1)
            )
            .opacity(isEnabled ? 1 : 0.45)
        }
        .buttonStyle(PressScaleStyle())
        .disabled(!isEnabled)
    }
}

private struct PreviewFan: View {
    static let cardSize = CGSize(width: 150, height: 200)

    let previews: [SharedPreviewItem]
    let isLoading: Bool

    var body: some View {
        ZStack {
            if previews.isEmpty {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
                    .frame(width: Self.cardSize.width, height: Self.cardSize.height)
                    .overlay {
                        if isLoading { ProgressView() }
                    }
            }
            let shown = Array(previews.prefix(3))
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, preview in
                let spread = Double(index) - Double(shown.count - 1) / 2
                PreviewCard(preview: preview)
                    .rotationEffect(.degrees(spread * 9))
                    .offset(x: spread * 52, y: abs(spread) * 10)
                    .zIndex(Double(index))
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            }
            if previews.count > 3 {
                Text("+\(previews.count - 3)")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.black.opacity(0.7)))
                    .offset(x: 92, y: 86)
                    .zIndex(10)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: previews.count)
    }
}

private struct PreviewCard: View {
    let preview: SharedPreviewItem

    var body: some View {
        Group {
            if let thumbnail = preview.thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.secondary.opacity(0.2)
            }
        }
        .frame(width: PreviewFan.cardSize.width, height: PreviewFan.cardSize.height)
        .clipped()
        .overlay(alignment: .bottomLeading) {
            if preview.kind == .video {
                HStack(spacing: 4) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 10, weight: .bold))
                    if let duration = preview.duration {
                        Text(Self.format(duration))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .padding(10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.9), lineWidth: 3)
        )
        .shadow(color: .black.opacity(0.22), radius: 16, y: 8)
    }

    private static func format(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
