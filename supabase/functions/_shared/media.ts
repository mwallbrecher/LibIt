// Image helpers for vision tiers. Gemini inline_data wants raw base64 (no data: prefix).

/** Fetch an image URL → base64 string, or null on failure. */
export async function urlToBase64(url: string): Promise<string | null> {
  try {
    const res = await fetch(url);
    if (!res.ok) return null;
    const buf = new Uint8Array(await res.arrayBuffer());
    let bin = "";
    for (let i = 0; i < buf.length; i++) bin += String.fromCharCode(buf[i]);
    return btoa(bin);
  } catch (e) {
    console.warn("urlToBase64 failed", url, e);
    return null;
  }
}

/** Normalise a frame value (https URL or data: URL) to bare base64 for Gemini. */
export async function frameToBase64(frame: string): Promise<string | null> {
  if (frame.startsWith("data:")) return frame.split(",", 2)[1] ?? null;
  if (frame.startsWith("http")) return urlToBase64(frame);
  return frame; // already bare base64
}
