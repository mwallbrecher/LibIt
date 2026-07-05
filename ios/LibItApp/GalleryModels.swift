import Foundation
import SwiftUI
import Supabase

// MARK: - Models (post-centric: one card per post, places are tags within it)

struct PlaceTag: Identifiable, Hashable {
    let id: String          // entry id
    let placeId: String?    // canonical place (for dedup across posts)
    let title: String       // place / item name
    let emoji: String?      // AI-picked icon for this spot
    let searchContext: [String]  // AI retrieval hooks (situation/vibe tags)
    let domain: String?
    let placeName: String?
    let city: String?
    let lat: Double?
    let lng: Double?
    let rating: Double?
    let ratingCount: Int?
    let priceLevel: String?
    let hours: [String]?
    let mapsURI: String?
    let photoURL: String?
    var hasCoords: Bool { lat != nil && lng != nil }
    /// The icon to show: AI emoji, else a domain fallback.
    var icon: String { (emoji?.isEmpty == false ? emoji : nil) ?? domainEmoji(domain) }
}

struct GalleryPost: Identifiable, Hashable {
    let id: String          // shortcode
    let sourceURL: String
    let title: String?      // AI headline for the whole post
    let thumbnailURL: String?
    let caption: String?
    let likes: Int
    let mediaType: String?
    let savedAt: String?     // ISO8601 — sorts chronologically as a plain string
    let tags: [PlaceTag]     // SPOTS only — cities are excluded (kept as filter chips)
    let areaCities: [String] // city-level entries: used for chips/filters, never shown as spots

    var cities: [String] { Array(Set(areaCities + tags.compactMap(\.city))).sorted() }
    var domains: [String] { Array(Set(tags.compactMap(\.domain))).sorted() }
    var reelURL: URL? { URL(string: "https://www.instagram.com/reel/\(id)/") }

    func withTags(_ t: [PlaceTag]) -> GalleryPost {
        GalleryPost(id: id, sourceURL: sourceURL, title: title, thumbnailURL: thumbnailURL,
                    caption: caption, likes: likes, mediaType: mediaType, savedAt: savedAt,
                    tags: t, areaCities: areaCities)
    }
}

/// A save that failed or timed out, with a human reason.
struct FailedSave: Identifiable, Hashable {
    let shortcode: String
    let reason: String
    var id: String { shortcode }
}

/// A place deduped across the user's saves, with how many posts reference it.
struct AggregatedPlace: Identifiable {
    let placeId: String
    let tag: PlaceTag
    let postCount: Int
    var id: String { placeId }
}

func domainEmoji(_ domain: String?) -> String {
    switch (domain ?? "").lowercased() {
    case "food": return "🍽️"
    case "drink": return "🍸"
    case "travel": return "✈️"
    case "recipe": return "🥘"
    case "shopping": return "🛍️"
    case "activity": return "🎟️"
    default: return "✨"
    }
}

// MARK: - Store

@MainActor
final class GalleryStore: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case latest = "Latest", popular = "Most Popular", suggested = "Suggested"
        var id: String { rawValue }
    }

    @Published var posts: [GalleryPost] = []
    @Published var pending: [String] = []   // shortcodes still processing (parsed_at == null)
    @Published var failed: [FailedSave] = [] // saves that errored / timed out
    @Published var tab: Tab = .latest
    @Published var filter: String?            // selected chip label, nil = All
    @Published var loading = false
    @Published var searchOrder: [String]?     // ranked shortcodes when a search is active
    @Published var searching = false
    @Published var syncStatus = "—"           // on-screen ground truth of the last sync

    private let client = SupabaseManager.shared.client
    private var polling = false
    private var realtimeTask: Task<Void, Never>?
    private var hiddenEntryIds: Set<String> = []   // per-user removed spots
    private var enrichedShortcodes: Set<String> = [] // posts already tried for tagged fallback

    /// Filter chips: cities (📍) + domains (category emoji), derived from loaded posts.
    var chips: [(label: String, emoji: String)] {
        let cities = Set(posts.flatMap(\.cities)).sorted().map { ($0, "📍") }
        let domains = Set(posts.flatMap(\.domains)).sorted().map { ($0.capitalized, domainEmoji($0)) }
        return cities + domains
    }

    var visiblePosts: [GalleryPost] {
        var list = posts
        if let f = filter {
            list = list.filter { p in
                p.cities.contains(f) || p.domains.map(\.capitalized).contains(f)
            }
        }
        // Active search: order by hybrid-search rank (semantic + lexical + geo), not tab sort.
        if let order = searchOrder {
            let byId = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
            return order.compactMap { byId[$0] }
        }
        switch tab {
        case .latest:
            list.sort { ($0.savedAt ?? "") > ($1.savedAt ?? "") }
        case .popular:
            list.sort { $0.likes > $1.likes }
        case .suggested:
            list.sort { suggestedScore($0) > suggestedScore($1) }
        }
        return list
    }

    /// The most recently saved post (gets the red NEW badge).
    var newestId: String? {
        posts.max { ($0.savedAt ?? "") < ($1.savedAt ?? "") }?.id
    }

    /// Distinct places across all saved posts, ranked by how many posts reference each.
    var rankedPlaces: [AggregatedPlace] {
        var byPlace: [String: (tag: PlaceTag, posts: Set<String>)] = [:]
        for post in posts {
            for tag in post.tags {
                guard let pid = tag.placeId else { continue }
                var e = byPlace[pid] ?? (tag, [])
                e.posts.insert(post.id)
                if e.tag.photoURL == nil, tag.photoURL != nil { e.tag = tag } // prefer a photo'd rep
                byPlace[pid] = e
            }
        }
        return byPlace.map { AggregatedPlace(placeId: $0.key, tag: $0.value.tag, postCount: $0.value.posts.count) }
            .sorted { $0.postCount > $1.postCount }
    }

    // Venue-resolved + liked posts bubble up as "suggested places to go".
    private func suggestedScore(_ p: GalleryPost) -> Double {
        let resolved = p.tags.filter(\.hasCoords).count
        return Double(resolved) * 1000 + Double(p.likes)
    }

    func load() async {
        loading = posts.isEmpty
        await refresh()
        loading = false
        startPollingIfNeeded()
        startRealtime()
        startNotificationBridge()
    }

    /// Anyone (e.g. the Processing debug sheet seeing "done") can force a resync.
    static let refreshRequested = Notification.Name("libit.refreshGallery")
    private var notifTask: Task<Void, Never>?

    private func startNotificationBridge() {
        guard notifTask == nil else { return }
        notifTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: Self.refreshRequested) {
                await self?.refresh()
            }
        }
    }

    /// PUSH, not poll: subscribe to `posts` changes so the UI updates the instant the
    /// worker writes parsed_at (or parse_error). Any insert/update → refresh. Polling
    /// stays only as a network-hiccup fallback.
    private func startRealtime() {
        guard realtimeTask == nil else { return }
        realtimeTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let channel = self.client.channel("posts-changes")
                let changes = channel.postgresChange(AnyAction.self, schema: "public", table: "posts")
                await channel.subscribe()
                for await _ in changes {
                    await self.refresh()
                }
                // Stream ended (disconnect) → clean up, resync once, then back off —
                // never spin-create channels (that fed the refresh race).
                await self.client.removeChannel(channel)
                await self.refresh()
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
    }

    /// Smart search (north star): hybrid semantic + lexical + geo via /search. Results come
    /// back as ranked entries; we show their posts in rank order.
    func search(_ q: String) async {
        let query = q.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { searchOrder = nil; return }
        searching = true; defer { searching = false }
        let hits = (try? await APIClient.search(q: query)) ?? []
        var seen = Set<String>(), order: [String] = []
        for h in hits where seen.insert(h.shortcode).inserted { order.append(h.shortcode) }
        searchOrder = order
    }

    func clearSearch() { searchOrder = nil }

    // MARK: failed-save recovery

    func retryFailed(_ shortcode: String) async {
        failed.removeAll { $0.shortcode == shortcode }
        pending.append(shortcode)   // optimistic → shows "Saving…" again
        try? await APIClient.retrySave(shortcode: shortcode)
        await refresh()
        startPollingIfNeeded()
    }

    func dismissFailed(_ shortcode: String) async {
        failed.removeAll { $0.shortcode == shortcode }
        await delete(shortcode)     // remove the save entirely
    }

    func manualPlace(_ shortcode: String, placeId: String, title: String) async {
        do {
            try await APIClient.manualPlace(shortcode: shortcode, placeId: placeId, title: title)
            failed.removeAll { $0.shortcode == shortcode }
            await refresh()
        } catch { print("manualPlace error:", error) }
    }

    /// FALLBACK, ON-DEMAND, CONSERVATIVE: only when you open a post that still has unresolved
    /// PLACE-type spots, fetch the @handle that maps to such a spot — each handle at most ONCE
    /// ever (persisted, marked before the fetch), to avoid suspicious Instagram traffic. If a
    /// fetch yields no address, the spot stays honestly unresolved (manual-fix hint shows).
    func enrichPostIfNeeded(_ post: GalleryPost) async {
        guard let caption = post.caption, !enrichedShortcodes.contains(post.id) else { return }
        enrichedShortcodes.insert(post.id)

        // Unresolved spots that are actually places (not events, not CTAs).
        let unresolved = post.tags.filter { !$0.hasCoords && isPlaceType($0.domain) }
        guard !unresolved.isEmpty else { return }

        // "Promising" = a caption @handle that maps to one of those unresolved place spots…
        let handles = InstagramOG.handles(in: caption).filter { h in
            unresolved.contains { handleMatches(h, $0.title) }
        }
        // …and that we haven't already hit before.
        let toFetch = handles.filter { !SharedStore.wasHandleFetched($0) }
        guard !toFetch.isEmpty else { return }

        // Mark BEFORE fetching — a failure must never cause a retry.
        toFetch.forEach { SharedStore.markHandleFetched($0) }
        let bios = await InstagramOG.taggedBios(handles: toFetch)
        guard !bios.isEmpty else { return }
        if (try? await APIClient.enrichTagged(shortcode: post.id, tagged: bios)) ?? 0 > 0 {
            await refresh()
        }
    }

    private func isPlaceType(_ domain: String?) -> Bool {
        ["food", "drink", "travel", "activity", "shopping"].contains((domain ?? "").lowercased())
    }

    /// Loose match: the handle (alphanumerics) contains, or is contained by, the spot title.
    /// Ties an @handle to the spot it produced ("azuredayparty" ↔ "Azure Day Party") and
    /// skips unrelated mentions (a creator/CTA handle won't match a venue title).
    private func handleMatches(_ handle: String, _ title: String) -> Bool {
        let h = handle.lowercased().filter { $0.isLetter || $0.isNumber }
        let t = title.lowercased().filter { $0.isLetter || $0.isNumber }
        guard h.count >= 3, t.count >= 3 else { return false }
        return h.contains(t) || t.contains(h)
    }

    // Serialized refresh: concurrent triggers (poller, realtime, notifications, pull) must
    // never interleave — an older in-flight response finishing late would overwrite newer
    // state (a stale `pending` that looks permanently stuck). Latest-wins via re-run flag.
    private var refreshInFlight = false
    private var refreshQueued = false

    private func refresh() async {
        if refreshInFlight { refreshQueued = true; return }
        refreshInFlight = true
        defer { refreshInFlight = false }
        repeat {
            refreshQueued = false
            let completed = await doRefresh()
            if !completed { break }   // cancelled task: a fresh task takes over — never loop here
        } while refreshQueued
    }

    /// Returns false when the surrounding task was cancelled (handed off to a fresh task).
    @discardableResult
    private func doRefresh() async -> Bool {
        do {
            let saves: [SaveRow] = try await client.from("saves")
                .select("shortcode,saved_at").execute().value
            let codes = saves.map(\.shortcode)
            guard !codes.isEmpty else { posts = []; pending = []; failed = []; return true }
            let savedAt = Dictionary(saves.map { ($0.shortcode, $0.saved_at) },
                                     uniquingKeysWith: { a, _ in a })   // [String: String?]

            // "Saving…" and "failed" are SERVER-DERIVED (recomputed every refresh, so nothing
            // gets stuck): parsed_at null + no error = processing; parsed_at null + error = failed.
            let states: [PostStateRow] = try await client.from("posts")
                .select("shortcode,parsed_at,parse_error").in("shortcode", values: codes).execute().value
            pending = states.filter { $0.parsed_at == nil && $0.parse_error == nil }.map(\.shortcode)
            failed = states.filter { $0.parsed_at == nil && $0.parse_error != nil }
                .map { FailedSave(shortcode: $0.shortcode, reason: $0.parse_error ?? "Couldn't save.") }

            let overrides: [OverrideRow] = try await client.from("entry_overrides")
                .select("entry_id").eq("hidden", value: true).execute().value
            hiddenEntryIds = Set(overrides.map(\.entry_id))

            let select = "id,title,domain,specificity,emoji,search_context,shortcode,"
                + "places(place_id,name,city,lat,lng,rating,rating_count,price_level,hours,maps_uri,photo_url),"
                + "posts(shortcode,source_url,title,thumbnail_url,raw_caption,likes_count,media_type)"
            let rows: [EntryRow] = try await client.from("entries")
                .select(select)
                .in("shortcode", values: codes)
                .execute().value

            posts = group(rows, savedAt: savedAt)
            let t = Date().formatted(date: .omitted, time: .standard)
            syncStatus = "synced \(t) · \(posts.count) posts · \(pending.count) saving"
        } catch is CancellationError {
            // SwiftUI cancelled the triggering task (e.g. pull-to-refresh ended). Inside a
            // cancelled task every await fails instantly — so re-run on a FRESH task,
            // otherwise this sync (and any queued behind it) is silently eaten.
            syncStatus = "sync cancelled — retrying"
            Task { [weak self] in await self?.refresh() }
            return false
        } catch {
            print("gallery load error:", error)
            let t = Date().formatted(date: .omitted, time: .standard)
            syncStatus = "sync FAILED \(t): \(error.localizedDescription)"
        }
        // Anything still processing → make sure the fallback poller is watching it.
        if !pending.isEmpty { startPollingIfNeeded() }
        return true
    }

    private func group(_ rows: [EntryRow], savedAt: [String: String?]) -> [GalleryPost] {
        var byPost: [String: [EntryRow]] = [:]
        for r in rows { byPost[r.shortcode, default: []].append(r) }
        return byPost.compactMap { shortcode, entries in
            guard let post = entries.first?.posts else { return nil }
            // A city/region is context, not a spot — keep it for chips, exclude from tags.
            // Also drop spots the user removed (per-user hide).
            let spotRows = entries.filter {
                ($0.specificity ?? "") != "city" && !hiddenEntryIds.contains($0.id)
            }
            let cityRows = entries.filter { ($0.specificity ?? "") == "city" }
            let tags = spotRows.map { e in
                PlaceTag(id: e.id, placeId: e.places?.place_id, title: e.title ?? "Untitled",
                         emoji: e.emoji, searchContext: e.search_context ?? [],
                         domain: e.domain, placeName: e.places?.name, city: e.places?.city,
                         lat: e.places?.lat, lng: e.places?.lng,
                         rating: e.places?.rating, ratingCount: e.places?.rating_count,
                         priceLevel: e.places?.price_level, hours: e.places?.hours,
                         mapsURI: e.places?.maps_uri, photoURL: e.places?.photo_url)
            }
            let areaCities = cityRows.compactMap { $0.places?.city ?? $0.title }
            return GalleryPost(
                id: shortcode,
                sourceURL: post.source_url ?? "https://www.instagram.com/reel/\(shortcode)/",
                title: post.title,
                thumbnailURL: post.thumbnail_url,
                caption: post.raw_caption,
                likes: post.likes_count ?? 0,
                mediaType: post.media_type,
                savedAt: (savedAt[shortcode] ?? nil),
                tags: tags,
                areaCities: areaCities)
        }
    }

    /// Per-user soft delete: removes ONLY this user's `saves` row. The global cache
    /// (posts/entries/places) is shared and untouched — other users keep it (spec §2.2).
    func delete(_ shortcode: String) async {
        // Optimistic removal.
        posts.removeAll { $0.id == shortcode }
        pending.removeAll { $0 == shortcode }
        do {
            try await client.from("saves").delete().eq("shortcode", value: shortcode).execute()
        } catch {
            print("delete error:", error)
            await refresh()   // re-sync if it failed
        }
    }

    /// Per-user remove of a single spot (hides it from YOUR gallery; global entry untouched).
    func hideEntry(_ entryId: String) async {
        hiddenEntryIds.insert(entryId)
        posts = posts.map { p in
            p.tags.contains { $0.id == entryId } ? p.withTags(p.tags.filter { $0.id != entryId }) : p
        }
        guard let uid = client.auth.currentUser?.id.uuidString else { return }
        do {
            try await client.from("entry_overrides")
                .upsert(OverrideInsert(user_id: uid, entry_id: entryId, hidden: true),
                        onConflict: "user_id,entry_id").execute()
        } catch { print("hideEntry error:", error) }
    }

    private struct OverrideRow: Decodable { let entry_id: String }
    private struct OverrideInsert: Encodable { let user_id: String; let entry_id: String; let hidden: Bool }

    // MARK: poll while anything is still processing

    private func startPollingIfNeeded() {
        guard !pending.isEmpty, !polling else { return }
        polling = true
        Task {
            // NO cap: poll (one tiny select) every 3s for as long as ANYTHING is pending.
            // The old 45-tick ceiling let the poller die silently and strand "Saving…".
            while !pending.isEmpty {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await refresh()
            }
            polling = false
        }
    }

    // MARK: decode shapes (PostgREST embedded resources)

    private struct SaveRow: Decodable { let shortcode: String; let saved_at: String? }
    private struct PostStateRow: Decodable {
        let shortcode: String; let parsed_at: String?; let parse_error: String?
    }
    struct EntryRow: Decodable {
        let id: String
        let title: String?
        let domain: String?
        let specificity: String?
        let emoji: String?
        let search_context: [String]?
        let shortcode: String
        let places: PlaceRow?
        let posts: PostRow?
    }
    struct PlaceRow: Decodable {
        let place_id: String?
        let name: String?; let city: String?; let lat: Double?; let lng: Double?
        let rating: Double?; let rating_count: Int?; let price_level: String?
        let hours: [String]?; let maps_uri: String?; let photo_url: String?
    }
    struct PostRow: Decodable {
        let shortcode: String
        let source_url: String?
        let title: String?
        let thumbnail_url: String?
        let raw_caption: String?
        let likes_count: Int?
        let media_type: String?
    }
}
