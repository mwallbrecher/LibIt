// Per-user rate limit (spec §14): a bug can't run up the bill even solo.
// The global parse cache is the primary cost guard; this is the backstop.

import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

const LIMIT = Number(Deno.env.get("RATE_LIMIT_PER_MIN") ?? "30");

/** Returns true if the call is allowed, false if the per-minute window is exhausted. */
export async function allow(svc: SupabaseClient, userId: string): Promise<boolean> {
  // Fixed 1-minute window keyed by minute bucket.
  const windowStart = new Date(Math.floor(Date.now() / 60000) * 60000).toISOString();

  const { data, error } = await svc.rpc("bump_rate_limit", {
    p_user_id: userId,
    p_window_start: windowStart,
  });
  if (error) {
    // Fail open on limiter errors — don't block saves on a limiter outage.
    console.error("rate_limit error", error);
    return true;
  }
  return (data as number) <= LIMIT;
}
