import SwiftUI
import UIKit

@main
struct ZhiBanGlassApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(state)
                .preferredColorScheme(.dark)
                .tint(Color(red: 0.45, green: 0.55, blue: 1.0))
        }
    }
}
