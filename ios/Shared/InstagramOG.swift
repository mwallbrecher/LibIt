import Foundation

/// On-device Instagram fetch. The phone has a RESIDENTIAL IP, so Instagram serves the
/// Open Graph meta tags (caption, thumbnail) that it login-walls from datacenter IPs like
/// Supabase's. We parse og:title for the caption and send it to /save; the backend never
/// has to scrape. Mirror of the backend's former parser (now superseded by this path).
enum InstagramOG {
    struct TaggedAccount: Codable { let handle: String; let name: String?; let bio: String? }

    struct Result {
        var caption: String?
        var hashtags: [String]
        var thumbnailURL: String?
        var mediaType: String?   // "video" | "image"
        var likes: Int?
        var comments: Int?
        var tagged: [TaggedAccount] = []
    }

    /// Best-effort fetch; returns empty fields on any failure (caller still saves the URL).
    static func fetch(shortcode: String) async -> Result {
        guard let url = URL(string: "https://www.instagram.com/p/\(shortcode)/") else {
            return Result(caption: nil, hashtags: [], thumbnailURL: nil, mediaType: nil)
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        // The link-preview crawler UA gets the rich OG page.
        req.setValue("facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)",
                     forHTTPHeaderField: "User-Agent")
        req.setValue("en,de;q=0.9", forHTTPHeaderField: "Accept-Language")

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let html = String(data: data, encoding: .utf8)
        else { return Result(caption: nil, hashtags: [], thumbnailURL: nil, mediaType: nil) }

        let caption = extractCaption(html)
        let desc = ogMeta(html, "description").map(decodeEntities) ?? ""
        // NOTE: tagged-account bios are NOT fetched here — that kept the save fast. They're
        // fetched lazily in the app, only as a FALLBACK for spots that didn't resolve.
        return Result(
            caption: caption,
            hashtags: caption.map(hashtags(in:)) ?? [],
            thumbnailURL: ogMeta(html, "image"),
            mediaType: ogMeta(html, "video") != nil ? "video" : "image",
            likes: count(in: desc, unit: "likes"),
            comments: count(in: desc, unit: "comments"))
    }

    /// Fallback enrichment (called from the app, not the extension): fetch profile bios for
    /// the given @handles in parallel. Residential IP, best-effort, capped by the caller.
    static func taggedBios(handles: [String]) async -> [TaggedAccount] {
        guard !handles.isEmpty else { return [] }
        return await withTaskGroup(of: TaggedAccount?.self) { group in
            for h in handles.prefix(5) { group.addTask { await fetchProfile(h) } }
            var out: [TaggedAccount] = []
            for await r in group { if let r { out.append(r) } }
            return out
        }
    }

    /// @handles in a caption (public — the app uses these to know which profiles to fetch).
    static func handles(in caption: String) -> [String] {
        let re = try! NSRegularExpression(pattern: "@([A-Za-z0-9_](?:[A-Za-z0-9_.]{1,28}[A-Za-z0-9_])?)")
        let range = NSRange(caption.startIndex..., in: caption)
        var seen = Set<String>(), out = [String]()
        for m in re.matches(in: caption, range: range) {
            if let r = Range(m.range(at: 1), in: caption) {
                let h = String(caption[r]).lowercased()
                if seen.insert(h).inserted { out.append(h) }
            }
        }
        return out
    }

    private static func fetchProfile(_ handle: String) async -> TaggedAccount? {
        guard let url = URL(string: "https://www.instagram.com/\(handle)/") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)",
                     forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let html = String(data: data, encoding: .utf8)
        else { return nil }

        // Profile og:title = "Name (@handle) • Instagram…"; og:description = "…on Instagram: \"bio\"".
        let title = ogMeta(html, "title").map(decodeEntities) ?? handle
        let name = title.components(separatedBy: " (@").first?
            .trimmingCharacters(in: .whitespaces) ?? handle
        let descRaw = ogMeta(html, "description") ?? ""
        let bio = firstGroup(in: descRaw, pattern: " on Instagram: ?&quot;([\\s\\S]*)&quot;", dotAll: true)
            .map(decodeEntities)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if (bio?.isEmpty ?? true) { return nil }   // no usable bio → skip
        return TaggedAccount(handle: handle, name: name, bio: bio)
    }

    /// Parse "13K likes" / "1,234 comments" / "2.1M likes" from og:description.
    private static func count(in s: String, unit: String) -> Int? {
        guard let g = firstGroup(in: s, pattern: "([0-9][0-9.,]*\\s*[KMkm]?)\\s+\(unit)")
        else { return nil }
        let t = g.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)
        let mult: Double = t.lowercased().hasSuffix("k") ? 1_000
            : t.lowercased().hasSuffix("m") ? 1_000_000 : 1
        let num = Double(t.filter { "0123456789.".contains($0) }) ?? 0
        return Int(num * mult)
    }

    // MARK: - parsing

    private static func ogMeta(_ html: String, _ prop: String) -> String? {
        firstGroup(in: html, pattern: "<meta property=\"og:\(prop)\" content=\"([^\"]*)\"")
    }

    private static func extractCaption(_ html: String) -> String? {
        // og:title = `<author> on Instagram: "<caption>"`; og:description is the fallback.
        for prop in ["title", "description"] {
            guard let raw = ogMeta(html, prop) else { continue }
            let inner = firstGroup(in: raw, pattern: " on Instagram: ?&quot;([\\s\\S]*)&quot;",
                                   dotAll: true)
                ?? firstGroup(in: raw, pattern: ": ?&quot;([\\s\\S]*)&quot;", dotAll: true)
            let text = decodeEntities(inner ?? raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return nil
    }

    private static func hashtags(in caption: String) -> [String] {
        let re = try! NSRegularExpression(pattern: "#([\\p{L}\\p{N}_]+)")
        let range = NSRange(caption.startIndex..., in: caption)
        return re.matches(in: caption, range: range).compactMap {
            Range($0.range(at: 1), in: caption).map { String(caption[$0]) }
        }
    }

    private static func firstGroup(in s: String, pattern: String, dotAll: Bool = false) -> String? {
        let opts: NSRegularExpression.Options = dotAll ? [.dotMatchesLineSeparators] : []
        guard let re = try? NSRegularExpression(pattern: pattern, options: opts) else { return nil }
        let range = NSRange(s.startIndex..., in: s)
        guard let m = re.firstMatch(in: s, range: range),
              let r = Range(m.range(at: 1), in: s) else { return nil }
        return String(s[r])
    }

    private static func decodeEntities(_ s: String) -> String {
        var out = s
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
        // Numeric entities &#xNN; and &#NN;
        for (pattern, hex) in [("&#x([0-9A-Fa-f]+);", true), ("&#([0-9]+);", false)] {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let matches = re.matches(in: out, range: NSRange(out.startIndex..., in: out)).reversed()
            for m in matches {
                guard let whole = Range(m.range, in: out),
                      let g = Range(m.range(at: 1), in: out),
                      let code = UInt32(out[g], radix: hex ? 16 : 10),
                      let scalar = Unicode.Scalar(code) else { continue }
                out.replaceSubrange(whole, with: String(scalar))
            }
        }
        return out
    }
}
