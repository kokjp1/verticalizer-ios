import SwiftUI
import AVFoundation

@main
struct VerticalizerApp: App {
    @StateObject private var model = AppModel()

    init() {
        // Videovoorvertoning met geluid, ook als de telefoon op stil staat (zoals Foto's).
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

