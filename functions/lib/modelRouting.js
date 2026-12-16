/* modelRouting.js — which Gemini model a client surface runs on, and how its
 * spend is charged to the user's budget.
 *
 * Everything not listed in SURFACE_ROUTES runs on the default MODEL
 * (index.js), exactly as before. A route exists so ONE surface can try a
 * different model without touching any other surface's cost, latency or output.
 *
 * Pure (no Firebase), unit-tested in test/modelRouting.test.js.
 */

"use strict";

/**
 * Daily Chat v2 (developer switch only; see Chat/ThoughtRecord.swift) tries the
 * stronger Flash model. Chat is the one surface where a person waits on and
 * reads every word (engineering-decisions-ai-architecture-2026-09-09.md §2.3).
 *
 * - Model: that doc named gemini-3.5-flash, which Google has since deprecated
 *   (requests are auto-routed to 3.6). gemini-3.8-flash is the current stable
 *   Flash. If its latency is too high for chat, gemini-3.6-flash with
 *   thinkingLevel "minimal" is the faster alternative; same price.
 * - Thinking: Flash thinks by default ("medium"), and thought tokens come out of
 *   maxOutputTokens, so a 600-token chat reply could be cut off mid-JSON. "low"
 *   is the lowest level 3.8 Flash accepts ("minimal" is an error there).
 * - outputHeadroom: room for that thinking on top of what the client asked for.
 * - dropTemperature: Google's guidance for Gemini 3.x is not to set temperature.
 * - costWeight: the per-user budget is counted in tokens of the default model.
 *   Weighting this route's tokens keeps the budget a cap on dollars. Paid-tier
 *   list prices per 1M tokens, checked 2026-10-20: Flash $0.75 in / $3.75 out,
 *   Flash-Lite $0.30 / $2.50, so 2.5x / 1.5x. Flash's price DOUBLES on
 *   2027-01-01 ($1.50 / $7.50): change these to 5 / 3 before then, or move back.
 */
const SURFACE_ROUTES = Object.freeze({
  chat_turn_v2: Object.freeze({
    model: "gemini-3.8-flash",
    thinkingLevel: "low",
    outputHeadroom: 512,
    dropTemperature: true,
    countThoughts: true,
    costWeight: Object.freeze({ input: 2.5, output: 1.5 }),
  }),
});

/** The route for `surface`, or null to use the default model. */
function routeFor(surface) {
  return Object.prototype.hasOwnProperty.call(SURFACE_ROUTES, surface) ? SURFACE_ROUTES[surface] : null;
}

/** The model a surface runs on. */
function modelFor(surface, defaultModel) {
  const route = routeFor(surface);
  return route ? route.model : defaultModel;
}

/**
 * Applies a route to an already-clamped generationConfig (index.js clamps the
 * client's values first). Returns a new object; the input is not modified.
 * With no route, the config passes through unchanged.
 */
function routedGenerationConfig(generationConfig, route, ceiling) {
  const config = { ...generationConfig };
  if (!route) return config;
  const asked = typeof config.maxOutputTokens === "number" ? config.maxOutputTokens : ceiling;
  config.maxOutputTokens = Math.min(asked, ceiling) + (route.outputHeadroom || 0);
  if (route.dropTemperature) delete config.temperature;
  if (route.thinkingLevel) config.thinkingConfig = { thinkingLevel: route.thinkingLevel };
  return config;
}

/**
 * Tokens to charge the user's budget for one call, in default-model units.
 * `billedInput` is the cache-discounted input count (index.js billedInputTokens).
 * Thought tokens are billed by Google as output; a route with countThoughts
 * charges them too.
 */
function chargedTokens(usage, billedInput, route) {
  const out = (usage && usage.candidatesTokenCount) || 0;
  if (!route) return { inTok: billedInput, outTok: out };
  const thoughts = route.countThoughts ? ((usage && usage.thoughtsTokenCount) || 0) : 0;
  const w = route.costWeight || { input: 1, output: 1 };
  return {
    inTok: Math.round(billedInput * w.input),
    outTok: Math.round((out + thoughts) * w.output),
  };
}

module.exports = { SURFACE_ROUTES, routeFor, modelFor, routedGenerationConfig, chargedTokens };
