import SwiftUI
import MapKit

/// Post detail: the reel thumbnail (tap → open in Instagram), the caption, place tags, a
/// map of all spots, and a horizontal row of place cards (tap → open in Google Maps).
struct PostDetailView: View {
    let initialPost: GalleryPost
    @ObservedObject var store: GalleryStore
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var fixTarget: PlaceTag?
    @State private var logFor: LogTarget?
    @State private var showCaption = false

    // Re-derive from the store so fixes/removes reflect live without popping.
    private var post: GalleryPost { store.posts.first { $0.id == initialPost.id } ?? initialPost }
    private var locatedTags: [PlaceTag] { post.tags.filter(\.hasCoords) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                controlsRow                     // "X spots"  ·  Watch reel  (above the places)
                if !locatedTags.isEmpty {
                    placesStrip
                } else if post.thumbnailURL != nil {
                    thumbnailFallback           // no resolved places → show the cover
                }
                captionSection                  // collapsed "Show caption"
                if !locatedTags.isEmpty { map }  // map at the bottom
            }
            .padding(16)
        }
        .background(Theme.bg)
        .navigationTitle(post.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.enrichPostIfNeeded(initialPost) }   // fallback runs only here
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { logFor = LogTarget(shortcode: initialPost.id) } label: {
                    Image(systemName: "info.circle")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) { confirmDelete = true } label: {
                    Image(systemName: "trash")
                }
            }
        }
        .sheet(item: $logFor) { ProcessingLogView(shortcode: $0.shortcode) }
        .confirmationDialog("Remove from your gallery?", isPresented: $confirmDelete,
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) {
                Task { await store.delete(post.id); dismiss() }
            }
        } message: {
            Text("Removes it from your gallery only — the saved data stays cached for others.")
        }
        .sheet(item: $fixTarget) { tag in
            PlaceSearchSheet(title: "Fix location", initialQuery: tag.title) { c in
                try? await APIClient.fixEntry(entryId: tag.id, placeId: c.place_id)
                await store.load()   // refresh the corrected place into the view
            }
        }
    }

    @ViewBuilder
    private func spotMenu(_ tag: PlaceTag) -> some View {
        Button { fixTarget = tag } label: { Label("Fix location", systemImage: "mappin.circle") }
        Button(role: .destructive) { Task { await store.hideEntry(tag.id) } } label: {
            Label("Remove spot", systemImage: "trash")
        }
    }

    // MARK: top visual (places or cover) + controls

    private var thumbnailFallback: some View {
        Button { if let u = post.reelURL { openURL(u) } } label: {
            AsyncImage(url: post.thumbnailURL.flatMap(URL.init)) { phase in
                if case .success(let img) = phase { img.resizable().aspectRatio(contentMode: .fill) }
                else { Rectangle().fill(Theme.surface) }
            }
            .frame(height: 200).frame(maxWidth: .infinity).clipped()
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var controlsRow: some View {
        HStack(spacing: 12) {
            Text(post.tags.count == 1 ? "1 spot" : "\(post.tags.count) spots")
                .font(Theme.brand(20, .medium)).foregroundStyle(Theme.ink)
            Spacer()
            if post.reelURL != nil {
                Button { if let u = post.reelURL { openURL(u) } } label: {
                    Label("Watch reel", systemImage: "play.fill")
                        .font(Theme.body(13, .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: caption (collapsed)

    @ViewBuilder private var captionSection: some View {
        if let caption = post.caption, !caption.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Button { withAnimation(.snappy) { showCaption.toggle() } } label: {
                    Label(showCaption ? "Hide caption" : "Show caption",
                          systemImage: showCaption ? "chevron.up" : "chevron.down")
                        .font(Theme.body(13, .semibold)).foregroundStyle(Theme.accent)
                }
                if showCaption {
                    Text(cleaned(caption)).font(Theme.body(14)).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: map

    private var map: some View {
        Map {
            ForEach(locatedTags) { tag in
                Annotation(tag.title, coordinate: .init(latitude: tag.lat!, longitude: tag.lng!)) {
                    MapPin(emoji: tag.icon)
                }
            }
        }
        .frame(height: 240)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.hairline, lineWidth: 1))
    }

    private var placesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(locatedTags) { tag in
                    Button { openInMaps(tag) } label: { placeCard(tag) }
                        .buttonStyle(.plain)
                        .contextMenu { spotMenu(tag) }
                }
            }
        }
    }

    private func placeCard(_ tag: PlaceTag) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                placeHeader(tag).frame(height: 92).frame(maxWidth: .infinity).clipped()
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        if let r = tag.rating {
                            Label(String(format: "%.1f", r), systemImage: "star.fill")
                                .font(Theme.body(11, .semibold)).foregroundStyle(.orange)
                        }
                        if let count = tag.ratingCount, count > 0 {
                            Text("(\(count.short))").font(Theme.body(10)).foregroundStyle(Theme.inkSoft)
                        }
                        if let price = tag.priceLevel {
                            Text(price).font(Theme.body(11, .semibold)).foregroundStyle(Theme.inkSoft)
                        }
                        Spacer()
                    }
                    Text(tag.title).font(Theme.body(14, .semibold)).foregroundStyle(Theme.ink).lineLimit(2)
                    if let city = tag.city {
                        Label(city, systemImage: "mappin.and.ellipse")
                            .font(Theme.body(11)).foregroundStyle(Theme.inkSoft).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text("Open in Maps ↗").font(Theme.body(12, .semibold)).foregroundStyle(Theme.accent)
                }
                .padding(10)
            }
            .frame(width: 200, height: 220, alignment: .topLeading)
        }
    }

    @ViewBuilder
    private func placeHeader(_ tag: PlaceTag) -> some View {
        if let photo = tag.photoURL.flatMap(URL.init) {
            AsyncImage(url: photo) { phase in
                if case .success(let img) = phase {
                    img.resizable().aspectRatio(contentMode: .fill)
                } else {
                    Theme.accentSoft.overlay(Text(tag.icon).font(.title))
                }
            }
        } else {
            Theme.accentSoft.overlay(Text(tag.icon).font(.largeTitle))
        }
    }

    private func openInMaps(_ tag: PlaceTag) {
        // Prefer the canonical Google Maps deep link; fall back to a coordinate search.
        if let s = tag.mapsURI, let u = URL(string: s) { openURL(u); return }
        guard let lat = tag.lat, let lng = tag.lng else { return }
        if let u = URL(string: "https://www.google.com/maps/search/?api=1&query=\(lat),\(lng)") {
            openURL(u)
        }
    }

    private func cleaned(_ s: String) -> String {
        // Trim trailing hashtag block for readability; keep the body.
        s.replacingOccurrences(of: "\\n#[^\\n]*$", with: "", options: .regularExpression)
         .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Simple wrapping layout for the tag chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
        return CGSize(width: maxW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}
