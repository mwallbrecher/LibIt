// Supabase client factories.
//   - serviceClient(): bypasses RLS — used by the worker to write posts/entries/places (§14).
//   - userClient(req): scoped to the caller's JWT — RLS applies, used for `saves` (§14).

import { createClient, type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

const URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;

export function serviceClient(): SupabaseClient {
  return createClient(URL, SERVICE_KEY, { auth: { persistSession: false } });
}

/** Client that runs as the authenticated caller (RLS enforced). */
export function userClient(req: Request): SupabaseClient {
  const authorization = req.headers.get("Authorization") ?? "";
  return createClient(URL, ANON_KEY, {
    auth: { persistSession: false },
    global: { headers: { authorization } },
  });
}

/** Resolve the caller's user id from their JWT, or null if unauthenticated. */
export async function getUserId(req: Request): Promise<string | null> {
  // Pass the bearer token explicitly — getUser() with no arg reads the (absent) session,
  // not the Authorization header, so it would always return null here.
  const token = (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "").trim();
  if (!token) return null;
  const supa = createClient(URL, ANON_KEY, { auth: { persistSession: false } });
  const { data, error } = await supa.auth.getUser(token);
  if (error || !data.user) return null;
  return data.user.id;
}
