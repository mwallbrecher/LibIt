// Deterministic place resolution (spec §11, §2.4). Extracted location STRINGS resolve to a
// canonical place_id + coords + admin hierarchy + details (rating/hours/photo). Aliases
// collapse in code, never in the LLM. Dedupes: two posts naming the same spot converge.
//
// VENUE NAMES need Places Text Search (Geocoding returns the city centroid for a bare name).
// Geocoding is the fallback for plain addresses.
//
// CRITICAL for search symmetry (§13): the SAME resolvePlace runs on the query at search time.

import { PLACES_KEY } from "./config.ts";
import { serviceClient } from "./db.ts";
import type { ExtractedEntry } from "./extract.ts";

export interface ResolvedPlace {
  place_id: string | null;
  name: string | null;
  lat: number | null;
  lng: number | null;
  neighborhood: string | null;
  city: string | null;
  admin_area: string | null;
  country: string | null;
  rating: number | null;
  rating_count: number | null;
  price_level: string | null;
  hours: string[] | null;
  maps_uri: string | null;
  photo_url: string | null;
  types: string[] | null; // Google Place types (rooftop_bar, park, …) — context signal
}

const EMPTY: ResolvedPlace = {
  place_id: null, name: null, lat: null, lng: null,
  neighborhood: null, city: null, admin_area: null, country: null,
  rating: null, rating_count: null, price_level: null, hours: null,
  maps_uri: null, photo_url: null, types: null,
};

/** Resolve one location string → canonical place. Places-first, Geocoding fallback.
 *  `enrich` (ingest only) also fetches a Google-hosted photo; skip it for search queries.
 *
 *  Lookup cache: an identical (normalized) string resolved before by ANY post/user returns
 *  straight from our DB — ZERO Google API calls (spec §15). */
export async function resolvePlace(str: string, enrich = false): Promise<ResolvedPlace> {
  const q = str?.trim();
  if (!q) return EMPTY;
  const norm = normalizeQuery(q);

  const cached = await cachedLookup(norm);
  if (cached) return cached; // hit → no API call

  const { place: fromPlaces, photoName } = await placesTextSearch(q);
  let place = EMPTY;
  if (fromPlaces.place_id) {
    // MATCH GATE (spec §17 — prefer no pin over a wrong one): reject a Places result whose
    // name doesn't resemble what we searched. Catches event/handle noise like
    // "Azure Day Party" → "Azure Lounge Restaurant" (one weak shared token → rejected).
    if (placeMatches(venueName(q), fromPlaces.name)) {
      place = fromPlaces;
    } else {
      console.warn(`place rejected: "${q}" -> "${fromPlaces.name}"`);
    }
  } else {
    place = await geocode(q); // no POI hit → maybe a plain street address
  }

  if (place.place_id) {
    if (enrich && photoName && Deno.env.get("PLACES_FETCH_PHOTOS") !== "false") {
      place.photo_url = (await existingPhoto(place.place_id)) ?? (await fetchPhotoUri(photoName));
    }
    await upsertPlace(place);
    await rememberLookup(norm, place.place_id); // cache the string → place_id mapping
  }
  return place;
}

/** Conservative normalization so variant phrasings of the SAME place collapse to one cache
 *  key: case, diacritics, punctuation, whitespace, "&"→"and", and the very common "nyc"→
 *  "new york". The venue name itself is preserved, so distinct places never merge.
 *    "Bar Cima, New York" | "Bar Cima NYC" | "bar  cima  new york" → "bar cima new york"
 *    "Café Lyria" → "cafe lyria" */
function normalizeQuery(s: string): string {
  return s
    .toLowerCase()
    .normalize("NFD").replace(/[̀-ͯ]/g, "") // strip diacritics
    .replace(/&/g, " and ")
    .replace(/\bnyc\b/g, "new york")
    .replace(/[^\p{L}\p{N}\s]/gu, " ")                // punctuation → space
    .replace(/\s+/g, " ")
    .trim();
}

// Reject a Places result below this name-overlap (0..1). Tunable via env. 0.5 keeps real
// matches ("Skylark Rooftop Bar" → "The Skylark") and drops noise ("Azure Day Party" →
// "Azure Lounge Restaurant").
const MATCH_MIN = Number(Deno.env.get("PLACE_MATCH_MIN") ?? "0.5");

/** The venue portion of a location_string (before the city): "Bar Cima, New York" → "Bar Cima". */
function venueName(s: string): string {
  return s.split(",")[0] ?? s;
}

// Words that signal an EVENT/party (not a fixed venue). If the query has one the result
// lacks, it's noise like "Azure Day Party" → "Azure Lounge Restaurant".
const EVENT_WORDS = new Set(["party", "parties", "series", "festival", "fest", "rave", "meetup", "event"]);

/** Does the Places result plausibly match what we searched for? */
function placeMatches(query: string, name: string | null): boolean {
  if (!name) return false;
  const q = tokenize(query), n = tokenize(name);
  for (const w of q) if (EVENT_WORDS.has(w) && !n.has(w)) return false; // event → wrong venue
  if (nameSimilarity(query, name) >= MATCH_MIN) return true;            // shared words
  if (acronymMatch(query, name)) return true;                          // "MoMA" → "Museum of Modern Art"
  return false;
}

/** Token-containment similarity: |shared| / |smaller set|. */
function nameSimilarity(a: string | null, b: string | null): number {
  const ta = tokenize(a), tb = tokenize(b);
  if (ta.size === 0 || tb.size === 0) return 0;
  let shared = 0;
  for (const t of ta) if (tb.has(t)) shared++;
  return shared / Math.min(ta.size, tb.size);
}

/** Single short query token whose letters are the initials of the result name. */
function acronymMatch(query: string, name: string | null): boolean {
  if (query.trim().split(/\s+/).length !== 1) return false;
  const q = query.toLowerCase().replace(/[^a-z0-9]/g, "");
  if (q.length < 2 || q.length > 6) return false;
  const initials = (name ?? "").toLowerCase().split(/[^\p{L}\p{N}]+/u)
    .filter(Boolean).map((w) => w[0]).join("");
  return initials.includes(q);
}

function tokenize(s: string | null): Set<string> {
  return new Set((s ?? "").toLowerCase().split(/[^\p{L}\p{N}]+/u).filter((t) => t.length > 1));
}

/** Return a resolved place straight from our DB if this string was resolved before. */
async function cachedLookup(norm: string): Promise<ResolvedPlace | null> {
  const svc = serviceClient();
  const { data: hit } = await svc.from("place_lookups")
    .select("place_id").eq("query", norm).maybeSingle();
  if (!hit?.place_id) return null;
  const { data: p } = await svc.from("places").select("*").eq("place_id", hit.place_id).maybeSingle();
  if (!p) return null;
  return {
    place_id: p.place_id, name: p.name, lat: p.lat, lng: p.lng,
    neighborhood: p.neighborhood, city: p.city, admin_area: p.admin_area, country: p.country,
    rating: p.rating, rating_count: p.rating_count, price_level: p.price_level,
    hours: p.hours, maps_uri: p.maps_uri, photo_url: p.photo_url, types: p.types,
  };
}

async function rememberLookup(norm: string, placeId: string): Promise<void> {
  const svc = serviceClient();
  await svc.from("place_lookups").upsert({ query: norm, place_id: placeId }, { onConflict: "query" });
}

/** Resolve every entry's location_string (ingest → enrich). Array parallel to `entries`. */
export async function resolveEntries(entries: ExtractedEntry[]): Promise<ResolvedPlace[]> {
  const cache = new Map<string, Promise<ResolvedPlace>>();
  return await Promise.all(entries.map((e) => {
    const key = (e.location_string ?? "").trim().toLowerCase();
    if (!key) return Promise.resolve(EMPTY);
    if (!cache.has(key)) cache.set(key, resolvePlace(e.location_string, true));
    return cache.get(key)!;
  }));
}

// ── Places API (New) Text Search — resolves business / POI names + details ──
async function placesTextSearch(q: string): Promise<{ place: ResolvedPlace; photoName: string | null }> {
  try {
    const res = await fetch("https://places.googleapis.com/v1/places:searchText", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-Goog-Api-Key": PLACES_KEY,
        "X-Goog-FieldMask": [
          "places.id", "places.displayName", "places.formattedAddress", "places.location",
          "places.addressComponents", "places.rating", "places.userRatingCount",
          "places.priceLevel", "places.regularOpeningHours.weekdayDescriptions",
          "places.googleMapsUri", "places.photos", "places.types",
        ].join(","),
      },
      body: JSON.stringify({ textQuery: q, maxResultCount: 1 }),
    });
    if (!res.ok) {
      console.warn(`places searchText ${res.status} for "${q}": ${await res.text()}`);
      return { place: EMPTY, photoName: null };
    }
    const data = await res.json();
    const p = data?.places?.[0];
    if (!p) return { place: EMPTY, photoName: null };
    return mapPlace(p);
  } catch (e) {
    console.warn("placesTextSearch failed", q, e);
    return { place: EMPTY, photoName: null };
  }
}

const DETAIL_FIELDS = [
  "id", "displayName", "formattedAddress", "location", "addressComponents", "rating",
  "userRatingCount", "priceLevel", "regularOpeningHours.weekdayDescriptions",
  "googleMapsUri", "photos", "types",
];

/** Map a Places API place object → our ResolvedPlace + the first photo's resource name. */
function mapPlace(p: Record<string, any>): { place: ResolvedPlace; photoName: string | null } {
  const comps = (p.addressComponents ?? []) as Array<{ longText: string; types: string[] }>;
  const by = (t: string) => comps.find((c) => c.types.includes(t))?.longText ?? null;
  const place: ResolvedPlace = {
    place_id: p.id ?? null,
    name: p.displayName?.text ?? p.formattedAddress ?? null,
    lat: p.location?.latitude ?? null,
    lng: p.location?.longitude ?? null,
    neighborhood: by("neighborhood") ?? by("sublocality") ?? null,
    city: by("locality") ?? by("postal_town") ?? null,
    admin_area: by("administrative_area_level_1") ?? null,
    country: by("country"),
    rating: p.rating ?? null,
    rating_count: p.userRatingCount ?? null,
    price_level: priceLevel(p.priceLevel),
    hours: p.regularOpeningHours?.weekdayDescriptions ?? null,
    maps_uri: p.googleMapsUri ?? null,
    photo_url: null,
    types: (p.types as string[] | undefined) ?? null,
  };
  return { place, photoName: p.photos?.[0]?.name ?? null };
}

export interface PlaceCandidate {
  place_id: string;
  name: string | null;
  address: string | null;
  rating: number | null;
  price_level: string | null;
}

/** Manual fix: search for candidate places the user can pick from. */
export async function searchCandidates(q: string, limit = 6): Promise<PlaceCandidate[]> {
  const res = await fetch("https://places.googleapis.com/v1/places:searchText", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "X-Goog-Api-Key": PLACES_KEY,
      "X-Goog-FieldMask":
        "places.id,places.displayName,places.formattedAddress,places.rating,places.priceLevel",
    },
    body: JSON.stringify({ textQuery: q, maxResultCount: limit }),
  });
  if (!res.ok) return [];
  const data = await res.json();
  return (data.places ?? []).map((p: Record<string, any>) => ({
    place_id: p.id,
    name: p.displayName?.text ?? null,
    address: p.formattedAddress ?? null,
    rating: p.rating ?? null,
    price_level: priceLevel(p.priceLevel),
  }));
}

/** Manual fix: resolve a chosen place_id to full details, cache it, return it. */
export async function resolveByPlaceId(placeId: string): Promise<ResolvedPlace> {
  const res = await fetch(`https://places.googleapis.com/v1/places/${placeId}`, {
    headers: { "X-Goog-Api-Key": PLACES_KEY, "X-Goog-FieldMask": DETAIL_FIELDS.join(",") },
  });
  if (!res.ok) return EMPTY;
  const { place, photoName } = mapPlace(await res.json());
  if (!place.place_id) return EMPTY;
  if (photoName && Deno.env.get("PLACES_FETCH_PHOTOS") !== "false") {
    place.photo_url = (await existingPhoto(place.place_id)) ?? (await fetchPhotoUri(photoName));
  }
  await upsertPlace(place);
  return place;
}

function priceLevel(v: string | undefined): string | null {
  switch (v) {
    case "PRICE_LEVEL_FREE": return "Free";
    case "PRICE_LEVEL_INEXPENSIVE": return "$";
    case "PRICE_LEVEL_MODERATE": return "$$";
    case "PRICE_LEVEL_EXPENSIVE": return "$$$";
    case "PRICE_LEVEL_VERY_EXPENSIVE": return "$$$$";
    default: return null;
  }
}

/** Photo media with skipHttpRedirect → a Google-hosted URL that carries NO API key (safe
 *  to store + serve to the client). */
async function fetchPhotoUri(photoName: string): Promise<string | null> {
  try {
    // 640px wide is plenty for our largest use (~200pt cards @3x) and roughly halves the
    // bytes vs the old 800px-tall fetch — faster loads, less data.
    const url = `https://places.googleapis.com/v1/${photoName}/media` +
      `?maxWidthPx=640&skipHttpRedirect=true&key=${PLACES_KEY}`;
    const res = await fetch(url);
    if (!res.ok) return null;
    const data = await res.json();
    return data.photoUri ?? null;
  } catch { return null; }
}

async function existingPhoto(placeId: string): Promise<string | null> {
  const svc = serviceClient();
  const { data } = await svc.from("places").select("photo_url").eq("place_id", placeId).maybeSingle();
  return data?.photo_url ?? null;
}

// ── Geocoding API fallback — good for plain addresses ──
async function geocode(q: string): Promise<ResolvedPlace> {
  const url = `https://maps.googleapis.com/maps/api/geocode/json?address=${
    encodeURIComponent(q)}&key=${PLACES_KEY}`;
  const res = await fetch(url);
  if (!res.ok) { console.warn(`geocode ${res.status} for "${q}"`); return EMPTY; }
  const data = await res.json();
  const hit = data?.results?.[0];
  if (!hit) return EMPTY;

  const comps = (hit.address_components ?? []) as Array<{ long_name: string; types: string[] }>;
  const by = (t: string) => comps.find((c) => c.types.includes(t))?.long_name ?? null;
  const loc = (hit.geometry as { location?: { lat: number; lng: number } })?.location;
  return {
    ...EMPTY,
    place_id: (hit.place_id as string) ?? null,
    name: (hit.formatted_address as string) ?? null,
    lat: loc?.lat ?? null,
    lng: loc?.lng ?? null,
    neighborhood: by("neighborhood") ?? by("sublocality") ?? null,
    city: by("locality") ?? by("postal_town") ?? null,
    admin_area: by("administrative_area_level_1") ?? null,
    country: by("country"),
  };
}

/** Resolve a street ADDRESS — no name gate (an address won't match the venue's display
 *  name). Used for the tagged-account fallback, where a bio supplies the address. */
export async function resolveAddress(addr: string): Promise<ResolvedPlace> {
  const q = addr?.trim();
  if (!q) return EMPTY;
  const { place: fromPlaces, photoName } = await placesTextSearch(q);
  const place = fromPlaces.place_id ? fromPlaces : await geocode(q);
  if (place.place_id) {
    if (photoName && Deno.env.get("PLACES_FETCH_PHOTOS") !== "false") {
      place.photo_url = (await existingPhoto(place.place_id)) ?? (await fetchPhotoUri(photoName));
    }
    await upsertPlace(place);
  }
  return place;
}

/** Pull a street address from a profile bio: a 📍 line, else a street-address pattern. */
export function extractAddress(bio: string): string | null {
  const pin = bio.match(/📍\s*([^\n📍]+)/);
  if (pin) return pin[1].trim();
  const street = bio.match(
    /\d{1,5}\s+[A-Za-z.][\w.]+(?:\s+[A-Za-z.]+){0,3}\s+(?:st|street|ave|avenue|blvd|boulevard|rd|road|dr|drive|ln|lane|way|pl|place|sq|square)\b[^\n]*/i,
  );
  return street ? street[0].trim() : null;
}

async function upsertPlace(p: ResolvedPlace): Promise<void> {
  const svc = serviceClient();
  const geom = p.lat != null && p.lng != null ? `SRID=4326;POINT(${p.lng} ${p.lat})` : null;
  // Don't overwrite an existing photo with null (search resolves don't fetch photos).
  const row: Record<string, unknown> = {
    place_id: p.place_id, name: p.name, lat: p.lat, lng: p.lng,
    neighborhood: p.neighborhood, city: p.city, admin_area: p.admin_area, country: p.country,
    rating: p.rating, rating_count: p.rating_count, price_level: p.price_level,
    hours: p.hours, maps_uri: p.maps_uri, types: p.types, geom,
  };
  if (p.photo_url) row.photo_url = p.photo_url;
  const { error } = await svc.from("places").upsert(row, { onConflict: "place_id" });
  if (error) console.error("places upsert", error);
}
