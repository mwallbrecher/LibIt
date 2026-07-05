import Foundation
import Supabase

/// Stores the Supabase auth session in the App Group so the app AND the Share Extension
/// share ONE session. The SDK then refreshes + rotates the token correctly for both — the
/// extension no longer reads a stale token (the old "Couldn't save" after ~1 hour).
struct SharedAuthStorage: AuthLocalStorage {
    private let defaults = UserDefaults(suiteName: AppConfig.appGroup)!
    func store(key: String, value: Data) throws { defaults.set(value, forKey: key) }
    func retrieve(key: String) throws -> Data? { defaults.data(forKey: key) }
    func remove(key: String) throws { defaults.removeObject(forKey: key) }
}

/// One Supabase client, shared by app + extension, session in App Group storage.
enum AppAuth {
    /// API traffic must NEVER be served from a URL cache. The big URLCache.shared (meant
    /// for images) was heuristically caching PostgREST GETs — PostgREST sends no
    /// Cache-Control — so "refresh" kept returning a stale cached row (the stuck "Saving…"
    /// bug that only an app restart cleared, by wiping the in-memory cache).
    static let apiSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }()

    static let client = SupabaseClient(
        supabaseURL: AppConfig.supabaseURL,
        supabaseKey: AppConfig.supabaseAnonKey,
        options: .init(auth: .init(storage: SharedAuthStorage()),
                       global: .init(session: apiSession)))

    /// A valid, auto-refreshed access token — or nil if signed out.
    static func token() async -> String? {
        try? await client.auth.session.accessToken
    }
}
