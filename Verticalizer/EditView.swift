import SwiftUI
import AVFoundation
import CoreImage

struct EditView: View {
    @ObservedObject var item: QueueItem
    @Environment(\.dismiss) private var dismiss

    @State private var player: AVPlayer?
    @State private var timeObserver: Any?
    @State private var frames: [UIImage] = []
    @State private var currentTime: Double = 0
    @State private var isPlaying = false
    @State private var loadProgress: Double?
    @State private var loadError: String?
    @State private var previewComposition: AVVideoComposition?
    @State private var photo: UIImage?
    @State private var photoVertical: UIImage?
    @AppStorage("format") private var formatRaw = OutputFormat.story.rawValue

    private var format: OutputFormat { OutputFormat(rawValue: formatRaw) ?? .story }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            VStack(spacing: 16) {
                topBar
                stage
                    .frame(maxHeight: .infinity)
                if item.isVideo {
                    transport
                    RangeTrimmer(
                        start: $item.trimStart,
                        end: $item.trimEnd,
                        duration: item.duration,
                        frames: frames,
                        playhead: currentTime,
                        onScrub: { seek(to: $0) },
                        onEnd: { playFromStart() },
                        onPlayheadScrub: { seek(to: $0) },
                        onPlayheadEnd: { play() }
                    )
                    .frame(height: 60)
                }
                verticalToggle
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .preferredColorScheme(.dark)
        .task { await load() }
        .onChange(of: item.verticalize) { _, on in
            player?.currentItem?.videoComposition = on ? previewComposition : nil
        }
        .onDisappear(perform: teardown)
    }

    // MARK: Onderdelen

    private var topBar: some View {
        HStack {
            Button {
                item.resetEdits()
                seek(to: 0)
            } label: {
                Pill(text: "Reset")
            }
            .buttonStyle(.plain)
            Spacer()
            Text(item.isVideo ? "Trimmen" : "Foto")
                .font(.system(size: 17, weight: .semibold))
            Spacer()
            Button { dismiss() } label: {
                Pill(text: "Klaar", filled: true)
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 6)
    }

    private var stage: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Theme.surface)
            if item.isVideo {
                PlayerView(player: player)
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .onTapGesture { togglePlay() }
                if player == nil {
                    loadingOverlay
                }
            } else if let image = item.verticalize ? (photoVertical ?? photo) : photo {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(12)
            } else {
                ProgressView().tint(Theme.accent)
            }
        }
    }

    private var loadingOverlay: some View {
        VStack(spacing: 12) {
            if let loadError {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2)
                    .foregroundStyle(Theme.danger)
                Text(loadError)
                    .font(.system(size: 13))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.muted)
            } else if let loadProgress, loadProgress < 1 {
                ProgressView(value: loadProgress)
                    .tint(Theme.accent)
                    .frame(width: 160)
                Text("Downloaden uit iCloud… \(Int(loadProgress * 100))%")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.muted)
            } else {
                ProgressView().tint(Theme.accent)
                Text("Video laden…")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.muted)
            }
        }
        .padding(24)
    }

    private var transport: some View {
        HStack {
            Text(formatTime(max(0, currentTime - item.trimStart)))
                .foregroundStyle(Theme.text)
            Text("/ \(formatTime(item.trimEnd - item.trimStart))")
                .foregroundStyle(Theme.muted)
            Spacer()
            Button { togglePlay() } label: {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.onAccent)
                    .frame(width: 52, height: 52)
                    .background(Theme.accent, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(player == nil)
            Spacer()
            Text("\(formatTime(item.trimStart, short: true)) – \(formatTime(item.trimEnd, short: true))")
                .foregroundStyle(Theme.muted)
        }
        .font(.system(size: 14, weight: .semibold).monospacedDigit())
    }

    private var verticalToggle: some View {
        Card(padding: 14) {
            Toggle(isOn: $item.verticalize) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Verticaal met blur")
                        .font(.system(size: 16, weight: .semibold))
                    Text(item.isLandscape ? "Live voorbeeld · \(format.ratio)" : "Al staand, blijft ongewijzigd")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.muted)
                }
            }
            .tint(Theme.accent)
        }
    }

    // MARK: Laden

    private func load() async {
        if item.isVideo {
            await loadVideo()
        } else {
            await loadPhoto()
        }
    }

    private func loadVideo() async {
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
        play()
        frames = await filmstrip(for: asset, count: 10)
    }

    private func loadPhoto() async {
        guard let image = await Library.image(for: item.asset, maxSide: 1600) else { return }
        photo = image
        guard item.isLandscape, let ci = CIImage(image: image) else { return }
        let width: CGFloat = 900
        let size = CGSize(width: width, height: (width * format.size.height / format.size.width).rounded())
        let output = Processor.composite(ci, size: size)
        if let cg = Processor.ciContext.createCGImage(output, from: CGRect(origin: .zero, size: size)) {
            photoVertical = UIImage(cgImage: cg)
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

    private func play() {
        guard let player else { return }
        if currentTime >= item.trimEnd - 0.05 || currentTime < item.trimStart {
            playFromStart()
            return
        }
        player.play()
        isPlaying = true
    }

    private func togglePlay() {
        guard let player else { return }
        if player.rate > 0 {
            player.pause()
            isPlaying = false
        } else {
            play()
        }
    }

    private func seek(to seconds: Double) {
        currentTime = seconds
        isPlaying = false
        guard let player else { return }
        player.pause()
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func playFromStart() {
        currentTime = item.trimStart
        guard let player else { return }
        isPlaying = true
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

// MARK: - Speler zonder systeemknoppen

struct PlayerView: UIViewRepresentable {
    let player: AVPlayer?

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.backgroundColor = .clear
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

final class PlayerUIView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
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
            let stripHeight = height - 8
            let px = CGFloat(min(max(playhead, 0), duration) / safeDuration) * trackWidth

            ZStack(alignment: .leading) {
                // Filmstrip
                HStack(spacing: 0) {
                    ForEach(frames.indices, id: \.self) { i in
                        Image(uiImage: frames[i])
                            .resizable()
                            .scaledToFill()
                            .frame(width: trackWidth / CGFloat(max(frames.count, 1)), height: stripHeight)
                            .clipped()
                    }
                }
                .frame(width: trackWidth, height: stripHeight, alignment: .leading)
                .background(Theme.surface2)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                Theme.bg.opacity(0.72)
                    .frame(width: max(0, x0), height: stripHeight)
                    .offset(x: handleWidth)
                    .allowsHitTesting(false)
                Theme.bg.opacity(0.72)
                    .frame(width: max(0, trackWidth - x1), height: stripHeight)
                    .offset(x: handleWidth + x1)
                    .allowsHitTesting(false)

                // Selectiekader
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.accent, lineWidth: 3)
                    .frame(width: max(handleWidth * 2, x1 - x0 + handleWidth * 2), height: height)
                    .offset(x: x0)
                    .allowsHitTesting(false)

                // Playhead
                Capsule()
                    .fill(Color.white)
                    .frame(width: 3, height: height + 8)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .offset(x: handleWidth + px - 1.5)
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
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.accent)
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(Theme.onAccent)
        }
        .frame(width: handleWidth, height: height)
        .contentShape(Rectangle().inset(by: -12))
    }
}
