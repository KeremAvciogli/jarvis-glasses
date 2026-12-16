import SwiftUI

@main
struct KeremMetaApp: App {
    @StateObject private var coordinator = JarvisCoordinator()

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .environmentObject(coordinator)
                .preferredColorScheme(.dark)
        }
    }
}
