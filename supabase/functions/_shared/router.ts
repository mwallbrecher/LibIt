// Model router — pre-decision + two-axis single-shot escalation (spec §9). The centerpiece.
//
// Goal: make the FIRST paid call the RIGHT call. Never staircase Flash-Lite→Flash→Pro.
//   §9a preRoute (deterministic, ~free) picks tier/mode/frames from cheap signals.
//   §9b run extraction once.
//   §9c quality gate.
//   §9d escalate AT MOST ONCE on the correct axis (more-signal OR bigger-model).
// Hard cap: 2 paid model calls per item, ever (§2.5).

import { CONFIDENCE_THRESHOLD, MAX_PAID_CALLS } from "./config.ts";
import {
  addExpensive,
  hasExplicitPlace,
  hasNoText,
  type SignalBundle,
} from "./signals.ts";
import { extract, type ExtractPlan, type ExtractResult } from "./extract.ts";
import type { IGFetcher } from "./ig_fetcher.ts";

export type GateReason =
  | "PASS"
  | "FORMAT"
  | "LOCATION_UNRESOLVED"
  | "LOW_CONFIDENCE"
  | "NO_ENTITIES";

type Axis = "ADD_SIGNAL" | "REPAIR" | "BIGGER_MODEL";

export interface RouterOutcome {
  result: ExtractResult | null;
  plan: ExtractPlan;
  callsUsed: number;
  gateReason: GateReason;
  bestEffort: boolean; // true → persist honestly + flag for optional manual fix (§9d)
}

// ── §9a Pre-router: decide tier/mode/frames from cheap signals, before any paid call ──
export function preRoute(s: SignalBundle): ExtractPlan {
  // Text alone resolves it → cheapest path, often NO vision at all.
  if (hasExplicitPlace(s)) return { tier: "FLASH_LITE", mode: "TEXT_ONLY", frames: 0 };

  // No usable text anywhere → info must be purely visual / landmark recognition →
  // skip the cheap tiers entirely and go straight to Pro (§9a).
  if (hasNoText(s)) return { tier: "PRO", mode: "IMAGE_FRAMES", frames: 3 };

  // Some text, but not an explicit place → cheap vision on a single still.
  if (s.mediaType === "image" || s.thumbnailUrl) {
    return { tier: "FLASH_LITE", mode: "IMAGE", frames: 1 };
  }
  return { tier: "FLASH_LITE", mode: "TEXT_ONLY", frames: 0 };
}

// ── §9c Quality gate ──
export function gate(result: ExtractResult, s: SignalBundle): GateReason {
  if (!result || !Array.isArray(result.entries)) return "FORMAT";
  if (result.entries.length === 0) return "NO_ENTITIES";
  if (s.hasLocationIntent && result.entries.every((e) => e.specificity === "unknown")) {
    return "LOCATION_UNRESOLVED";
  }
  const maxConf = Math.max(...result.entries.map((e) => e.confidence ?? 0));
  if (maxConf < CONFIDENCE_THRESHOLD) return "LOW_CONFIDENCE";
  return "PASS";
}

// ── §9d Pick the AXIS, not the next rung ──
function pickAxis(reason: GateReason, s: SignalBundle): Axis {
  switch (reason) {
    case "LOCATION_UNRESOLVED":
      return "ADD_SIGNAL"; // info was missing from input, not too hard
    case "FORMAT":
      return "REPAIR"; // re-run same tier with strict/repair
    default: // LOW_CONFIDENCE | NO_ENTITIES on visual content
      return "BIGGER_MODEL";
  }
}

// ── Orchestrator: preRoute → extract → gate → (single-shot escalate) ──
export async function route(sInit: SignalBundle, fetcher: IGFetcher): Promise<RouterOutcome> {
  const plan = preRoute(sInit);
  let s = sInit;
  let calls = 0;

  // Pure-visual up front (PRO IMAGE_FRAMES): sample frames BEFORE the first paid call.
  // Frame sampling is a fetch, not a model call — it doesn't count against the 2-call cap.
  if (plan.mode === "IMAGE_FRAMES" && s.frames.length === 0) {
    const extra = await fetcher.fetchExpensive(s.shortcode, plan.frames);
    s = addExpensive(s, extra);
  }

  // First (and ideally only) paid call.
  let result: ExtractResult | null = null;
  let reason: GateReason;
  try {
    result = await extract(plan, s);
    calls++;
    reason = gate(result, s);
  } catch (e) {
    console.warn("extract #1 failed", e);
    calls++;
    reason = "FORMAT";
  }
  if (reason === "PASS") return { result, plan, callsUsed: calls, gateReason: reason, bestEffort: false };

  // ── Single-shot escalation. Never a 3rd paid call. ──
  if (calls >= MAX_PAID_CALLS) {
    return { result, plan, callsUsed: calls, gateReason: reason, bestEffort: true };
  }

  const axis = pickAxis(reason, s);
  let signals = s;
  let plan2: ExtractPlan = plan;

  if (axis === "ADD_SIGNAL") {
    // Pull pinned comment + frames (Tier B), re-run the SAME tier (§9d).
    const extra = await fetcher.fetchExpensive(s.shortcode, 2);
    signals = addExpensive(s, extra);
    plan2 = { tier: plan.tier, mode: "IMAGE_FRAMES", frames: Math.max(2, plan.frames) };
  } else if (axis === "REPAIR") {
    plan2 = { ...plan }; // same tier, strict prompt (temperature is already low)
  } else {
    // BIGGER_MODEL: Pro for pure-visual/landmark, else Flash. Skip the staircase.
    const target = hasNoText(s) ? "PRO" : "FLASH";
    plan2 = {
      tier: target,
      mode: signals.frames.length || signals.thumbnailUrl ? "IMAGE" : "TEXT_ONLY",
      frames: target === "PRO" ? Math.max(2, plan.frames) : 1,
    };
  }

  let r2: ExtractResult | null = null;
  let reason2: GateReason;
  try {
    r2 = await extract(plan2, signals);
    calls++;
    reason2 = gate(r2, signals);
  } catch (e) {
    console.warn("extract #2 failed", e);
    calls++;
    reason2 = "FORMAT";
  }

  // Best-effort: keep the better of the two results; persist honestly, flag for manual.
  const passed = reason2 === "PASS";
  return {
    result: r2 ?? result,
    plan: plan2,
    callsUsed: calls,
    gateReason: passed ? "PASS" : reason2,
    bestEffort: !passed,
  };
}
