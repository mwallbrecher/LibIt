import SwiftUI
import Supabase

/// Browse + search. Shows optimistic "pending" rows (from the extension) above finished
/// entries, and clears a pending row once its entries arrive (spec §5.5, §7).
/// The search box is wired to the hybrid /search endpoint in M5.
struct BrowseView: View {
    @EnvironmentObject var supa: SupabaseManager
    @StateObject private var store = EntryStore()
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                if !store.pending.isEmpty {
                    Section("Saving…") {
                        ForEach(store.pending) { p in
                            Label(p.shortcode, systemImage: "clock")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section(query.isEmpty ? "Saved" : "Results") {
                    ForEach(store.entries) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.title ?? entry.itemType ?? "Untitled").font(.headline)
                            if let note = entry.note {
                                Text(note).font(.subheadline).foregroundStyle(.secondary)
                            }
                            if let d = entry.domain, let s = entry.specificity {
                                Text("\(d) · \(s)").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
            }
            .navigationTitle("LibIt")
            .searchable(text: $query, prompt: "Eisbachwelle, ramen, NYC sunset…")
            .onSubmit(of: .search) { Task { await store.search(query) } }
            .toolbar {
                Button("Sign out") { Task { await supa.signOut() } }
            }
            .task { await store.load() }
            .refreshable { await store.load() }
        }
    }
}

/// Loads pending (App Group) + the user's saved entries (Supabase, RLS-scoped).
@MainActor
final class EntryStore: ObservableObject {
    @Published var entries: [Entry] = []
    @Published var pending: [PendingSave] = []

    private let client = SupabaseManager.shared.client
    private var polling = false

    func load() async {
        await refresh()
        startPollingIfNeeded()
    }

    /// Fetch saves → entries; reconcile the optimistic "pending" rows.
    private func refresh() async {
        pending = SharedStore.pending()
        do {
            // saves → posts → entries. RLS limits `saves` to the owner.
            let saves: [SaveRow] = try await client.from("saves")
                .select("shortcode").execute().value
            let codes = saves.map(\.shortcode)
            guard !codes.isEmpty else { entries = []; return }
            entries = try await client.from("entries")
                .select("id,shortcode,domain,item_type,title,note,specificity")
                .in("shortcode", values: codes)
                .execute().value
            reconcilePending()
        } catch {
            print("load error:", error)
        }
    }

    /// While anything is still "Saving…", poll every few seconds until the worker finishes
    /// and the entries arrive, then clear the pending row. No manual pull-to-refresh needed.
    private func startPollingIfNeeded() {
        guard !pending.isEmpty, !polling else { return }
        polling = true
        Task {                               // inherits @MainActor from the enclosing class
            var ticks = 0
            while !pending.isEmpty && ticks < 30 {   // give up after ~2 min
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                await refresh()
                ticks += 1
            }
            polling = false
        }
    }

    /// Hybrid search via the /search Edge Function (spec §13).
    func search(_ q: String) async {
        guard !q.isEmpty else { return await load() }
        do {
            entries = try await APIClient.search(q: q)
        } catch {
            print("search error:", error)
        }
    }

    private func reconcilePending() {
        let resolved = Set(entries.map(\.shortcode))
        for p in pending where resolved.contains(p.shortcode) {
            SharedStore.removePending(shortcode: p.shortcode)
        }
        pending = SharedStore.pending()
    }

    private struct SaveRow: Decodable { let shortcode: String }
}
