import Foundation

/// Client-side mirror of the backend `normalise` (spec §6). The extension validates the
/// shared URL is a real IG post/reel before bothering the backend, and derives the
/// shortcode for the optimistic "pending" row. The backend re-validates authoritatively.
enum URLNormaliser {
    private static let pathRegex = try! NSRegularExpression(
        pattern: #"^/(?:reel|reels|p|tv)/([A-Za-z0-9_-]+)/?$"#)

    /// Returns the canonical shortcode, or nil if the URL isn't a valid IG post/reel.
    static func shortcode(from rawURL: String) -> String? {
        guard let comps = URLComponents(string: rawURL.trimmingCharacters(in: .whitespaces)),
              let host = comps.host?.lowercased()
        else { return nil }

        let bareHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        guard bareHost == "instagram.com" || bareHost.hasSuffix(".instagram.com") else { return nil }

        let path = comps.path
        let range = NSRange(path.startIndex..<path.endIndex, in: path)
        guard let m = pathRegex.firstMatch(in: path, range: range),
              let r = Range(m.range(at: 1), in: path)
        else { return nil }
        return String(path[r])
    }
}
