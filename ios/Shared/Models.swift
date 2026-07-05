import Foundation

/// Response from POST /save.
struct SaveResponse: Codable {
    let shortcode: String
    let cacheHit: Bool
    let enqueued: Bool
    let parsed: Bool

    enum CodingKeys: String, CodingKey {
        case shortcode
        case cacheHit = "cache_hit"
        case enqueued
        case parsed
    }
}

/// Response from POST /search.
struct SearchResponse: Codable {
    let q: String
    let hits: [Entry]
}

/// A candidate place returned by POST /place (action: search).
struct PlaceCandidate: Codable, Identifiable {
    let place_id: String
    let name: String?
    let address: String?
    let rating: Double?
    let price_level: String?
    var id: String { place_id }
}

struct PlaceSearchResponse: Codable { let candidates: [PlaceCandidate] }

/// A browse/search unit (subset of the `entries` table, spec §4).
struct Entry: Codable, Identifiable {
    let id: String
    let shortcode: String
    let domain: String?
    let itemType: String?
    let title: String?
    let note: String?
    let specificity: String?

    enum CodingKeys: String, CodingKey {
        case id, shortcode, domain, title, note, specificity
        case itemType = "item_type"
    }
}

/// Local optimistic state for a just-shared post before the worker finishes (spec §5.5, §7).
struct PendingSave: Codable, Identifiable {
    var id: String { shortcode }
    let shortcode: String
    let sourceURL: String
    let savedAt: Date
}
