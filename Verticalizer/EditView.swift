import SwiftUI
import AVKit

struct EditView: View {
    @ObservedObject var item: QueueItem
    @Environment(\.dismiss) private var dismiss

    @State private var player: AVPlayer?
    @State private var timeObserver: Any?
    @State private var frames: [UIImage] = []
    @State private var preview: UIImage?
    @State private var currentTime: Double = 0
    @State private var loadProgress: Double?
    @State private var loadError: String?
    @State private var previewComposition: AVVideoComposition?
    @AppStorage("format") private var formatRaw = OutputFormat.story.rawValue

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                if item.isVideo {
                    ZStack {
                        VideoPlayer(player: player)
                        if player == nil {
                            VStack(spacing: 10) {
                                if let loadError {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.title)
                                        .foregroundStyle(.red)
                                    Text(loadError)
                                        .font(.footnote)
                                        .multilineTextAlignment(.center)
                                        .foregroundStyle(.secondary)
                                } else if let loadProgress, loadProgress < 1 {
                                    ProgressView(value: loadProgress)
                                        .tint(.brand)
                                        .frame(width: 160)
                                    Text("Downloaden uit iCloud… \(Int(loadProgress * 100))%")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                } else {
                                    ProgressView()
                                    Text("Video laden…")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding()
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 420)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 16))

                    RangeTrimmer(
                        start: $item.trimStart,
                        end: $item.trimEnd,
                        duration: item.duration,
                        frames: frames,
                        playhead: currentTime,
                        onScrub: { seek(to: $0) },
                        onEnd: { playFromStart() },
                        onPlayheadScrub: { seek(to: $0) },
                        onPlayheadEnd: { player?.play() }
                    )
                    .frame(height: 64)

                    HStack {
                        Text(formatTime(item.trimStart))
                        Spacer()
                        Text(formatTime(item.trimEnd - item.trimStart))
                            .foregroundStyle(.primary)
                            .bold()
                        Spacer()
                        Text(formatTime(item.trimEnd))
                    }
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                } else {
                    ZStack {
                        Color.white.opacity(0.06)
                        if let preview {
                            Image(uiImage: preview)
                                .resizable()
                                .scaledToFit()
                        } else {
                            ProgressView()
                        }
                    }
                    .frame(height: 420)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Verticaal maken met blur", isOn: $item.verticalize)
                    if !item.isLandscape {
                        Text("Dit item is al staand; zonder verticaal maken blijft het beeld hetzelfde.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding()
            .navigationTitle(item.isVideo ? "Trimmen" : "Foto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") {
                        item.resetEdits()
                        seek(to: 0)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Klaar") { dismiss() }
                        .bold()
                }
            }
            .task { await load() }
            .onChange(of: item.verticalize) { _, on in
                player?.currentItem?.videoComposition = on ? previewComposition : nil
            }
            .onDisappear(perform: teardown)
        }
        .preferredColorScheme(.dark)
    }

    // MARK: Laden

    private func load() async {
        if item.isVideo {
            let asset: AVAsset
            do {
                asset = try await Library.avAsset(for: item.asset) { value in
                    Task { @MainActor in loadProgress = value }
                }
            } catch {
                loadError = "Kon video niet laden: \(error.localizedDescription)"
                return
            }
            try? AVAudioSession.sharedInstance().setActive(true)
            let format = OutputFormat(rawValue: formatRaw) ?? .story
            previewComposition = await Processor.previewComposition(for: asset, format: format.size)
            let playerItem = AVPlayerItem(asset: asset)
            if item.verticalize { playerItem.videoComposition = previewComposition }
            let newPlayer = AVPlayer(playerItem: playerItem)
            let loopItem = item
            timeObserver = newPlayer.addPeriodicTimeObserver(
                forInterval: CMTime(value: 1, timescale: 30),
                queue: .main
            ) { time in
                MainActor.assumeIsolated {
                    guard newPlayer.rate > 0 else { return }
                    currentTime = time.seconds
                    if time.seconds >= loopItem.trimEnd - 0.03 {
                        newPlayer.seek(to: CMTime(seconds: loopItem.trimStart, preferredTimescale: 600),
                                       toleranceBefore: .zero, toleranceAfter: .zero)
                    }
                }
            }
            player = newPlayer
            seek(to: item.trimStart)
            newPlayer.play()
            frames = await filmstrip(for: asset, count: 10)
        } else {
            preview = await Library.image(for: item.asset, maxSide: 1400)
        }
    }

    private func filmstrip(for asset: AVAsset, count: Int) async -> [UIImage] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        let duration = item.duration
        let times = (0..<count).map { i in
            CMTime(seconds: duration * (Double(i) + 0.5) / Double(count), preferredTimescale: 600)
        }
        var images: [UIImage] = []
        for await result in generator.images(for: times) {
            if let cgImage = try? result.image {
                images.append(UIImage(cgImage: cgImage))
            }
        }
        return images
    }

    // MARK: Afspelen

    private func seek(to seconds: Double) {
        currentTime = seconds
        guard let player else { return }
        player.pause()
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func playFromStart() {
        currentTime = item.trimStart
        guard let player else { return }
        player.seek(to: CMTime(seconds: item.trimStart, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            player.play()
        }
    }

    private func teardown() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
    }
}

// MARK: - Trim-schuif

struct RangeTrimmer: View {
    @Binding var start: Double
    @Binding var end: Double
    let duration: Double
    let frames: [UIImage]
    let playhead: Double
    var onScrub: (Double) -> Void
    var onEnd: () -> Void
    var onPlayheadScrub: (Double) -> Void
    var onPlayheadEnd: () -> Void

    private let handleWidth: CGFloat = 18
    private let minLength: Double = 0.3

    var body: some View {
        GeometryReader { geo in
            let trackWidth = max(1, geo.size.width - handleWidth * 2)
            let safeDuration = max(duration, 0.01)
            let x0 = CGFloat(start / safeDuration) * trackWidth
            let x1 = CGFloat(end / safeDuration) * trackWidth
            let height = geo.size.height

            ZStack(alignment: .leading) {
                // Filmstrip
                HStack(spacing: 0) {
                    ForEach(frames.indices, id: \.self) { i in
                        Image(uiImage: frames[i])
                            .resizable()
                            .scaledToFill()
                            .frame(width: trackWidth / CGFloat(max(frames.count, 1)), height: height - 8)
                            .clipped()
                    }
                }
                .frame(width: trackWidth, height: height - 8, alignment: .leading)
                .background(Color.white.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
                .offset(x: handleWidth)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("trimmer"))
                        .onChanged { g in
                            let t = Double((g.location.x - handleWidth) / trackWidth) * duration
                            onPlayheadScrub(min(max(t, start), end))
                        }
                        .onEnded { _ in onPlayheadEnd() }
                )

                // Gedimd buiten de selectie
                Color.black.opacity(0.65)
                    .frame(width: max(0, x0), height: height - 8)
                    .offset(x: handleWidth)
                    .allowsHitTesting(false)
                Color.black.opacity(0.65)
                    .frame(width: max(0, trackWidth - x1), height: height - 8)
                    .offset(x: handleWidth + x1)
                    .allowsHitTesting(false)

                // Playhead
                let px = CGFloat(min(max(playhead, 0), duration) / safeDuration) * trackWidth
                Capsule()
                    .fill(Color.white)
                    .frame(width: 3, height: height + 6)
                    .shadow(color: .black.opacity(0.5), radius: 2)
                    .offset(x: handleWidth + px - 1.5)
                    .allowsHitTesting(false)

                // Selectiekader
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.brand, lineWidth: 3)
                    .frame(width: max(handleWidth * 2, x1 - x0 + handleWidth * 2), height: height)
                    .offset(x: x0)
                    .allowsHitTesting(false)

                handle(systemName: "chevron.compact.left", height: height)
                    .offset(x: x0)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("trimmer"))
                            .onChanged { g in
                                let t = Double((g.location.x - handleWidth / 2) / trackWidth) * duration
                                start = min(max(0, t), end - minLength)
                                onScrub(start)
                            }
                            .onEnded { _ in onEnd() }
                    )

                handle(systemName: "chevron.compact.right", height: height)
                    .offset(x: handleWidth + x1)
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("trimmer"))
                            .onChanged { g in
                                let t = Double((g.location.x - handleWidth * 1.5) / trackWidth) * duration
                                end = max(min(duration, t), start + minLength)
                                onScrub(end)
                            }
                            .onEnded { _ in onEnd() }
                    )
            }
            .frame(width: geo.size.width, height: height, alignment: .leading)
            .coordinateSpace(name: "trimmer")
        }
    }

    private func handle(systemName: String, height: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.brand)
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: handleWidth, height: height)
        .contentShape(Rectangle().inset(by: -12))
    }
}
