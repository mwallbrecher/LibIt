import SwiftUI

@main
struct LibItApp: App {
    @StateObject private var supa = SupabaseManager.shared

    init() {
        // Big shared disk cache so AsyncImage (URLSession.shared) reuses downloaded photos
        // across gallery scrolls, tab switches, and app launches — instead of re-fetching
        // every image each time. This is the main "loads faster" lever.
        URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 400 << 20) // 64MB / 400MB

        // One-time purge: older builds let this cache poison API responses (stale
        // "Saving…"), and poisoned entries persist on DISK across app updates. Clear once.
        let purgeKey = "cache_purged_v1"
        if !UserDefaults.standard.bool(forKey: purgeKey) {
            URLCache.shared.removeAllCachedResponses()
            UserDefaults.standard.set(true, forKey: purgeKey)
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if supa.isSignedIn {
                    RootTabView()
                } else {
                    SignInView()
                }
            }
            .environmentObject(supa)
            // The brand palette is white-first with fixed ink colors (Theme.swift), so we
            // pin light appearance — otherwise system dark mode paints black behind them
            // (e.g. the Places list). A real dark palette can come later.
            .preferredColorScheme(.light)
        }
    }
}
