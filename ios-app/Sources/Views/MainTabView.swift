import SwiftUI

struct MainTabView: View {
    @EnvironmentObject private var coordinator: JarvisCoordinator

    var body: some View {
        TabView {
            DashboardView()
                .tabItem {
                    Label("Ana Ekran", systemImage: "eyeglasses")
                }

            GalleryView()
                .tabItem {
                    Label("Galeri", systemImage: "photo.on.rectangle.angled")
                }

            SettingsView()
                .tabItem {
                    Label("Ayarlar", systemImage: "gearshape.fill")
                }
        }
        .tint(Color(red: 0.22, green: 0.71, blue: 0.96))
    }
}
