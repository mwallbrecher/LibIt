// Embedding + indexing (spec §12).
//
// Embed the ENRICHED, geo-augmented text — NOT the raw caption (§17 anti-pattern).
// embed_text = media_summary + item_type + title + RESOLVED geo terms + key facets.
// Putting resolved place/city names INTO embed_text is what lets the vector carry geography.
// Model is multilingual (EMBED) so a DE query matches EN content (§12).

import { EMBED_DIM, GEMINI_KEY, MODELS } from "./config.ts";
import type { ExtractResult, ExtractedEntry } from "./extract.ts";
import type { ResolvedPlace } from "./places.ts";

export interface EntryRow {
  place_id: string | null;
  domain: string;
  item_type: string;
  title: string;
  note: string | null;
  facets: Record<string, unknown>;
  search_context: string[];
  emoji: string | null;
  specificity: string;
  confidence: number;
  embed_text: string;
  embedding: string; // pgvector text format: "[f1,f2,…]"
}

// Deterministic Google-Place-type → situation terms. FREE fallback context: even when the
// caption said nothing, a rooftop bar should surface for "sunset drinks". Keep it small —
// the AI's search_context carries the caption-specific nuance; this covers the place itself.
const TYPE_CONTEXT: Record<string, string> = {
  rooftop_bar: "sunset drinks, evening, skyline view, warm summer night",
  bar: "drinks, nightlife, evening out",
  night_club: "nightlife, party, late night",
  cafe: "coffee, breakfast, work-friendly, rainy day",
  coffee_shop: "coffee, breakfast, work-friendly, rainy day",
  bakery: "breakfast, pastries, sweet treat",
  restaurant: "dinner, lunch, eating out",
  park: "outdoors, picnic, sunny day, relaxing, walk",
  swimming_pool: "swimming, hot weather, cooling off, summer",
  beach: "swimming, hot weather, sunbathing, summer",
  museum: "culture, rainy day activity, art",
  art_gallery: "culture, rainy day activity, art",
  tourist_attraction: "sightseeing, must-see",
  hiking_area: "hiking, outdoors, active day",
  spa: "relaxing, wellness, self-care",
  hotel: "stay, accommodation",
  shopping_mall: "shopping, rainy day activity",
  ice_cream_shop: "ice cream, hot weather, sweet treat, summer",
  amusement_park: "fun day out, family activity",
  viewpoint: "view, sunset, photo spot",
};

/** Situation terms derived from Google Place types (deterministic, no API/AI cost). */
export function typeContext(types: string[] | null): string {
  if (!types) return "";
  const seen = new Set<string>();
  for (const t of types) {
    const terms = TYPE_CONTEXT[t];
    if (terms) for (const term of terms.split(", ")) seen.add(term);
  }
  return [...seen].join(", ");
}

/** Compose the exact text we embed for one entry: clean, dense, geo- AND situation-aware.
 *  search_context (AI retrieval hooks) + type terms are what make "hot weather" find the
 *  Munich swimming spot and "sundown" find the rooftop bar. */
export function buildEmbedText(
  summary: string,
  e: ExtractedEntry,
  place: ResolvedPlace,
): string {
  const geo = [place.name, place.neighborhood, place.city, place.admin_area, place.country]
    .filter(Boolean).join(", ");
  const facetWords = Object.values(e.facets ?? {}).filter((v) => typeof v === "string").join(", ");
  const hooks = (e.search_context ?? []).join(", ");
  const typeTerms = typeContext(place.types);
  return [summary, e.item_type, e.title, geo, facetWords, hooks, typeTerms]
    .filter((s) => s && String(s).trim()).join(" — ");
}

/** Build embed_text + embeddings for every entry; returns insert-ready rows. */
export async function embedEntries(
  result: ExtractResult,
  resolved: ResolvedPlace[],
): Promise<EntryRow[]> {
  const texts = result.entries.map((e, i) => buildEmbedText(result.media_summary, e, resolved[i]));
  const vectors = await embedBatch(texts, "RETRIEVAL_DOCUMENT");

  return result.entries.map((e, i) => ({
    place_id: resolved[i]?.place_id ?? null,
    domain: e.domain,
    item_type: e.item_type,
    title: e.title,
    note: e.note ?? null,
    facets: e.facets ?? {},
    search_context: e.search_context ?? [],
    emoji: e.emoji ?? null,
    specificity: e.specificity,
    confidence: e.confidence,
    embed_text: texts[i],
    embedding: toVector(vectors[i]),
  }));
}

/** Embed a search query (symmetry — same model, query task type). */
export async function embedQuery(q: string): Promise<string> {
  const [v] = await embedBatch([q], "RETRIEVAL_QUERY");
  return toVector(v);
}

// --- Gemini embedding API ---

async function embedBatch(texts: string[], taskType: string): Promise<number[][]> {
  if (texts.length === 0) return [];
  const model = MODELS.EMBED;
  const endpoint =
    `https://generativelanguage.googleapis.com/v1beta/models/${model}:batchEmbedContents?key=${GEMINI_KEY}`;

  const res = await fetch(endpoint, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      requests: texts.map((t) => ({
        model: `models/${model}`,
        content: { parts: [{ text: t }] },
        taskType,
        outputDimensionality: EMBED_DIM,
      })),
    }),
  });
  if (!res.ok) throw new Error(`embed ${model} ${res.status}: ${await res.text()}`);
  const data = await res.json();
  return (data.embeddings as Array<{ values: number[] }>).map((e) => e.values);
}

function toVector(values: number[]): string {
  return `[${values.join(",")}]`;
}
