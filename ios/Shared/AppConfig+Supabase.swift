import Foundation

/// Supabase project coordinates for the Swift client (main app only).
/// The anon key is public by design (RLS protects data); the service-role key NEVER ships
/// to the client (spec §14).
extension AppConfig {
    static let supabaseURL = URL(string: "https://zmcqrwchcghmwfozdxqu.supabase.co")!
    static let supabaseAnonKey = "sb_publishable_iHxdRNiADYBzlLuUVMtmeA_eBqIBSwf"
}
