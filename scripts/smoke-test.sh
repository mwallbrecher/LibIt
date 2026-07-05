#!/usr/bin/env bash
# End-to-end smoke test against the DEPLOYED cloud project (spec §16 acceptance path).
#   Usage:  ./scripts/smoke-test.sh "https://www.instagram.com/reel/REAL_CODE/"
#
# Does: create a confirmed test user (admin API) → sign in → /save → /worker → /search.
# Reads keys from .env. Costs a real Gemini + Google Places call when the worker runs.

set -euo pipefail
cd "$(dirname "$0")/.."

# --- config ---
BASE="${SUPABASE_BASE:-https://zmcqrwchcghmwfozdxqu.supabase.co}"
REEL_URL="${1:?Pass a real Instagram reel/post URL as arg 1}"
EMAIL="${SMOKE_EMAIL:-smoke@libit.test}"
PASSWORD="${SMOKE_PASSWORD:-Password123!}"

# --- load keys from .env (no export needed elsewhere) ---
ANON="$(grep -E '^SUPABASE_ANON_KEY=' .env | cut -d= -f2-)"
SERVICE="$(grep -E '^SUPABASE_SERVICE_ROLE_KEY=' .env | cut -d= -f2-)"
[ -n "$ANON" ] && [ -n "$SERVICE" ] || { echo "Missing keys in .env"; exit 1; }

AUTH="$BASE/auth/v1"
FN="$BASE/functions/v1"

echo "1) Ensure a confirmed test user exists ..."
curl -s -X POST "$AUTH/admin/users" \
  -H "apikey: $SERVICE" -H "Authorization: Bearer $SERVICE" \
  -H "Content-Type: application/json" \
  -d "{\"email\":\"$EMAIL\",\"password\":\"$PASSWORD\",\"email_confirm\":true}" \
  | jq -r '.id // .msg // .error_description // "ok (may already exist)"'

echo "2) Sign in → JWT ..."
JWT="$(curl -s -X POST "$AUTH/token?grant_type=password" \
  -H "apikey: $ANON" -H "Content-Type: application/json" \
  -d "{\"email\":\"$EMAIL\",\"password\":\"$PASSWORD\"}" | jq -r '.access_token')"
[ "$JWT" != "null" ] && [ -n "$JWT" ] || { echo "  ✗ no JWT — check Auth settings"; exit 1; }
echo "  ✓ got JWT"

echo "3) POST /save ..."
curl -s -X POST "$FN/save" \
  -H "apikey: $ANON" -H "Authorization: Bearer $JWT" -H "Content-Type: application/json" \
  -d "{\"source_url\":\"$REEL_URL\"}" | jq .

echo "4) POST /worker (drain queue: fetch → route → extract → resolve → embed) ..."
curl -s -X POST "$FN/worker" -H "apikey: $ANON" | jq .

echo "5) Inspect the parsed entries ..."
SHORTCODE="$(echo "$REEL_URL" | grep -oE '(reel|reels|p|tv)/[A-Za-z0-9_-]+' | cut -d/ -f2)"
echo "   shortcode=$SHORTCODE — check Studio → entries, or run a /search below."

echo "6) POST /search 'Eisbachwelle' (the §13 symmetry test) ..."
curl -s -X POST "$FN/search" \
  -H "apikey: $ANON" -H "Authorization: Bearer $JWT" -H "Content-Type: application/json" \
  -d '{"q":"Eisbachwelle"}' | jq '.hits | length as $n | {results: $n, top: .[0]}'

echo "Done. Re-run /save on the SAME url → should report cache_hit:true (zero AI)."
