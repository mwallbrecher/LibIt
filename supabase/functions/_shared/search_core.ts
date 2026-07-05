// Hybrid search core (spec §13). The key idea: run the SAME place resolution on the QUERY
// that ingest runs on posts. That symmetry — not embeddings — is what connects a query like
// "Eisbachwelle" to geographically-related Munich content that never names the word.

import { GEMINI_KEY, GEO_RADIUS_M, MODELS } from "./config.ts";
import { serviceClient } from "./db.ts";
import { resolvePlace, type ResolvedPlace } from "./places.ts";
import { embedQuery } from "./embed.ts";

export interface SearchHit {
  id: string;
  shortcode: string;
  place_id: string | null;
  domain: string | null;
  item_type: string | null;
  title: string | null;
  note: string | null;
  facets: Record<string, unknown> | null;
  specificity: string | null;
  confidence: number | null;
  score: number;
}

export async function search(q: string, limit = 30): Promise<SearchHit[]> {
  // 1. Resolve the query geographically (same Places API as ingest).
  let geo = await resolvePlace(q);

  // 1b. Geocoder-miss fallback: the geocoder may not know a POI ("Eisbachwelle").
  //     One tiny LLM step maps it to a city, then we geocode the city (§13).
  if (!geo.place_id) {
    const cityGuess = await poiToCity(q);
    if (cityGuess) geo = await resolvePlace(cityGuess);
  }

  // 2. Embed the query (symmetry: same multilingual model as ingest).
  const embedding = await embedQuery(q);

  // 3. Fused lexical + vector + geo ranking, in one SQL round-trip.
  const svc = serviceClient();
  const { data, error } = await svc.rpc("hybrid_search", {
    p_query: q,
    p_embedding: embedding,
    p_city: geo.city,
    p_lng: geo.lng,
    p_lat: geo.lat,
    p_radius: GEO_RADIUS_M,
    p_limit: limit,
  });
  if (error) throw new Error(`hybrid_search: ${error.message}`);
  return (data ?? []) as SearchHit[];
}

/** Tiny LLM step: "Eisbachwelle" → "Munich". Returns a geocodable city/place, or null. */
async function poiToCity(q: string): Promise<string | null> {
  const endpoint =
    `https://generativelanguage.googleapis.com/v1beta/models/${MODELS.FLASH_LITE}:generateContent?key=${GEMINI_KEY}`;
  const res = await fetch(endpoint, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      contents: [{
        role: "user",
        parts: [{
          text:
            `The search term "${q}" may be a point of interest, landmark, or local nickname. ` +
            `If you recognise it, return ONLY the city (and country) it is in, e.g. "Munich, Germany". ` +
            `If you do not recognise it as a place, return exactly "UNKNOWN".`,
        }],
      }],
      generationConfig: { temperature: 0, maxOutputTokens: 20 },
    }),
  });
  if (!res.ok) return null;
  const data = await res.json();
  const text = (data?.candidates?.[0]?.content?.parts?.[0]?.text ?? "").trim();
  return !text || text.toUpperCase().includes("UNKNOWN") ? null : text;
}

export type { ResolvedPlace };
