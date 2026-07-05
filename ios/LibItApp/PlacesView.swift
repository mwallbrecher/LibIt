import SwiftUI

/// Places tab: every saved place, deduped, ranked by how many posts reference it.
struct PlacesView: View {
    @EnvironmentObject var store: GalleryStore
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            Group {
                if store.rankedPlaces.isEmpty {
                    emptyState
                } else {
                    List(store.rankedPlaces) { place in
                        Button { open(place.tag) } label: { row(place) }
                            .buttonStyle(.plain)
                            .listRowBackground(Theme.bg)
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Theme.bg)
            .navigationTitle("Places")
        }
        .tint(Theme.accent)
    }

    private func row(_ p: AggregatedPlace) -> some View {
        HStack(spacing: 12) {
            thumb(p.tag)
            VStack(alignment: .leading, spacing: 3) {
                Text(p.tag.title).font(Theme.body(15, .semibold))
                    .foregroundStyle(Theme.ink).lineLimit(1)
                HStack(spacing: 6) {
                    if let r = p.tag.rating {
                        Label(String(format: "%.1f", r), systemImage: "star.fill")
                            .font(Theme.body(11)).foregroundStyle(.orange)
                    }
                    if let price = p.tag.priceLevel {
                        Text(price).font(Theme.body(11, .semibold)).foregroundStyle(Theme.inkSoft)
                    }
                    if let city = p.tag.city {
                        Text(city).font(Theme.body(11)).foregroundStyle(Theme.inkSoft).lineLimit(1)
                    }
                }
            }
            Spacer()
            VStack(spacing: 1) {
                Text("\(p.postCount)").font(Theme.brand(20, .semibold)).foregroundStyle(Theme.accent)
                Text(p.postCount == 1 ? "post" : "posts").font(Theme.body(10)).foregroundStyle(Theme.inkSoft)
            }
        }
        .padding(.vertical, 4)
    }

    private func thumb(_ tag: PlaceTag) -> some View {
        AsyncImage(url: tag.photoURL.flatMap(URL.init)) { phase in
            if case .success(let img) = phase { img.resizable().aspectRatio(contentMode: .fill) }
            else { Theme.accentSoft.overlay(Text(tag.icon)) }
        }
        .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text("📍").font(.system(size: 44))
            Text("No places yet").font(Theme.brand(22, .medium)).foregroundStyle(Theme.ink)
            Text("Save some reels and the places you collect will rank here.")
                .font(Theme.body(14)).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
    }

    private func open(_ tag: PlaceTag) {
        if let s = tag.mapsURI, let u = URL(string: s) { openURL(u); return }
        if let lat = tag.lat, let lng = tag.lng,
           let u = URL(string: "https://www.google.com/maps/search/?api=1&query=\(lat),\(lng)") {
            openURL(u)
        }
    }
}
