"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const R = require("../lib/modelRouting");

const LITE = "gemini-3.5-flash-lite";

test("unrouted surfaces keep the default model and their config untouched", () => {
  for (const s of ["chat_turn_cbt", "journal_insights", "unknown", "__proto__", "constructor"]) {
    assert.equal(R.routeFor(s), null, s);
    assert.equal(R.modelFor(s, LITE), LITE, s);
  }
  const cfg = { maxOutputTokens: 400, temperature: 0.5, responseMimeType: "application/json" };
  assert.deepEqual(R.routedGenerationConfig(cfg, null, 1024), cfg);
});

test("chat v2 runs on Flash with low thinking, room for it, and no temperature", () => {
  const route = R.routeFor("chat_turn_v2");
  assert.equal(R.modelFor("chat_turn_v2", LITE), "gemini-3.8-flash");
  const input = { maxOutputTokens: 600, temperature: 0.5, responseMimeType: "application/json" };
  const out = R.routedGenerationConfig(input, route, 1024);
  assert.deepEqual(out, {
    maxOutputTokens: 600 + route.outputHeadroom,
    responseMimeType: "application/json",
    thinkingConfig: { thinkingLevel: "low" },
  });
  assert.equal(input.temperature, 0.5, "the input config is not modified");
});

test("the headroom is added on top of the clamped ceiling, never instead of it", () => {
  const route = R.routeFor("chat_turn_v2");
  assert.equal(R.routedGenerationConfig({ maxOutputTokens: 5000 }, route, 1024).maxOutputTokens, 1024 + route.outputHeadroom);
  assert.equal(R.routedGenerationConfig({}, route, 1024).maxOutputTokens, 1024 + route.outputHeadroom);
});

test("unrouted spend is charged exactly as before: thoughts not counted, no weight", () => {
  const usage = { promptTokenCount: 3000, candidatesTokenCount: 100, thoughtsTokenCount: 50 };
  assert.deepEqual(R.chargedTokens(usage, 3000, null), { inTok: 3000, outTok: 100 });
});

test("Flash spend is charged in Flash-Lite units, thinking included", () => {
  const route = R.routeFor("chat_turn_v2");
  const usage = { promptTokenCount: 3000, candidatesTokenCount: 100, thoughtsTokenCount: 200 };
  assert.deepEqual(R.chargedTokens(usage, 2000, route), {
    inTok: Math.round(2000 * route.costWeight.input),
    outTok: Math.round(300 * route.costWeight.output),
  });
  assert.deepEqual(R.chargedTokens({}, 0, route), { inTok: 0, outTok: 0 });
});
