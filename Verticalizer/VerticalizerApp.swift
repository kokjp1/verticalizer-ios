import SwiftUI

@main
struct VerticalizerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(.brand)
        }
    }
}

extension Color {
    static let brand = Color(red: 1.0, green: 0.31, blue: 0.18)
}
