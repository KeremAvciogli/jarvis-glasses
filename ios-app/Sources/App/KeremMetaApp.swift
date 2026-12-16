import SwiftUI

@main
struct KeremMetaApp: App {
    @StateObject private var coordinator = JarvisCoordinator()

    var body: some Scene {
        WindowGroup {
            // Her alt nesne ayrı enjekte edilir: bir görünüm yalnızca gerçekten okuduğu nesne
            // değişince yeniden çizilir (koordinatöre objectWillChange aktarımı yok -> kasma yok).
            MainTabView()
                .environmentObject(coordinator)
                .environmentObject(coordinator.bleManager)
                .environmentObject(coordinator.speechManager)
                .environmentObject(coordinator.settings)
                .preferredColorScheme(.dark)
        }
    }
}
