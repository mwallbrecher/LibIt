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
    @State private var selectedPlace: AggregatedPlace?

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
                            Button { selectPlace(p) } label: {
                                MapPin(emoji: p.tag.icon)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .ignoresSafeArea(edges: .top)
                .onTapGesture { resetPanelToGallery() }

                // top: search + filter, then recenter below on the right
                VStack(spacing: 10) {
                    HStack(spacing: 8) {
                        searchField
                        filterMenu
                    }
                    HStack { Spacer(); recenterButton }
                }
                .padding(.horizontal, 12).padding(.top, 6)

                VStack(spacing: 0) {
                    Spacer()
                    slidingPanel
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

    // MARK: sliding panel

    private var slidingPanel: some View {
        VStack(spacing: 0) {
            panelHandle

            Group {
                if let selectedPlace {
                    placeDetail(selectedPlace)
                } else {
                    galleryPanel
                }
            }
            .padding(.top, 10)
            .padding(.bottom, 18)
        }
        .frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
        .background(panelBackground)
        .ignoresSafeArea(edges: .bottom)
    }

    private var panelHandle: some View {
        Capsule()
            .fill(Theme.inkSoft.opacity(0.42))
            .frame(width: 46, height: 5)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity)
    }

    private var panelBackground: some View {
        UnevenRoundedRectangle(
            cornerRadii: .init(topLeading: 24, bottomLeading: 0, bottomTrailing: 0, topTrailing: 24),
            style: .continuous
        )
        .fill(Color.white)
        .shadow(color: .black.opacity(0.16), radius: 14, y: -2)
        .ignoresSafeArea(edges: .bottom)
    }

    private var galleryPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Nearby places")
                    .font(Theme.brand(24, .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Text(nearby.count == 1 ? "1 place" : "\(nearby.count) places")
                    .font(Theme.body(12, .semibold))
                    .foregroundStyle(Theme.inkSoft)
            }
            .padding(.horizontal, 14)

            if nearby.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "mappin.slash")
                    Text("No mapped places yet")
                        .font(Theme.body(14, .semibold))
                    Spacer()
                }
                .foregroundStyle(Theme.inkSoft)
                .padding(.horizontal, 14)
                .frame(height: 160)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(nearby.prefix(20)) { p in
                            Button { selectPlace(p) } label: { galleryCard(p) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .scrollClipDisabled()
            }
        }
    }

    private func galleryCard(_ p: AggregatedPlace) -> some View {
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

    private func placeDetail(_ p: AggregatedPlace) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                AsyncImage(url: p.tag.photoURL.flatMap(URL.init)) { phase in
                    if case .success(let img) = phase {
                        img.resizable().aspectRatio(contentMode: .fill)
                    } else {
                        Theme.accentSoft.overlay(Text(p.tag.icon).font(.system(size: 30)))
                    }
                }
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    Text(p.tag.title)
                        .font(Theme.brand(24, .semibold))
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                    Text(detailSubtitle(p))
                        .font(Theme.body(13))
                        .foregroundStyle(Theme.inkSoft)
                        .lineLimit(2)
                }

                Spacer()
            }
            .padding(.horizontal, 14)

            HStack(spacing: 10) {
                if let rating = p.tag.rating {
                    infoPill("★ \(String(format: "%.1f", rating))")
                }
                if let price = p.tag.priceLevel {
                    infoPill(price)
                }
                infoPill(p.postCount == 1 ? "1 post" : "\(p.postCount) posts")
                Button { openInMaps(p.tag) } label: {
                    Label("Open in Maps", systemImage: "map.fill")
                        .font(Theme.body(12, .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .frame(height: 30)
                        .foregroundStyle(.white)
                        .background(Theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
        }
    }

    private func infoPill(_ text: String) -> some View {
        Text(text)
            .font(Theme.body(12, .semibold))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 11)
            .frame(height: 30)
            .background(Theme.surface, in: Capsule())
    }

    private func subtitle(_ p: AggregatedPlace) -> String {
        if let here = loc.location { return distanceLabel(p, here) }
        if let r = p.tag.rating { return "★ \(String(format: "%.1f", r))" }
        return p.tag.city ?? ""
    }

    private func detailSubtitle(_ p: AggregatedPlace) -> String {
        var parts: [String] = []
        if let here = loc.location { parts.append(distanceLabel(p, here)) }
        if let city = p.tag.city { parts.append(city) }
        if let price = p.tag.priceLevel { parts.append(price) }
        return parts.isEmpty ? "Saved place" : parts.joined(separator: " · ")
    }

    // MARK: actions

    private func selectPlace(_ place: AggregatedPlace) {
        withAnimation(.snappy(duration: 0.18)) {
            selectedPlace = place
        }
    }

    private func resetPanelToGallery() {
        guard selectedPlace != nil else { return }
        withAnimation(.snappy(duration: 0.18)) {
            selectedPlace = nil
        }
    }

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
