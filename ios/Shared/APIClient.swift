import Foundation

/// Talks to OUR backend only (spec §14, §17). Used by both the app and the extension.
/// Auth is the user's Supabase JWT read from the shared Keychain.
struct APIClient {
    enum APIError: Error { case noToken, badStatus(Int), decoding }

    /// POST /save (spec §5). Includes the on-device OG fetch so the backend never has to
    /// scrape Instagram from its (blocked) datacenter IP.
    static func save(sourceURL: String,
                     og: InstagramOG.Result? = nil,
                     collection: String? = nil) async throws -> SaveResponse {
        guard let token = await AppAuth.token() else { throw APIError.noToken }

        var req = URLRequest(url: AppConfig.backendBaseURL.appendingPathComponent("save"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = ["source_url": sourceURL]
        if let collection { payload["collection"] = collection }
        if let og {
            if let c = og.caption { payload["caption"] = c }
            if !og.hashtags.isEmpty { payload["hashtags"] = og.hashtags }
            if let t = og.thumbnailURL { payload["thumbnail_url"] = t }
            if let m = og.mediaType { payload["media_type"] = m }
            if let l = og.likes { payload["likes_count"] = l }
            if let c = og.comments { payload["comments_count"] = c }
            if !og.tagged.isEmpty {
                payload["tagged"] = og.tagged.map {
                    ["handle": $0.handle, "name": $0.name ?? "", "bio": $0.bio ?? ""]
                }
            }
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, resp) = try await AppAuth.apiSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError.badStatus((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        do {
            return try JSONDecoder().decode(SaveResponse.self, from: data)
        } catch {
            throw APIError.decoding
        }
    }

    /// POST /search — hybrid lexical + vector + geo (spec §13).
    static func search(q: String, limit: Int = 30) async throws -> [Entry] {
        guard let token = await AppAuth.token() else { throw APIError.noToken }

        var req = URLRequest(url: AppConfig.backendBaseURL.appendingPathComponent("search"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["q": q, "limit": limit])

        let (data, resp) = try await AppAuth.apiSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError.badStatus((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        do {
            return try JSONDecoder().decode(SearchResponse.self, from: data).hits
        } catch {
            throw APIError.decoding
        }
    }

    /// POST /place — search candidate places for a manual location fix.
    static func placeSearch(_ q: String) async throws -> [PlaceCandidate] {
        let data = try await postPlace(["action": "search", "q": q])
        return (try? JSONDecoder().decode(PlaceSearchResponse.self, from: data))?.candidates ?? []
    }

    /// POST /place — apply a fix: point an entry at the chosen place (global correction).
    static func fixEntry(entryId: String, placeId: String) async throws {
        _ = try await postPlace(["action": "fix", "entry_id": entryId, "place_id": placeId])
    }

    /// POST /place (action: tagged) — fallback: resolve a post's unresolved spots from
    /// tagged-account bios. Returns how many spots got resolved.
    static func enrichTagged(shortcode: String, tagged: [InstagramOG.TaggedAccount]) async throws -> Int {
        let payload: [String: Any] = [
            "action": "tagged", "shortcode": shortcode,
            "tagged": tagged.map { ["handle": $0.handle, "name": $0.name ?? "", "bio": $0.bio ?? ""] },
        ]
        let data = try await postPlace(payload)
        return (try? JSONDecoder().decode([String: Int].self, from: data))?["resolved"] ?? 0
    }

    /// Retry a failed/stuck save — resets it and re-enqueues.
    static func retrySave(shortcode: String) async throws {
        _ = try await postPlace(["action": "retry", "shortcode": shortcode])
    }

    /// Manually attach a chosen place to a post that couldn't be resolved.
    static func manualPlace(shortcode: String, placeId: String, title: String) async throws {
        _ = try await postPlace(["action": "manual", "shortcode": shortcode,
                                 "place_id": placeId, "title": title])
    }

    /// Fetch the worker's processing log for a post (arbitrary JSON detail per step).
    static func jobLogs(shortcode: String) async -> [[String: Any]] {
        guard let token = await AppAuth.token(),
              var comps = URLComponents(
                url: AppConfig.supabaseURL.appendingPathComponent("rest/v1/job_logs"),
                resolvingAgainstBaseURL: false)
        else { return [] }
        comps.queryItems = [
            .init(name: "shortcode", value: "eq.\(shortcode)"),
            .init(name: "order", value: "created_at.asc"),
            .init(name: "select", value: "id,step,detail,created_at"),
        ]
        guard let url = comps.url else { return [] }
        var req = URLRequest(url: url)
        req.setValue(AppConfig.supabaseAnonKey, forHTTPHeaderField: "apikey")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, _) = try? await AppAuth.apiSession.data(for: req),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return arr
    }

    private static func postPlace(_ payload: [String: Any]) async throws -> Data {
        guard let token = await AppAuth.token() else { throw APIError.noToken }
        var req = URLRequest(url: AppConfig.backendBaseURL.appendingPathComponent("place"))
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await AppAuth.apiSession.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError.badStatus((resp as? HTTPURLResponse)?.statusCode ?? -1)
        }
        return data
    }
}
