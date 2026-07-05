import Foundation

/// Tiny App Group-backed store for optimistic "pending" saves (spec §5.5, §7).
/// The extension appends a pending row; the main app reads it to render instantly, then
/// clears it once Realtime delivers the finished entries.
enum SharedStore {
    private static let key = "pending_saves"
    private static var defaults: UserDefaults? {
        UserDefaults(suiteName: AppConfig.appGroup)
    }

    static func appendPending(_ p: PendingSave) {
        var list = pending()
        guard !list.contains(where: { $0.shortcode == p.shortcode }) else { return }
        list.append(p)
        if let data = try? JSONEncoder().encode(list) {
            defaults?.set(data, forKey: key)
        }
    }

    static func pending() -> [PendingSave] {
        guard let data = defaults?.data(forKey: key),
              let list = try? JSONDecoder().decode([PendingSave].self, from: data)
        else { return [] }
        return list
    }

    static func removePending(shortcode: String) {
        let list = pending().filter { $0.shortcode != shortcode }
        if let data = try? JSONEncoder().encode(list) {
            defaults?.set(data, forKey: key)
        }
    }

    // MARK: - fetched @handles (so a profile is hit at most once, ever — ban safety)

    private static let handlesKey = "fetched_handles"

    static func wasHandleFetched(_ handle: String) -> Bool {
        Set(defaults?.stringArray(forKey: handlesKey) ?? []).contains(handle.lowercased())
    }

    static func markHandleFetched(_ handle: String) {
        var set = Set(defaults?.stringArray(forKey: handlesKey) ?? [])
        set.insert(handle.lowercased())
        defaults?.set(Array(set), forKey: handlesKey)
    }
}
