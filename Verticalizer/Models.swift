import SwiftUI
import Photos

enum OutputFormat: String, CaseIterable, Identifiable {
    case story, feed

    var id: String { rawValue }

    var size: CGSize {
        switch self {
        case .story: return CGSize(width: 1080, height: 1920)
        case .feed: return CGSize(width: 1080, height: 1350)
        }
    }

    var title: String {
        switch self {
        case .story: return "9:16 Story/Reel"
        case .feed: return "4:5 Feed"
        }
    }

    var name: String {
        switch self {
        case .story: return "Story / Reel"
        case .feed: return "Feed-post"
        }
    }

    var ratio: String {
        switch self {
        case .story: return "9:16"
        case .feed: return "4:5"
        }
    }
}

enum ItemState: Equatable {
    case pending
    case working(Double)
    case done(String)
    case failed(String)

    var isDone: Bool { if case .done = self { return true } else { return false } }
}

@MainActor
final class QueueItem: ObservableObject, Identifiable {
    let id = UUID()
    let asset: PHAsset

    @Published var trimStart: Double = 0
    @Published var trimEnd: Double
    @Published var verticalize: Bool
    @Published var state: ItemState = .pending
    @Published var thumbnail: UIImage?

    init(asset: PHAsset) {
        self.asset = asset
        self.trimEnd = asset.duration
        self.verticalize = asset.pixelWidth > asset.pixelHeight
    }

    var isVideo: Bool { asset.mediaType == .video }
    var isLandscape: Bool { asset.pixelWidth > asset.pixelHeight }
    var duration: Double { asset.duration }
    var isTrimmed: Bool { isVideo && (trimStart > 0.05 || trimEnd < duration - 0.05) }
    var needsExport: Bool { verticalize || isTrimmed }

    func resetEdits() {
        trimStart = 0
        trimEnd = duration
        verticalize = isLandscape
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var authStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var items: [QueueItem] = []
    @Published var isProcessing = false
    @Published var summary: String?

    var authorized: Bool { authStatus == .authorized || authStatus == .limited }
    var pendingCount: Int { items.filter { !$0.state.isDone }.count }

    func requestAuth() async {
        authStatus = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    func add(identifiers: [String]) {
        guard !identifiers.isEmpty else { return }
        let result = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var byId: [String: PHAsset] = [:]
        result.enumerateObjects { asset, _, _ in byId[asset.localIdentifier] = asset }
        for id in identifiers {
            guard let asset = byId[id], !items.contains(where: { $0.asset.localIdentifier == id }) else { continue }
            let item = QueueItem(asset: asset)
            items.append(item)
            Library.loadThumbnail(for: item)
        }
        summary = nil
    }

    func clear() {
        items.removeAll()
        summary = nil
    }

    func processAll(format: OutputFormat, deleteOriginals: Bool, albumTitle: String) async {
        guard !isProcessing else { return }
        isProcessing = true
        summary = nil
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            isProcessing = false
            UIApplication.shared.isIdleTimerDisabled = false
        }

        let album: PHAssetCollection
        do {
            album = try await Library.album(named: albumTitle)
        } catch {
            summary = "Kon album \"\(albumTitle)\" niet maken: \(error.localizedDescription)"
            return
        }

        var replaced: [PHAsset] = []
        var saved = 0
        var failed = 0

        for item in items where !item.state.isDone {
            item.state = .working(0)
            do {
                if item.needsExport {
                    let url: URL
                    if item.isVideo {
                        url = try await Processor.exportVideo(
                            asset: item.asset,
                            start: item.trimStart,
                            end: item.trimEnd,
                            verticalize: item.verticalize,
                            size: format.size
                        ) { progress in
                            Task { @MainActor in
                                if case .working = item.state { item.state = .working(progress) }
                            }
                        }
                    } else {
                        url = try await Processor.renderPhoto(asset: item.asset, size: format.size)
                    }
                    try await Library.saveCopy(of: url, isVideo: item.isVideo, original: item.asset, album: album)
                    replaced.append(item.asset)
                    let label: String
                    switch (item.isTrimmed, item.verticalize) {
                    case (true, true): label = "Getrimd + verticaal"
                    case (true, false): label = "Getrimd"
                    default: label = "Verticaal"
                    }
                    item.state = .done("\(label) · in \(albumTitle)")
                } else {
                    try await Library.add(item.asset, to: album)
                    item.state = .done("Origineel in \(albumTitle)")
                }
                saved += 1
            } catch {
                item.state = .failed(error.localizedDescription)
                failed += 1
            }
        }

        var deletedText = ""
        if deleteOriginals && !replaced.isEmpty {
            do {
                try await Library.delete(replaced)
                deletedText = " \(replaced.count) origine\(replaced.count == 1 ? "el" : "len") verwijderd."
            } catch {
                deletedText = " Originelen niet verwijderd."
            }
        }

        var text = "\(saved) item\(saved == 1 ? "" : "s") in \"\(albumTitle)\" gezet."
        text += deletedText
        if failed > 0 { text += " \(failed) mislukt." }
        summary = text
    }
}
