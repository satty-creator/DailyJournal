/* node:test — Ask v2 (lib/ask.js). The retrieval itself runs on-device; what
 * the server owns is the request ceiling, the "not found" contract, the
 * grounding of receipts, and the legacy path no longer padding a recall
 * question with unrelated recent entries. */

"use strict";

const test = require("node:test");
const assert = require("node:assert");

const {
  askTerms, looksLikeSelfQuestion, sanitizeAskRequest, buildAskModelBlock,
  groundPassageCitations, finalizeAskResponse, buildAskEntriesBlock,
  MAX_PASSAGES, MAX_TOTAL_PASSAGE_CHARS,
} = require("../lib/ask");
const { buildAskPromptV2 } = require("../lib/prompts");
const { displayTitleFor, confidenceBandFor } = require("../lib/personModel");

const P = (id, entryId, text, date = "Tue 12 Aug 2025") => ({ id, entryId, text, date });

test("askTerms keeps 3-letter words and folds plurals", () => {
  const t = askTerms("When did I last fight with my mom about the job?");
  assert.ok(t.has("mom") && t.has("job") && t.has("fight"));
  assert.ok(!t.has("when") && !t.has("last") && !t.has("the"));
  assert.ok(askTerms("fights").has("fight"));
});

test("self vs recall classification", () => {
  for (const q of ["What kind of person am I?", "Why do I keep avoiding hard conversations?",
    "What are my strengths?", "How do I usually handle conflict?", "What patterns do you notice in my entries?"]) {
    assert.ok(looksLikeSelfQuestion(q), q);
  }
  for (const q of ["When did I last see Priya?", "What did I write about the trip to Goa?",
    "How was March?"]) {
    assert.ok(!looksLikeSelfQuestion(q), q);
  }
});

test("sanitizeAskRequest: an empty passages array is still the v2 shape", () => {
  const r = sanitizeAskRequest({ question: "x", passages: [] });
  assert.strictEqual(r.hasPassages, true);
  assert.deepStrictEqual(r.passages, []);
  assert.strictEqual(sanitizeAskRequest({ question: "x" }).hasPassages, false);
});

test("sanitizeAskRequest enforces count, length, total and id shape", () => {
  const many = Array.from({ length: 40 }, (_, i) => P(`p${i}`, `e${i}`, "x".repeat(1200)));
  const r = sanitizeAskRequest({ passages: many, kind: "self" });
  assert.ok(r.passages.length <= MAX_PASSAGES);
  assert.ok(r.passages.reduce((n, p) => n + p.text.length, 0) <= MAX_TOTAL_PASSAGE_CHARS);
  assert.strictEqual(r.kind, "self");
  const bad = sanitizeAskRequest({ passages: [P("bad id!", "e1", "hi"), P("ok", "e1", "  "), P("ok2", "e1", "fine")], kind: "nope" });
  assert.deepStrictEqual(bad.passages.map((p) => p.id), ["ok2"]);
  assert.strictEqual(bad.kind, null);
});

test("sanitizeAskRequest: a whole journal at the client's budget arrives intact, newest included", () => {
  // AskRetriever.wholeJournalMaxChars = 120,000; ~300 passages of ~400 chars.
  const journal = Array.from({ length: 300 }, (_, i) => P(`e${i}#0`, `e${i}`, `Entry ${i}. ` + "w".repeat(390)));
  const r = sanitizeAskRequest({ passages: journal, kind: "recall", scope: "all" });
  assert.strictEqual(r.passages.length, 300);
  assert.strictEqual(r.passages[299].id, "e299#0");
  assert.strictEqual(r.wholeJournal, true);
  assert.strictEqual(sanitizeAskRequest({ passages: journal.slice(0, 3) }).wholeJournal, false);
  assert.ok(MAX_TOTAL_PASSAGE_CHARS >= 120000);
});

test("buildAskPromptV2: a whole-journal prompt says nothing was left out", () => {
  const whole = buildAskPromptV2({ safetyRules: "S", question: "q", kind: "recall", modelBlock: "", passagesBlock: "P", wholeJournal: true });
  assert.ok(whole.includes("ENTIRE journal"));
  const hits = buildAskPromptV2({ safetyRules: "S", question: "q", kind: "recall", modelBlock: "", passagesBlock: "P" });
  assert.ok(!hits.includes("ENTIRE journal"));
});

test("groundPassageCitations keeps only real quotes from passages in the prompt", () => {
  const passages = [P("e1#0", "e1", "I snapped at Priya over the dishes and then went quiet for the whole evening.")];
  const got = groundPassageCitations([
    { id: "e1#0", quote: "snapped at Priya over the dishes" },          // real
    { id: "e1#0", quote: "I always shut down when I feel criticised" }, // invented
    { id: "e9#0", quote: "snapped at Priya over the dishes" },          // unknown passage
  ], passages);
  assert.strictEqual(got.length, 1);
  assert.strictEqual(got[0].entryId, "e1");
  assert.strictEqual(got[0].date, "Tue 12 Aug 2025");
});

test("finalizeAskResponse withholds an answer whose receipts were all dropped", () => {
  const passages = [P("e1#0", "e1", "Went for a run before work and felt clear for the first time in weeks.")];
  const invented = finalizeAskResponse({ found: true, answer: "You love running.", citations: [{ id: "e1#0", quote: "I love running more than anything" }] }, passages);
  assert.strictEqual(invented.notFound, true);
  assert.strictEqual(invented.answer, "");
  const declined = finalizeAskResponse({ found: false, answer: "", citations: [] }, passages);
  assert.strictEqual(declined.notFound, true);
  const ok = finalizeAskResponse({ found: true, answer: "On 12 August you ran before work.", citations: [{ id: "e1#0", quote: "Went for a run before work" }] }, passages);
  assert.strictEqual(ok.notFound, false);
  assert.strictEqual(ok.citations.length, 1);
});

test("buildAskModelBlock drops not_me items and links evidence passages", () => {
  const items = [
    { id: "i1", kind: "rule", rule: "If I rest, I'm lazy", userStatus: "this_is_me", evidenceEntryIds: ["e1"], timesSeen: 4 },
    { id: "i2", kind: "rule", rule: "Rejected one", userStatus: "not_me", evidenceEntryIds: ["e1"] },
    { id: "i3", kind: "rule", rule: "Retired one", status: "retired" },
  ];
  const block = JSON.parse(buildAskModelBlock(items, [P("e1#0", "e1", "text")], { displayTitleFor, confidenceBandFor }));
  assert.deepStrictEqual(block.map((b) => b.id), ["i1"]);
  assert.deepStrictEqual(block[0].evidencePassages, ["e1#0"]);
  assert.strictEqual(block[0].confirmedByPerson, true);
});

test("buildAskPromptV2: recall leaves the Person Model out, self includes it", () => {
  const recall = buildAskPromptV2({ safetyRules: "S", question: "q", kind: "recall", modelBlock: "MODEL_MARKER", passagesBlock: "PASSAGES_MARKER", today: "Tuesday, 20 October 2026" });
  assert.ok(!recall.includes("MODEL_MARKER"));
  assert.ok(recall.includes("PASSAGES_MARKER") && recall.includes("Tuesday, 20 October 2026"));
  assert.ok(recall.includes('"found": false'));
  const self = buildAskPromptV2({ safetyRules: "S", question: "q", kind: "self", modelBlock: "MODEL_MARKER", passagesBlock: "PASSAGES_MARKER" });
  assert.ok(self.includes("MODEL_MARKER") && self.includes("PASSAGES_MARKER"));
});

test("legacy entries block: a recall question with no match is NOT padded with recent entries", () => {
  const analyses = [
    { entryId: "a", surfaceSummary: "A quiet day at home reading.", entryCreatedAt: new Date("2026-10-01") },
    { entryId: "b", surfaceSummary: "Long meeting with the design team.", entryCreatedAt: new Date("2026-10-02") },
  ];
  const none = buildAskEntriesBlock(analyses, {}, "When did I last argue with my mom?");
  assert.strictEqual(none.matched, 0);
  assert.strictEqual(none.block, "(none)");
  const self = buildAskEntriesBlock(analyses, {}, "What kind of person am I?", { kind: "self" });
  assert.ok(self.block.includes('"a"') && self.block.includes('"b"'));
  const hit = buildAskEntriesBlock([{ entryId: "m", surfaceSummary: "Called mom, she sounded tired.", entryCreatedAt: new Date() }, ...analyses], {}, "how is my mom");
  assert.strictEqual(hit.matched, 1);
});
