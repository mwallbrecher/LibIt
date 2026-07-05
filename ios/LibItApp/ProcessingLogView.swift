import SwiftUI

/// Identifies a post whose processing log to show (for `.sheet(item:)`).
struct LogTarget: Identifiable { let id = UUID(); let shortcode: String }

/// Live view of the worker's pipeline for a post: signals in → AI out → Maps queries/results.
/// Polls job_logs until the run finishes (or times out).
struct ProcessingLogView: View {
    let shortcode: String
    @Environment(\.dismiss) private var dismiss
    @State private var logs: [[String: Any]] = []
    @State private var done = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if logs.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Waiting for the worker…").font(Theme.body(13)).foregroundStyle(Theme.inkSoft)
                        }.padding(.top, 20)
                    }
                    ForEach(Array(logs.enumerated()), id: \.offset) { _, log in
                        stepCard(log)
                    }
                }
                .padding(16)
            }
            .background(Theme.bg)
            .navigationTitle("Processing").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .task { await poll() }
            .onDisappear {
                // Whatever happened here, make the gallery resync when the sheet closes.
                NotificationCenter.default.post(name: GalleryStore.refreshRequested, object: nil)
            }
        }
    }

    // MARK: step cards

    @ViewBuilder private func stepCard(_ log: [String: Any]) -> some View {
        let step = log["step"] as? String ?? "?"
        let detail = log["detail"] as? [String: Any] ?? [:]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(emoji(step))
                Text(label(step)).font(Theme.body(14, .semibold)).foregroundStyle(Theme.ink)
            }
            content(step, detail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder private func content(_ step: String, _ d: [String: Any]) -> some View {
        switch step {
        case "fetch":
            kv("Caption", (d["caption"] as? String).map { String($0.prefix(180)) } ?? "—")
            if let h = d["hashtags"] as? [String], !h.isEmpty { kv("Hashtags", h.map { "#\($0)" }.joined(separator: " ")) }
            if let t = d["tagged"] as? [String], !t.isEmpty { kv("Tagged", t.map { "@\($0)" }.joined(separator: " ")) }
        case "ai":
            kv("Model", "\(d["tier"] as? String ?? "?") · \(d["calls"] as? Int ?? 0) call(s) · \(d["mode"] as? String ?? "")")
            if let s = d["summary"] as? String { kv("Summary", s) }
            if let entries = d["entries"] as? [[String: Any]] {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, e in
                    Text("• \(e["title"] as? String ?? "?")  →  \(e["location_string"] as? String ?? "?")")
                        .font(Theme.body(12)).foregroundStyle(Theme.ink)
                }
            }
        case "places":
            if let results = d["results"] as? [[String: Any]] {
                ForEach(Array(results.enumerated()), id: \.offset) { _, r in
                    let q = r["query"] as? String ?? "?"
                    if let p = r["resolved"] as? [String: Any] {
                        Text("✅ \(q)  →  \(p["name"] as? String ?? "?")")
                            .font(Theme.body(12)).foregroundStyle(Theme.ink)
                    } else {
                        Text("✗ \(q)  →  unresolved")
                            .font(Theme.body(12)).foregroundStyle(Theme.inkSoft)
                    }
                }
            }
        case "done":
            kv("Result", "\(d["spots"] as? Int ?? 0) spot(s), \(d["resolved"] as? Int ?? 0) mapped")
        case "error":
            kv("Failed", d["gate"] as? String ?? "unknown")
        default:
            EmptyView()
        }
    }

    private func kv(_ k: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(k.uppercased()).font(Theme.body(10, .semibold)).foregroundStyle(Theme.inkSoft)
            Text(v).font(Theme.body(13)).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func emoji(_ s: String) -> String {
        ["fetch": "📥", "ai": "🤖", "places": "📍", "done": "✅", "error": "⚠️"][s] ?? "•"
    }
    private func label(_ s: String) -> String {
        ["fetch": "Signals collected", "ai": "AI extraction", "places": "Maps resolution",
         "done": "Done", "error": "Error"][s] ?? s
    }

    private func poll() async {
        for _ in 0..<40 {
            logs = await APIClient.jobLogs(shortcode: shortcode)
            if logs.contains(where: { ($0["step"] as? String) == "done" || ($0["step"] as? String) == "error" }) {
                done = true
                // The run finished — tell the gallery NOW (don't wait for the sheet to close).
                NotificationCenter.default.post(name: GalleryStore.refreshRequested, object: nil)
                return
            }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
        }
    }
}
