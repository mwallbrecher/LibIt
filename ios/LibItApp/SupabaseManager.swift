import Foundation
import Supabase

/// Owns the Supabase client, auth session, and the bridge that mirrors the user's access
/// token into the shared Keychain so the Share Extension can call /save (spec §5, §14).
@MainActor
final class SupabaseManager: ObservableObject {
    static let shared = SupabaseManager()

    // The shared client (session lives in App Group storage; see AppAuth).
    var client: SupabaseClient { AppAuth.client }
    @Published var isSignedIn = false

    private init() {
        Task { await observeAuth() }
    }

    private func observeAuth() async {
        for await change in client.auth.authStateChanges {
            isSignedIn = change.session != nil
        }
    }

    func signIn(email: String, password: String) async throws {
        try await client.auth.signIn(email: email, password: password)
    }

    func signUp(email: String, password: String) async throws {
        try await client.auth.signUp(email: email, password: password)
    }

    func signOut() async {
        try? await client.auth.signOut()
    }
}
