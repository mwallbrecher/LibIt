// Extraction — ONE Gemini call with a FORCED JSON schema, identical contract on every
// tier (spec §10). The model emits `location_string` for the geocoder; it never invents
// place_id/coords (that's deterministic, §11). One post may yield multiple entries.

import { GEMINI_KEY, MODELS, type Tier } from "./config.ts";
import { PRECEDENCE_RULE, renderContext, type SignalBundle } from "./signals.ts";
import { frameToBase64 } from "./media.ts";

export type Specificity = "venue" | "neighborhood" | "city" | "unknown";

export interface ExtractedEntry {
  domain: string;
  item_type: string;
  title: string;
  location_string: string; // for the geocoder (§11), NOT a place_id
  specificity: Specificity;
  note: string;
  facets: Record<string, unknown>;
  search_context: string[]; // retrieval hooks: situations/needs this spot answers
  emoji: string;            // single most-fitting icon for this spot
  confidence: number;
}

export interface ExtractResult {
  post_title: string; // headline for the whole post ("5 Hidden NYC Sunset Spots")
  media_summary: string;
  entries: ExtractedEntry[];
}

export type Mode = "TEXT_ONLY" | "IMAGE" | "IMAGE_FRAMES";

export interface ExtractPlan {
  tier: Tier;
  mode: Mode;
  frames: number;
}

// Gemini responseSchema (OpenAPI subset) — guarantees the shape regardless of tier.
const RESPONSE_SCHEMA = {
  type: "OBJECT",
  properties: {
    post_title: { type: "STRING" },
    media_summary: { type: "STRING" },
    entries: {
      type: "ARRAY",
      items: {
        type: "OBJECT",
        properties: {
          domain: { type: "STRING" },
          item_type: { type: "STRING" },
          title: { type: "STRING" },
          location_string: { type: "STRING" },
          specificity: { type: "STRING", enum: ["venue", "neighborhood", "city", "unknown"] },
          note: { type: "STRING" },
          facets: { type: "OBJECT" },
          search_context: { type: "ARRAY", items: { type: "STRING" } },
          emoji: { type: "STRING" },
          confidence: { type: "NUMBER" },
        },
        required: ["domain", "item_type", "title", "location_string", "specificity",
          "search_context", "emoji", "confidence"],
      },
    },
  },
  required: ["post_title", "media_summary", "entries"],
};

const SYSTEM = `You extract structured, searchable entries from an Instagram post for a
personal travel/food/recipe archive. Output STRICT JSON matching the schema.

Rules:
- "post_title": a short headline for the WHOLE post (3-7 words), factual but appealing,
  derived from the caption's context — e.g. "5 Hidden NYC Sunset Spots", "Munich Swimming
  Spots for Hot Days", "Cozy Ramen in Kreuzberg". NOT just a venue name, no emojis,
  no hashtags, no clickbait ("You won't believe…").
- ${PRECEDENCE_RULE}
- "domain": the content CATEGORY, one of: food | drink | travel | recipe | shopping |
  activity | other. It is NOT a website name — never output "instagram".
- A single post may describe MULTIPLE spots (a multi-stop Reel) → emit one entry each.
- Entries are SPECIFIC places to visit (a venue, viewpoint, park, bar, restaurant, POI).
  Do NOT emit a standalone entry for a city, region, or country (e.g. "New York", "NYC",
  "Munich") when the post names specific venues — the city is already captured per venue.
  Only emit a city-level entry if the post is about a city as a whole with no specific spots.
- If an item is an EVENT, party, recurring series, or just an @handle with no clear physical
  venue, set "specificity" to "unknown" — give your best location_string, but it's fine if it
  doesn't resolve to a real place (better that than guessing the wrong venue).
- "media_summary": a clean, dense description. NO emojis, NO hashtags, NO call-to-action
  ("save this!", "follow for more"). This becomes the basis for search embeddings.
- A TAGGED_ACCOUNTS bio often contains the venue's exact address or neighborhood — use it to
  build a precise location_string for that spot (it's usually the most authoritative signal).
- "location_string": a searchable string = venue name + its city/area, so a bare name still
  resolves ("Bar Cima, New York" — NOT just "Bar Cima"; "Hunter's Point South Park, Long
  Island City, Queens, New York"). Do NOT invent IDs or coordinates — resolved later.
- "specificity": venue | neighborhood | city | unknown. Be honest: if you only know the
  city, say "city". NEVER hallucinate a specific venue.
- "facets": small flat object of useful tags. Prefer these keys when they apply:
  cuisine, subtype, vibe, occasion, season, time_of_day, weather_fit, budget.
- "search_context": 6-12 SHORT retrieval phrases — imagine what someone would TYPE into
  search when this exact spot is the answer they want. Cover:
  * situations & needs ("hot weather", "cool off swimming", "rainy day activity",
    "date night", "cheap eats", "work-friendly cafe")
  * time/weather/season fit ("sunset drinks", "summer evening", "winter cozy")
  * synonyms & vibe words ("urban surfing", "hidden gem", "skyline view")
  Give phrases in BOTH English and German when natural ("hot weather", "heisses Wetter").
  Derive them from the caption's context first; if the caption is thin, derive from what
  the place IS (a rooftop bar → sunset, evening drinks, views). No hashtags, no emojis.
- "emoji": ONE emoji that best fits this specific spot. Pick the closest from:
  🍽️ restaurant · 🍸 cocktail bar · 🍺 pub/beer · ☕ cafe · 🥐 bakery · 🍦 ice cream ·
  🍕 pizza · 🍜 ramen/asian · 🌮 street food · 🌇 rooftop/sunset spot · 🍹 beach bar ·
  🪩 club/nightlife · 🎨 museum/gallery · 🏛️ landmark/monument · 🌳 park/garden · 🏖️ beach ·
  🏊 pool/swimming · 🥾 hiking/nature · 🎡 attraction/fun · 🛍️ shopping · 🏨 hotel ·
  🌉 bridge/viewpoint · 🎭 theater · 🎶 live music · 🕌 religious site · ⛰️ mountain ·
  🚡 cable car/tram · 🌊 waterfront · 🏙️ skyline view · ✨ other. Use exactly one emoji.
- "confidence": 0..1, your calibrated certainty for that entry.`;

/** Build Gemini `parts` from the plan + signals. Frames (URL/data/base64) → inline base64. */
async function buildParts(plan: ExtractPlan, signals: SignalBundle): Promise<unknown[]> {
  const parts: unknown[] = [{ text: `${SYSTEM}\n\n--- SIGNALS ---\n${renderContext(signals)}` }];
  if (plan.mode !== "TEXT_ONLY") {
    // Fall back to the thumbnail when no frames were pulled (cheap single-image path).
    const sources = signals.frames.length ? signals.frames
      : signals.thumbnailUrl ? [signals.thumbnailUrl] : [];
    for (const src of sources.slice(0, Math.max(1, plan.frames))) {
      const b64 = await frameToBase64(src);
      if (b64) parts.push({ inline_data: { mime_type: "image/jpeg", data: b64 } });
    }
  }
  return parts;
}

/** The single paid model call. Returns parsed JSON or throws on transport/format failure. */
export async function extract(plan: ExtractPlan, signals: SignalBundle): Promise<ExtractResult> {
  const model = MODELS[plan.tier];
  const endpoint =
    `https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent?key=${GEMINI_KEY}`;

  const res = await fetch(endpoint, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      contents: [{ role: "user", parts: await buildParts(plan, signals) }],
      generationConfig: {
        responseMimeType: "application/json",
        responseSchema: RESPONSE_SCHEMA,
        temperature: 0.2,
      },
    }),
  });

  if (!res.ok) {
    throw new Error(`gemini ${model} ${res.status}: ${await res.text()}`);
  }
  const data = await res.json();
  const text = data?.candidates?.[0]?.content?.parts?.[0]?.text;
  if (!text) throw new Error("gemini: empty candidate");
  return JSON.parse(text) as ExtractResult; // forced-JSON, but caller's gate re-checks (§9c)
}
