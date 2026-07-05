import SwiftUI

/// Home: a smart gallery of saved posts. Latest / Most Popular / Suggested tabs, filter
/// chips by city & category, post cards with thumbnail + place tags.
struct GalleryView: View {
    @EnvironmentObject var supa: SupabaseManager
    @EnvironmentObject var store: GalleryStore

    @State private var logFor: LogTarget?
    @State private var query = ""
    @State private var failedDialog: FailedSave?
    @State private var manualFor: FailedSave?

    // Deterministic cell width: SwiftUI's flexible grid + paged carousels mis-measure
    // (cards drifting off-screen), so we compute the exact card width ourselves.
    private var cellWidth: CGFloat {
        (UIScreen.main.bounds.width - 16 * 2 - 14) / 2   // padding 16 each side, 14 gutter
    }
    private var columns: [GridItem] {
        [GridItem(.fixed(cellWidth), spacing: 14), GridItem(.fixed(cellWidth))]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 10)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        tabBar
                        chipRow
                        syncFooter
                        if store.loading || store.searching {
                            ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
                        } else if store.searchOrder != nil && store.visiblePosts.isEmpty {
                            noMatches
                        } else if store.visiblePosts.isEmpty && store.pending.isEmpty && store.failed.isEmpty {
                            emptyState
                        } else {
                            grid
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 32)
                }
                .refreshable { await store.load() }
            }
            .background(Theme.bg)
            .toolbar(.hidden, for: .navigationBar)
        }
        .tint(Theme.accent)
    }

    // MARK: top row — search + profile

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 15)).foregroundStyle(Theme.inkSoft)
                TextField("hot weather, sunset drinks…", text: $query)
                    .font(Theme.body(15)).submitLabel(.search).autocorrectionDisabled()
                    .onSubmit { Task { await store.search(query) } }
                    .onChange(of: query) { _, q in if q.isEmpty { store.clearSearch() } }
                if !query.isEmpty {
                    Button { query = ""; store.clearSearch() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.inkSoft)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.surface, in: Capsule())

            Menu {
                Text("build sync-3")   // build marker: confirms which binary is running
                Button("Sign out", role: .destructive) { Task { await supa.signOut() } }
            } label: {
                Image(systemName: "person.crop.circle").font(.system(size: 30)).foregroundStyle(Theme.ink)
            }
        }
    }

    /// Ground truth of the last sync — if a card ever sticks, this line says why.
    private var syncFooter: some View {
        Text(store.syncStatus)
            .font(Theme.body(10)).foregroundStyle(Theme.inkSoft.opacity(0.7))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: tabs

    private var tabBar: some View {
        HStack(spacing: 8) {
            ForEach(GalleryStore.Tab.allCases) { t in
                let on = store.tab == t
                Button { withAnimation(.snappy) { store.tab = t } } label: {
                    Text(t.rawValue)
                        .font(Theme.body(14, on ? .semibold : .regular))
                        .foregroundStyle(on ? Theme.bg : Theme.inkSoft)
                        .padding(.vertical, 8).padding(.horizontal, 14)
                        .background(on ? Theme.ink : Theme.surface, in: Capsule())
                }
            }
            Spacer()
        }
    }

    // MARK: filter chips

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(label: "All", emoji: "✨", selected: store.filter == nil) { store.filter = nil }
                ForEach(store.chips, id: \.label) { c in
                    chip(label: c.label, emoji: c.emoji, selected: store.filter == c.label) {
                        store.filter = (store.filter == c.label) ? nil : c.label
                    }
                }
            }
        }
    }

    private func chip(label: String, emoji: String, selected: Bool, _ tap: @escaping () -> Void) -> some View {
        Button(action: { withAnimation(.snappy) { tap() } }) {
            HStack(spacing: 5) {
                Text(emoji)
                Text(label).font(Theme.body(13, selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? Theme.accent : Theme.inkSoft)
            .padding(.vertical, 7).padding(.horizontal, 12)
            .background(selected ? Theme.accentSoft : Theme.surface, in: Capsule())
        }
    }

    // MARK: grid

    /// ONE diffable collection for the whole grid. Three sibling ForEach blocks inside a
    /// LazyVGrid don't invalidate correctly when one shrinks while another grows — the
    /// cached "Saving…" cell survived even though store.pending was already empty (the
    /// footer proved the store was right; the lazy grid was rendering a stale cell).
    private enum Cell: Identifiable {
        case failed(FailedSave)
        case pending(String)
        case post(GalleryPost, isNew: Bool)
        var id: String {
            switch self {
            case .failed(let f): return "failed-\(f.shortcode)"
            case .pending(let s): return "pending-\(s)"
            case .post(let p, _): return p.id
            }
        }
    }

    private var cells: [Cell] {
        store.failed.map { .failed($0) }
            + store.pending.map { .pending($0) }
            + store.visiblePosts.map { .post($0, isNew: $0.id == store.newestId) }
    }

    private var grid: some View {
        LazyVGrid(columns: columns, spacing: 14) {
            ForEach(cells) { cell in
                switch cell {
                case .failed(let f):
                    Button { failedDialog = f } label: { FailedCard(reason: f.reason) }
                        .buttonStyle(.plain)
                case .pending(let sc):
                    Button { logFor = LogTarget(shortcode: sc) } label: {
                        PendingCard(shortcode: sc)
                    }
                    .buttonStyle(.plain)
                case .post(let post, let isNew):
                    NavigationLink(value: post) {
                        PostCard(post: post, width: cellWidth, isNew: isNew)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(role: .destructive) { Task { await store.delete(post.id) } } label: {
                            Label("Remove from gallery", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .navigationDestination(for: GalleryPost.self) { PostDetailView(initialPost: $0, store: store) }
        .sheet(item: $logFor) { ProcessingLogView(shortcode: $0.shortcode) }
        .sheet(item: $manualFor) { f in
            PlaceSearchSheet(title: "Add a place", initialQuery: "") { c in
                await store.manualPlace(f.shortcode, placeId: c.place_id, title: c.name ?? "Saved place")
            }
        }
        .confirmationDialog("We couldn't save your last entry",
                            isPresented: Binding(get: { failedDialog != nil },
                                                 set: { if !$0 { failedDialog = nil } }),
                            titleVisibility: .visible, presenting: failedDialog) { f in
            Button("Try again") { Task { await store.retryFailed(f.shortcode) } }
            Button("Add place manually") { manualFor = f }
            Button("Dismiss", role: .destructive) { Task { await store.dismissFailed(f.shortcode) } }
            Button("Cancel", role: .cancel) {}
        } message: { f in Text(f.reason) }
    }

    private var noMatches: some View {
        VStack(spacing: 10) {
            Text("🔍").font(.system(size: 40))
            Text("No matches").font(Theme.brand(20, .medium)).foregroundStyle(Theme.ink)
            Text("Try a vibe, a craving, or a situation —\n\"sunset drinks\", \"rainy day\", \"ramen\".")
                .font(Theme.body(13)).foregroundStyle(Theme.inkSoft)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.top, 60)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text("📍").font(.system(size: 44))
            Text("No saves yet").font(Theme.brand(22, .medium)).foregroundStyle(Theme.ink)
            Text("Share an Instagram reel to LibIt and it'll appear here.")
                .font(Theme.body(14)).foregroundStyle(Theme.inkSoft)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity).padding(.top, 70)
    }
}

// MARK: - Cards

struct PostCard: View {
    let post: GalleryPost
    let width: CGFloat
    var isNew = false

    private var subtitle: String {
        guard let first = post.tags.first else { return post.areaCities.first ?? " " }
        return post.tags.count > 1 ? "\(first.title) +\(post.tags.count - 1) more" : first.title
    }

    /// Spot photos (Google Places) drive the card; fall back to the IG cover thumbnail.
    private var photoURLs: [URL] {
        let spots = post.tags.compactMap { $0.photoURL.flatMap(URL.init) }
        if !spots.isEmpty { return Array(spots.prefix(8)) }
        return post.thumbnailURL.flatMap(URL.init).map { [$0] } ?? []
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .topTrailing) {
                    carousel
                    if post.likes > 0 {
                        Label(post.likes.short, systemImage: "heart.fill")
                            .font(Theme.body(11, .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(.black.opacity(0.35), in: Capsule())
                            .padding(8)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isNew {
                        Text("NEW")
                            .font(Theme.body(10, .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Color.red, in: Capsule())
                            .padding(8)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    // Headline = the AI's whole-post title; fall back to the first place.
                    Text(post.title ?? post.tags.first?.title ?? post.areaCities.first ?? "Saved")
                        .font(Theme.body(13, .semibold))
                        .foregroundStyle(Theme.ink).lineLimit(1)
                    // Always render the second line so every card is the same height.
                    HStack(spacing: 4) {
                        Text("📍").font(.system(size: 10))
                        Text(subtitle).font(Theme.body(11)).foregroundStyle(Theme.inkSoft).lineLimit(1)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
            }
        }
    }

    // Paged ScrollView with EXPLICIT page widths (the passed-in cell width). No TabView,
    // no containerRelativeFrame — both mis-measure inside grid cells and pushed cards
    // off-screen. Every frame here is deterministic.
    @ViewBuilder private var carousel: some View {
        Group {
            if photoURLs.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 0) {
                        ForEach(photoURLs, id: \.self) { url in
                            img(url)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.paging)
            } else if let url = photoURLs.first {
                img(url)
            } else {
                Rectangle().fill(Theme.surface)
                    .overlay(Text(post.tags.first?.icon ?? "✨").font(.title))
            }
        }
        .frame(width: width, height: 150)
        .clipped()
    }

    private func img(_ url: URL) -> some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let i): i.resizable().aspectRatio(contentMode: .fill)
            default: Rectangle().fill(Theme.surface)
                .overlay(Text(post.tags.first?.icon ?? "✨").font(.title))
            }
        }
        .frame(width: width, height: 150)
        .clipped()
    }
}

struct PendingCard: View {
    let shortcode: String
    var body: some View {
        Card {
            VStack(spacing: 8) {
                ProgressView()
                Text("Saving…").font(Theme.body(12)).foregroundStyle(Theme.inkSoft)
            }
            .frame(maxWidth: .infinity).frame(height: 200)
        }
    }
}

struct FailedCard: View {
    let reason: String
    var body: some View {
        Card {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2).foregroundStyle(Color.red)
                Text("Couldn't save").font(Theme.body(13, .semibold)).foregroundStyle(Theme.ink)
                Text(reason).font(Theme.body(11)).foregroundStyle(Theme.inkSoft)
                    .multilineTextAlignment(.center).lineLimit(3)
                Text("Tap to fix").font(Theme.body(10, .semibold)).foregroundStyle(Theme.accent)
            }
            .padding(12).frame(maxWidth: .infinity).frame(height: 200)
        }
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.red.opacity(0.4), lineWidth: 1))
    }
}

extension Int {
    /// 1234 → "1.2K", 1_500_000 → "1.5M"
    var short: String {
        switch self {
        case 1_000_000...: return String(format: "%.1fM", Double(self) / 1_000_000)
        case 1_000...: return String(format: "%.1fK", Double(self) / 1_000)
        default: return "\(self)"
        }
    }
}
