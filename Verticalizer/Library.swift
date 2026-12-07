import Photos
import UIKit
import AVFoundation

struct AppError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Kleine referentie-container om een waarde uit een performChanges-blok te halen.
private final class Box<T> {
    var value: T?
}

enum Library {
    static let defaultAlbumTitle = "Post"

    static func albumTitle(forArtist artist: String) -> String {
        let name = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? defaultAlbumTitle : "\(name) - Post"
    }

    // MARK: Lezen

    @MainActor
    static func loadThumbnail(for item: QueueItem) {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(
            for: item.asset,
            targetSize: CGSize(width: 240, height: 240),
            contentMode: .aspectFill,
            options: options
        ) { image, _ in
            guard let image else { return }
            Task { @MainActor in item.thumbnail = image }
        }
    }

    static func image(for asset: PHAsset, maxSide: CGFloat) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: maxSide, height: maxSide),
                contentMode: .aspectFit,
                options: options
            ) { image, _ in
                continuation.resume(returning: image)
            }
        }
    }

    static func avAsset(for asset: PHAsset, progress: (@Sendable (Double) -> Void)? = nil) async throws -> AVAsset {
        try await withCheckedThrowingContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current
            if let progress {
                options.progressHandler = { value, _, _, _ in progress(value) }
            }
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, info in
                if let avAsset {
                    continuation.resume(returning: avAsset)
                } else {
                    let err = info?[PHImageErrorKey] as? Error
                    continuation.resume(throwing: err ?? AppError("Kon video niet laden"))
                }
            }
        }
    }

    static func imageData(for asset: PHAsset) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
                if let data {
                    continuation.resume(returning: data)
                } else {
                    let err = info?[PHImageErrorKey] as? Error
                    continuation.resume(throwing: err ?? AppError("Kon foto niet laden"))
                }
            }
        }
    }

    // MARK: Schrijven

    static func album(named albumTitle: String) async throws -> PHAssetCollection {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", albumTitle)
        if let existing = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject {
            return existing
        }
        let box = Box<String>()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: albumTitle)
            box.value = request.placeholderForCreatedAssetCollection.localIdentifier
        }
        guard let id = box.value,
              let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject else {
            throw AppError("Album \"\(albumTitle)\" niet gevonden na aanmaken")
        }
        return album
    }

    /// Bewaart een bewerkte kopie met dezelfde datum en locatie als het origineel, en zet hem in het album.
    static func saveCopy(of fileURL: URL, isVideo: Bool, original: PHAsset, album: PHAssetCollection) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = true
            request.addResource(with: isVideo ? .video : .photo, fileURL: fileURL, options: options)
            request.creationDate = original.creationDate
            request.location = original.location
            if let placeholder = request.placeholderForCreatedAsset,
               let albumRequest = PHAssetCollectionChangeRequest(for: album) {
                albumRequest.addAssets([placeholder] as NSArray)
            }
        }
    }

    static func add(_ asset: PHAsset, to album: PHAssetCollection) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest(for: album)?.addAssets([asset] as NSArray)
        }
    }

    /// iOS vraagt hier zelf om bevestiging en zet ze in "Recent verwijderd".
    static func delete(_ assets: [PHAsset]) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        }
    }
}
