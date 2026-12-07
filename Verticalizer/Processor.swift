import AVFoundation
import CoreImage
import Photos
import UIKit

enum Processor {
    /// Blur van de achtergrond (sigma) op 1080 breed — zelfde look als het PowerShell-script.
    static let blurSigma: CGFloat = 20
    static let ciContext = CIContext()

    // MARK: Het effect

    /// Origineel "contain" in het midden, zelfde beeld "cover" + blur erachter.
    static func composite(_ source: CIImage, size: CGSize) -> CIImage {
        let extent = source.extent
        let src = source.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let w = extent.width, h = extent.height
        let W = size.width, H = size.height
        let canvas = CGRect(x: 0, y: 0, width: W, height: H)

        let cover = max(W / w, H / h)
        let background = src
            .transformed(by: CGAffineTransform(scaleX: cover, y: cover))
            .transformed(by: CGAffineTransform(translationX: (W - w * cover) / 2, y: (H - h * cover) / 2))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: Double(blurSigma * W / 1080))
            .cropped(to: canvas)

        let fit = min(W / w, H / h)
        let scaled = src.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: fit,
            kCIInputAspectRatioKey: 1.0,
        ])
        let se = scaled.extent
        let foreground = scaled.transformed(by: CGAffineTransform(
            translationX: ((W - se.width) / 2 - se.minX).rounded(),
            y: ((H - se.height) / 2 - se.minY).rounded()
        ))

        return foreground.composited(over: background).cropped(to: canvas)
    }

    // MARK: Video

    static func exportVideo(
        asset: PHAsset,
        start: Double,
        end: Double,
        verticalize: Bool,
        size: CGSize,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let source = try await Library.avAsset(for: asset)
        let duration = try await source.load(.duration)

        let startTime = CMTime(seconds: max(0, start), preferredTimescale: 600)
        var endTime = CMTime(seconds: end, preferredTimescale: 600)
        if end <= start || endTime > duration { endTime = duration }
        let range = CMTimeRange(start: startTime, end: endTime)

        if verticalize {
            return try await exportVertical(source: source, range: range, size: size, progress: progress)
        }

        // Alleen trimmen: pass-through, geen kwaliteitsverlies, alle sporen blijven.
        do {
            return try await runExport(asset: source, preset: AVAssetExportPresetPassthrough, fileType: .mov,
                                       range: range, composition: nil, progress: progress)
        } catch {
            // Sommige assets (bv. slow-motion) kunnen niet pass-through; dan opnieuw encoderen.
            return try await runExport(asset: source, preset: AVAssetExportPresetHighestQuality, fileType: .mov,
                                       range: range, composition: nil, progress: progress)
        }
    }

    private static func exportVertical(
        source: AVAsset,
        range: CMTimeRange,
        size: CGSize,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        // Eigen compositie: 1 videospoor + 1 normaal stereo audiospoor.
        // Zo valt het spatial-audio ("apac") spoor van iPhones eruit.
        let composition = AVMutableComposition()
        guard let srcVideo = try await source.loadTracks(withMediaType: .video).first,
              let dstVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw AppError("Geen videospoor gevonden") }

        let videoRange = try await srcVideo.load(.timeRange)
        let clipRange = range.intersection(videoRange)
        try dstVideo.insertTimeRange(clipRange, of: srcVideo, at: .zero)
        dstVideo.preferredTransform = try await srcVideo.load(.preferredTransform)

        let audioTracks = try await source.loadTracks(withMediaType: .audio)
        if let srcAudio = await pickAudioTrack(audioTracks),
           let dstAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let audioRange = (try? await srcAudio.load(.timeRange)).map { range.intersection($0) } ?? clipRange
            try? dstAudio.insertTimeRange(audioRange, of: srcAudio, at: CMTimeSubtract(audioRange.start, clipRange.start))
        }

        let videoComposition = AVMutableVideoComposition(asset: composition) { request in
            let output = Processor.composite(request.sourceImage, size: size)
            request.finish(with: output, context: nil)
        }
        videoComposition.renderSize = size
        // SDR uitvoer (HDR-clips worden netjes omgezet in plaats van flets).
        videoComposition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        videoComposition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        videoComposition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        return try await runExport(asset: composition, preset: AVAssetExportPresetHighestQuality, fileType: .mp4,
                                   range: nil, composition: videoComposition, progress: progress)
    }

    private static func runExport(
        asset: AVAsset,
        preset: String,
        fileType: AVFileType,
        range: CMTimeRange?,
        composition: AVVideoComposition?,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw AppError("Export niet beschikbaar voor deze video")
        }
        let ext = fileType == .mp4 ? "mp4" : "mov"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
        session.outputURL = url
        session.outputFileType = fileType
        session.shouldOptimizeForNetworkUse = true
        if let range { session.timeRange = range }
        if let composition { session.videoComposition = composition }

        let poller = Task {
            while !Task.isCancelled {
                progress(Double(session.progress))
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        await session.export()
        poller.cancel()

        guard session.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            throw session.error ?? AppError("Export mislukt")
        }
        progress(1)
        return url
    }

    private static func pickAudioTrack(_ tracks: [AVAssetTrack]) async -> AVAssetTrack? {
        let apac = fourCC("apac")
        var fallback: AVAssetTrack?
        for track in tracks {
            guard let descriptions = try? await track.load(.formatDescriptions),
                  let description = descriptions.first else { continue }
            let subtype = CMFormatDescriptionGetMediaSubType(description)
            let channels = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee.mChannelsPerFrame ?? 0
            if subtype != apac && channels <= 2 { return track }
            if fallback == nil && subtype != apac { fallback = track }
        }
        return fallback
    }

    private static func fourCC(_ string: String) -> FourCharCode {
        string.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }

    // MARK: Foto

    static func renderPhoto(asset: PHAsset, size: CGSize) async throws -> URL {
        let data = try await Library.imageData(for: asset)
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            throw AppError("Kon foto niet lezen")
        }
        let output = composite(image, size: size)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let jpeg = ciContext.jpegRepresentation(
            of: output,
            colorSpace: colorSpace,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95]
        ) else {
            throw AppError("Kon foto niet opslaan")
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("jpg")
        try jpeg.write(to: url)
        return url
    }
}
