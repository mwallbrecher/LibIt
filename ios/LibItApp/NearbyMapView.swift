import SwiftUI
import MapKit

/// A category filter bucket (groups per-spot emojis into a named filter).
struct MapCategory: Identifiable, Hashable {
    let label: String
    let emoji: String
    let match: Set<String>
    var id: String { label }
}

private let mapCategories: [MapCategory] = [
    .init(label: "Food",     emoji: "🍽️", match: ["🍽️", "🍕", "🍜", "🌮", "🥐", "🍦", "🥘"]),
    .init(label: "Drinks",   emoji: "🍸", match: ["🍸", "🍺", "🍹", "🪩"]),
    .init(label: "Cafes",    emoji: "☕", match: ["☕"]),
    .init(label: "Views",    emoji: "🌇", match: ["🌇", "🌉", "🏙️", "🌊"]),
    .init(label: "Outdoors", emoji: "🌳", match: ["🌳", "🏖️", "🥾", "⛰️", "🏊"]),
    .init(label: "Culture",  emoji: "🎨", match: ["🎨", "🏛️", "🎭", "🎶", "🕌", "📚"]),
    .init(label: "More",     emoji: "✨", match: ["🎡", "🚡", "🛍️", "🏨", "✈️", "🎟️", "✨"]),
]

/// Map tab (MapKit — free, no API key): saved places pinned + a photo strip of the nearest,
/// with a search bar, recenter button, and category filter above the strip.
struct NearbyMapView: View {
    @EnvironmentObject var store: GalleryStore
    @StateObject private var loc = LocationManager()
    @Environment(\.openURL) private var openURL
    @State private var camera: MapCameraPosition = .automatic
    @State private var category: MapCategory?
    @State private var query = ""

    private var places: [AggregatedPlace] {
        var base = store.rankedPlaces.filter { $0.tag.hasCoords }
        if let c = category { base = base.filter { c.match.contains($0.tag.icon) } }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            base = base.filter {
                $0.tag.title.lowercased().contains(q) || ($0.tag.city?.lowercased().contains(q) ?? false)
            }
        }
        return base
    }
    private var nearby: [AggregatedPlace] {
        guard let here = loc.location else { return places }
        return places.sorted { distance($0, here) < distance($1, here) }
    }
    private var availableCategories: [MapCategory] {
        let all = store.rankedPlaces.filter { $0.tag.hasCoords }
        return mapCategories.filter { c in all.contains { c.match.contains($0.tag.icon) } }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .top) {
                Map(position: $camera) {
                    UserAnnotation()
                    ForEach(places) { p in
                        Annotation(p.tag.title,
                                   coordinate: .init(latitude: p.tag.lat!, longitude: p.tag.lng!)) {
                            MapPin(emoji: p.tag.icon)
                        }
                    }
                }
                .ignoresSafeArea(edges: .top)

                // top: search + filter, then recenter below on the right
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        searchField
                        filterMenu
                    }
                    HStack { Spacer(); recenterButton }
                }
                .padding(.horizontal, 12).padding(.top, 6)

                // bottom: blurred photo strip, lifted off the tab bar
                VStack(spacing: 0) {
                    Spacer()
                    if !nearby.isEmpty {
                        strip
                            .padding(.top, 10).padding(.bottom, 8)
                            .background {
                                // Blur extends all the way to the screen bottom (under the tab bar).
                                Rectangle().fill(.ultraThinMaterial).ignoresSafeArea(edges: .bottom)
                            }
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(Theme.accent)
        .onAppear { loc.request() }
    }

    // MARK: controls

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(Theme.inkSoft)
            TextField("Search places…", text: $query)
                .font(Theme.body(14)).autocorrectionDisabled().submitLabel(.search)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.inkSoft)
                }
            }
        }
        .padding(.horizontal, 14).frame(height: 44).frame(maxWidth: .infinity)
        .background(.white, in: Capsule()).shadow(color: .black.opacity(0.12), radius: 3, y: 1)
    }

    private var filterMenu: some View {
        Menu {
            Button { category = nil } label: { Label("All places", systemImage: "square.grid.2x2") }
            ForEach(availableCategories) { c in
                Button { category = c } label: { Text("\(c.emoji)  \(c.label)") }
            }
        } label: {
            HStack(spacing: 5) {
                Text(category?.emoji ?? "✨")
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.inkSoft)
            }
            .frame(height: 44).padding(.horizontal, 14)
            .background(.white, in: Capsule()).shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        }
    }

    private var recenterButton: some View {
        Button { recenter() } label: {
            Image(systemName: "location.fill")
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.accent)
                .frame(width: 44, height: 44)
                .background(.white, in: Circle()).shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        }
    }

    // MARK: photo strip

    private var strip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(nearby.prefix(20)) { p in
                    Button { openInMaps(p.tag) } label: { card(p) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
        }
    }

    private func card(_ p: AggregatedPlace) -> some View {
        VStack(spacing: 0) {
            AsyncImage(url: p.tag.photoURL.flatMap(URL.init)) { phase in
                if case .success(let img) = phase { img.resizable().aspectRatio(contentMode: .fill) }
                else { Theme.accentSoft.overlay(Text(p.tag.icon).font(.largeTitle)) }
            }
            .frame(width: 150, height: 112).clipped()

            VStack(alignment: .leading, spacing: 2) {
                Text(p.tag.title).font(Theme.body(12, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                HStack {
                    Text(subtitle(p)).font(Theme.body(11)).foregroundStyle(Theme.inkSoft).lineLimit(1)
                    Spacer()
                    Text(p.tag.icon).font(.system(size: 14))
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .frame(width: 150, height: 48, alignment: .leading)
            .background(Color.white)
        }
        .frame(width: 150, height: 160)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
    }

    private func subtitle(_ p: AggregatedPlace) -> String {
        if let here = loc.location { return distanceLabel(p, here) }
        if let r = p.tag.rating { return "★ \(String(format: "%.1f", r))" }
        return p.tag.city ?? ""
    }

    // MARK: actions

    private func openInMaps(_ tag: PlaceTag) {
        if let s = tag.mapsURI, let u = URL(string: s) { openURL(u); return }
        guard let lat = tag.lat, let lng = tag.lng else { return }
        if let u = URL(string: "https://www.google.com/maps/search/?api=1&query=\(lat),\(lng)") {
            openURL(u)
        }
    }

    private func recenter() {
        if let here = loc.location {
            withAnimation {
                camera = .region(MKCoordinateRegion(
                    center: here.coordinate, span: .init(latitudeDelta: 0.05, longitudeDelta: 0.05)))
            }
        } else { loc.request() }
    }

    private func distance(_ p: AggregatedPlace, _ here: CLLocation) -> CLLocationDistance {
        CLLocation(latitude: p.tag.lat!, longitude: p.tag.lng!).distance(from: here)
    }
    private func distanceLabel(_ p: AggregatedPlace, _ here: CLLocation) -> String {
        let m = distance(p, here)
        return m < 1000 ? "\(Int(m)) m away" : String(format: "%.1f km away", m / 1000)
    }
}
