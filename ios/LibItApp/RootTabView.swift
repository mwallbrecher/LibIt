import SwiftUI

/// Bottom tab bar. One shared GalleryStore feeds all three tabs (gallery, places, map).
struct RootTabView: View {
    @StateObject private var store = GalleryStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView {
            GalleryView()
                .tabItem { Label("Gallery", systemImage: "square.grid.2x2.fill") }
            PlacesView()
                .tabItem { Label("Places", systemImage: "mappin.and.ellipse") }
            NearbyMapView()
                .tabItem { Label("Map", systemImage: "map.fill") }
        }
        .environmentObject(store)
        .tint(Theme.accent)
        .task { await store.load() }
        // Foreground refresh lives here (always active) so it fires regardless of tab —
        // this is what clears a "Saving…" card the moment the worker finishes.
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.load() } }
        }
    }
}
