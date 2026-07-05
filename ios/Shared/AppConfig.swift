import Foundation

/// Shared constants for the app + extension. The App Group and Keychain access group
/// must match the entitlements of BOTH targets (spec §5, §14).
enum AppConfig {
    /// Must match `com.apple.security.application-groups` in both .entitlements files.
    static let appGroup = "group.com.libit.shared"

    /// Must match `keychain-access-groups` in both .entitlements files, but with the
    /// App ID Prefix RESOLVED — `$(AppIdentifierPrefix)` only expands in entitlements at
    /// build time, never in Swift. The prefix is the Team ID (DEVELOPMENT_TEAM).
    static let keychainAccessGroup = "ASN2KAJ266.com.libit.shared"

    /// Our backend — the ONLY network endpoint the client talks to (no model/scraper keys
    /// ever live client-side, spec §14, §17). Override per build/environment.
    static let backendBaseURL = URL(string: "https://zmcqrwchcghmwfozdxqu.supabase.co/functions/v1")!

    static let savePath = "/save"
    static let searchPath = "/search"
}
