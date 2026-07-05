import SwiftUI

/// Manual location fix: search Google Places (server-side) and pick the correct venue.
/// Applying a pick is a global correction (updates the entry's place_id for everyone).
struct PlaceSearchSheet: View {
    let title: String
    let initialQuery: String
    var onPick: (PlaceCandidate) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [PlaceCandidate] = []
    @State private var busy = false
    @State private var fixing: String?

    var body: some View {
        NavigationStack {
            List {
                if busy && results.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                }
                ForEach(results) { c in
                    Button { Task { await fix(c) } } label: { row(c) }
                        .disabled(fixing != nil)
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, prompt: "Search the correct place…")
            .onSubmit(of: .search) { Task { await search() } }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .task { query = initialQuery; await search() }
        }
    }

    private func row(_ c: PlaceCandidate) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(c.name ?? "Unknown").font(Theme.body(15, .semibold)).foregroundStyle(Theme.ink)
                if let a = c.address {
                    Text(a).font(Theme.body(12)).foregroundStyle(Theme.inkSoft).lineLimit(1)
                }
            }
            Spacer()
            if fixing == c.place_id { ProgressView() }
            else if let r = c.rating {
                Label(String(format: "%.1f", r), systemImage: "star.fill")
                    .font(Theme.body(12)).foregroundStyle(.orange)
            }
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        busy = true; defer { busy = false }
        results = (try? await APIClient.placeSearch(q)) ?? []
    }

    private func fix(_ c: PlaceCandidate) async {
        fixing = c.place_id
        await onPick(c)
        dismiss()
    }
}
