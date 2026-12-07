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

    // MARK: Voorvertoning

    /// Live voorvertoning van het verticale resultaat in de speler (lagere resolutie, zelfde look).
    static func previewComposition(for asset: AVAsset, format: CGSize) async -> AVVideoComposition? {
        let width: CGFloat = 720
        let size = CGSize(width: width, height: ((width * format.height / format.width) / 2).rounded() * 2)
        guard (try? await asset.loadTracks(withMediaType: .video).first) != nil else { return nil }
        let composition = AVMutableVideoComposition(asset: asset) { request in
            request.finish(with: Processor.composite(request.sourceImage, size: size), context: nil)
        }
        composition.renderSize = size
        return composition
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

        // Uitvoerresolutie volgt de bron: het beeld zelf wordt zo min mogelijk geschaald.
        // 1080p liggend -> 1920 breed kader (beeld 1:1), 4K -> 2160 breed.
        let natural = try await srcVideo.load(.naturalSize)
        let transform = try await srcVideo.load(.preferredTransform)
        let display = natural.applying(transform)
        let sourceWidth = abs(display.width)
        let outSize = outputSize(sourceWidth: sourceWidth, aspect: size.height / size.width, maxWidth: 2160)

        let fps = Double(try await srcVideo.load(.nominalFrameRate))
        let frameRate = fps > 1 ? fps : 30

        let videoComposition = AVMutableVideoComposition(asset: composition) { request in
            let output = Processor.composite(request.sourceImage, size: outSize)
            request.finish(with: output, context: nil)
        }
        videoComposition.renderSize = outSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(frameRate.rounded()))
        // SDR uitvoer (HDR-clips worden omgezet in plaats van flets).
        videoComposition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        videoComposition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        videoComposition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        do {
            return try await encode(asset: composition, videoComposition: videoComposition, size: outSize,
                                    frameRate: frameRate, audioPassthrough: true, progress: progress)
        } catch {
            // Audio 1:1 kopiëren lukt niet altijd; dan audio als AAC 256 kbps.
            return try await encode(asset: composition, videoComposition: videoComposition, size: outSize,
                                    frameRate: frameRate, audioPassthrough: false, progress: progress)
        }
    }

    static func outputSize(sourceWidth: CGFloat, aspect: CGFloat, maxWidth: CGFloat) -> CGSize {
        func even(_ v: CGFloat) -> CGFloat { max(2, (v / 2).rounded() * 2) }
        let width = even(min(max(sourceWidth, 1080), maxWidth))
        return CGSize(width: width, height: even(width * aspect))
    }

    /// Eigen encoder (HEVC, hoge bitrate) in plaats van een export-preset met automatische, te lage bitrate.
    private static func encode(
        asset: AVAsset,
        videoComposition: AVVideoComposition,
        size: CGSize,
        frameRate: Double,
        audioPassthrough: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let duration = try await asset.load(.duration)
        let reader = try AVAssetReader(asset: asset)

        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let videoOutput = AVAssetReaderVideoCompositionOutput(
            videoTracks: videoTracks,
            videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        )
        videoOutput.videoComposition = videoComposition
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw AppError("Kan video niet lezen") }
        reader.add(videoOutput)

        var audioOutput: AVAssetReaderTrackOutput?
        var audioFormat: CMFormatDescription?
        if let audioTrack = try await asset.loadTracks(withMediaType: .audio).first {
            audioFormat = try? await audioTrack.load(.formatDescriptions).first
            let settings: [String: Any]? = audioPassthrough ? nil : [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVNumberOfChannelsKey: 2,
                AVSampleRateKey: 48_000,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: settings)
            output.alwaysCopiesSampleData = false
            if reader.canAdd(output) {
                reader.add(output)
                audioOutput = output
            }
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true

        // ~0,3 bit per pixel: ruim boven wat de iPhone-camera zelf gebruikt.
        let bitrate = min(90_000_000, max(16_000_000, Int(size.width * size.height * frameRate * 0.3)))
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: frameRate,
                AVVideoMaxKeyFrameIntervalDurationKey: 1,
                AVVideoAllowFrameReorderingKey: true,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ])
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw AppError("Encoder niet beschikbaar") }
        writer.add(videoInput)

        var audioInput: AVAssetWriterInput?
        if audioOutput != nil {
            let input: AVAssetWriterInput
            if audioPassthrough {
                input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: audioFormat)
            } else {
                input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVNumberOfChannelsKey: 2,
                    AVSampleRateKey: 48_000,
                    AVEncoderBitRateKey: 256_000,
                ])
            }
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) {
                writer.add(input)
                audioInput = input
            }
        }

        guard reader.startReading() else { throw reader.error ?? AppError("Lezen mislukt") }
        guard writer.startWriting() else { throw writer.error ?? AppError("Schrijven mislukt") }
        writer.startSession(atSourceTime: .zero)

        let total = max(duration.seconds, 0.01)
        async let videoDone: Void = pump(videoOutput, into: videoInput, label: "video") { time in
            progress(min(0.99, time.seconds / total))
        }
        if let audioOutput, let audioInput {
            async let audioDone: Void = pump(audioOutput, into: audioInput, label: "audio", onSample: nil)
            _ = await (videoDone, audioDone)
        } else {
            await videoDone
        }

        if reader.status == .failed {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw reader.error ?? AppError("Lezen mislukt")
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            throw writer.error ?? AppError("Schrijven mislukt")
        }
        progress(1)
        return url
    }

    private static func pump(
        _ output: AVAssetReaderOutput,
        into input: AVAssetWriterInput,
        label: String,
        onSample: ((CMTime) -> Void)?
    ) async {
        let queue = DispatchQueue(label: "verticalizer.\(label)")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let state = PumpState()
            input.requestMediaDataWhenReady(on: queue) {
                guard !state.finished else { return }
                while input.isReadyForMoreMediaData {
                    guard let sample = output.copyNextSampleBuffer() else {
                        state.finished = true
                        input.markAsFinished()
                        continuation.resume()
                        return
                    }
                    if !input.append(sample) {
                        state.finished = true
                        input.markAsFinished()
                        continuation.resume()
                        return
                    }
                    onSample?(CMSampleBufferGetPresentationTimeStamp(sample))
                }
            }
        }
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
        // Bronresolutie behouden (tot 4096 breed) en het kleurbereik van de foto (iPhone = Display P3).
        let outSize = outputSize(sourceWidth: image.extent.width, aspect: size.height / size.width, maxWidth: 4096)
        let output = composite(image, size: outSize)
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let jpeg = ciContext.jpegRepresentation(
            of: output,
            colorSpace: colorSpace,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.97]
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

private final class PumpState {
    var finished = false
}
