/* Prompt ASK — the pure parts of `exports.mirrorAsk` (index.js).
 *
 * WHY ASK TAKES PASSAGES FROM THE CLIENT (ask-v2, 2026-10-20)
 * ───────────────────────────────────────────────────────────
 * Journal text is encrypted on-device, so the server can only read
 * `entryAnalyses` — a lossy distillation (one summary line, ≤4 tracked
 * phrases, people, emotions). Ask v1 matched the question against those with
 * a 4+-letter exact-word intersection ("mom", "dad", "job" were dropped;
 * "fights" never met "argued"), and when nothing matched it fell back to the
 * 12 most recent analyses + 60 Person Model items. The model then answered
 * from whatever it was handed, which read as "wrong things, not from my
 * journal".
 *
 * v2: the device keeps a local search index over the decrypted entries
 * (EntryIndex.swift), retrieves the few passages that actually answer the
 * question, and sends them here as STRUCTURED INPUT (never a prompt —
 * engineering-decisions §1). The server still owns the prompt, the model,
 * the caps and the grounding. Nothing here is persisted.
 *
 * Two kinds of question:
 *   recall — a specific person / event / time. Answered ONLY from passages.
 *            No passages → "not found", no model call.
 *   self   — what the person is like (patterns, tendencies, character).
 *            Answered from the Person Model, but every point must still be
 *            backed by a passage quote.
 * Either way: if no receipt survives grounding, the answer is withheld and
 * the client shows its "couldn't find it" state.
 */

"use strict";

const { normalise, contentWords, hasVerbatimOverlap } = require("./text");

const ASK_V2_PROMPT_VERSION = "mirror-ask-v2";
const ASK_KINDS = new Set(["recall", "self"]);

// Request ceilings. The client caps itself lower; these are the server's own
// guarantee that a modified client can't push an unbounded prompt.
//
// Whole-journal Ask (2026-10-24): while a journal fits, the device sends ALL
// of it (AskRetriever.wholeJournalMaxChars = 120,000 UTF-16 units, ~30k
// tokens) instead of a handful of search hits. Search missed too much — a
// husband written about by name, a good moment with no word from the feeling
// list. These ceilings sit a little above the client's so a real journal is
// never trimmed here (trimming would drop the NEWEST entries: passages arrive
// oldest first). Passages are ≤1000 characters on the device; the per-passage
// cap allows for scripts that take two UTF-16 units per character.
// Cost is bounded by these plus the daily call cap and the AI budget ledger.
const MAX_PASSAGES = 3000;
const MAX_PASSAGE_CHARS = 3000;
const MAX_TOTAL_PASSAGE_CHARS = 130000;
const ID_RE = /^[A-Za-z0-9_\-:.#]{1,96}$/;

/** Ask terms: like `contentWords` but keeps 3-letter words ("mom", "dad",
 *  "job", "gym") and folds a plural -s, because a person's question is short
 *  and every word in it is load-bearing. Shared stopwords still apply. */
const ASK_SHORT_STOPWORDS = new Set([
  "the", "and", "but", "for", "you", "are", "was", "how", "why", "who",
  "what", "did", "does", "has", "had", "her", "him", "his", "its", "our",
  "out", "can", "not", "any", "all", "get", "got", "one", "too", "way",
  "say", "see", "now", "day", "ever", "about", "when", "where", "which",
  "that", "this", "with", "have", "from", "they", "them", "been", "were",
  "will", "would", "could", "should", "there", "their", "time", "last",
  "tell", "write", "wrote", "written", "journal", "entry", "entries",
]);
function askTerms(text) {
  const out = new Set();
  for (const w of normalise(text).split(/[^a-z0-9]+/)) {
    if (w.length < 3 || ASK_SHORT_STOPWORDS.has(w)) continue;
    const folded = w.length > 4 && w.endsWith("s") && !w.endsWith("ss") ? w.slice(0, -1) : w;
    out.add(folded);
  }
  // contentWords' stopword list is the Mirror's; respect it for 4+ letters.
  const shared = contentWords(text);
  for (const w of [...out]) {
    if (w.length >= 4 && !shared.has(w) && !shared.has(`${w}s`)) out.delete(w);
  }
  return out;
}

/** Same heuristic as the client's `AskQuery.classify` (AskQuery.swift).
 *  Only used for legacy clients that don't send `kind`. */
const SELF_PATTERNS = [
  /\bwhat (kind|sort|type) of (a )?person\b/,
  /\bwho am i\b/, /\bwhat am i like\b/, /\bdescribe me\b/,
  /\bmy (personality|character|strengths?|weaknesses|values|patterns?|triggers?|needs|habits|tendenc(y|ies)|blind ?spots?)\b/,
  /\bwhy do i\b/, /\bwhy am i\b/, /\bwhy can'?t i\b/, /\bwhy does it\b/,
  /\bdo i (tend|usually|always|often|keep|ever really)\b/,
  /\bhow do i (usually|typically|tend|normally|handle|deal|cope|react|respond)\b/,
  /\bwhat (makes|drives|motivates|scares|triggers|stops|helps) me\b/,
  /\bwhat do i (keep|avoid|value|need|want|care)\b/,
  /\bwhat patterns?\b/, /\b(am i|i'?m) (a|an|the|too|more|less|really|actually)\b/,
  /\bwhat (are|is) (my|the) (pattern|theme|habit)s?\b/,
];
function looksLikeSelfQuestion(question) {
  const q = normalise(question);
  return SELF_PATTERNS.some((re) => re.test(q));
}

/** Parse the v2 request body. `hasPassages` is true whenever the client sent
 *  the v2 shape at all — an EMPTY array is meaningful (it searched and found
 *  nothing), and must not fall through to the legacy analyses path. */
function sanitizeAskRequest(body) {
  const b = body || {};
  const hasPassages = Array.isArray(b.passages);
  const kind = ASK_KINDS.has(b.kind) ? b.kind : null;
  const passages = [];
  if (hasPassages) {
    const seen = new Set();
    let total = 0;
    for (const p of b.passages) {
      if (passages.length >= MAX_PASSAGES) break;
      if (!p || typeof p !== "object") continue;
      const id = String(p.id || "");
      const entryId = String(p.entryId || "");
      if (!ID_RE.test(id) || !ID_RE.test(entryId) || seen.has(id)) continue;
      const text = String(p.text || "").replace(/\s+/g, " ").trim().slice(0, MAX_PASSAGE_CHARS);
      if (!text) continue;
      if (total + text.length > MAX_TOTAL_PASSAGE_CHARS) break;
      total += text.length;
      seen.add(id);
      passages.push({
        id, entryId, text,
        date: String(p.date || "").slice(0, 40) || null,
        // Person Model item ids this passage was pulled in as evidence for
        // (self questions only) — lets the prompt link a pattern to its proof.
        forItems: Array.isArray(p.forItems)
          ? p.forItems.map(String).filter((x) => ID_RE.test(x)).slice(0, 6) : [],
      });
    }
  }
  // The person's own "today" ("Tuesday, 20 October 2026"), so "last week" in
  // an answer means their week, not the server's UTC one.
  const today = String(b.today || "").replace(/[^\p{L}\p{N} ,.-]/gu, "").slice(0, 40) || null;
  // The device says when it sent the WHOLE journal (not search hits), so the
  // prompt can tell the model nothing was left out — "last time" and "how
  // often" are then exact, not "at least".
  const wholeJournal = b.scope === "all";
  return { hasPassages, kind, passages, today, wholeJournal };
}

/** One compact JSON object per line — with the whole journal in the prompt,
 *  pretty-printing's indentation and line breaks were tokens spent on nothing. */
function buildAskPassagesBlock(passages) {
  if (!passages || passages.length === 0) return "(none)";
  return passages.map((p) => JSON.stringify({ id: p.id, date: p.date, text: p.text })).join("\n");
}

/** THE MODEL block for a self question. Drops items the person rejected
 *  ("not_me") — Ask must never hand those back as an answer — and links each
 *  item to the passage ids that are its evidence, so the model knows which
 *  quote proves which pattern. Confirmed items first. */
function buildAskModelBlock(items, passages, { displayTitleFor, confidenceBandFor }) {
  const evidenceByEntry = new Map();
  for (const p of passages || []) {
    if (!evidenceByEntry.has(p.entryId)) evidenceByEntry.set(p.entryId, []);
    evidenceByEntry.get(p.entryId).push(p.id);
  }
  const rank = (it) => (it.userStatus === "this_is_me" ? 0 : 1);
  const rendered = (items || [])
    .filter((it) => it.status !== "retired" && it.status !== "merged" && it.userStatus !== "not_me")
    .sort((a, b) => rank(a) - rank(b) || (Number(b.timesSeen) || 0) - (Number(a.timesSeen) || 0))
    .slice(0, 30)
    .map((it) => {
      const evidence = [];
      for (const eid of it.evidenceEntryIds || []) {
        for (const pid of evidenceByEntry.get(eid) || []) evidence.push(pid);
      }
      return {
        id: it.id, kind: it.kind, text: displayTitleFor(it),
        confidence: confidenceBandFor(it),
        confirmedByPerson: it.userStatus === "this_is_me",
        evidencePassages: [...new Set(evidence)].slice(0, 6),
      };
    });
  return rendered.length ? JSON.stringify(rendered, null, 2) : "(nothing formulated yet)";
}

/** Keep only receipts that quote a passage that was actually in the prompt.
 *  A receipt is shown under "FROM YOUR ENTRIES" — attributed to the person's
 *  own words — so an invented one would put words in their mouth. */
function groundPassageCitations(rawCitations, passages) {
  const byId = new Map((passages || []).map((p) => [p.id, p]));
  const out = [];
  const seen = new Set();
  for (const c of Array.isArray(rawCitations) ? rawCitations : []) {
    if (!c) continue;
    const pid = String(c.id || c.itemId || "");
    const quote = String(c.quote || "").trim().replace(/^["“”']+|["“”']+$/g, "");
    const p = byId.get(pid);
    if (!p || !quote || seen.has(`${pid}|${quote}`)) continue;
    if (!hasVerbatimOverlap(p.text, quote, 4) && !normalise(p.text).includes(normalise(quote))) continue;
    seen.add(`${pid}|${quote}`);
    out.push({ itemId: pid, entryId: p.entryId, quote, date: p.date || null });
    if (out.length >= 3) break;
  }
  return out;
}

/** The final response for a v2 call: an answer only when at least one receipt
 *  survived. Otherwise `notFound` and an empty answer — the client renders its
 *  own "couldn't find it" state rather than an unbacked claim. */
function finalizeAskResponse(output, passages) {
  const citations = groundPassageCitations(output && output.citations, passages);
  const answer = String((output && output.answer) || "").trim();
  const modelSaidFound = !(output && output.found === false);
  if (!answer || !modelSaidFound || citations.length === 0) {
    return { answer: "", citations: [], notFound: true, promptVersion: ASK_V2_PROMPT_VERSION };
  }
  return { answer, citations, notFound: false, promptVersion: ASK_V2_PROMPT_VERSION };
}

/** Legacy (v1 clients): the analyses most relevant to the question. Unlike v1
 *  it no longer pads with the most recent entries when NOTHING matched a
 *  recall question — that padding is what produced confident answers built
 *  from unrelated entries. A self question still gets a recent spread, since
 *  "what am I like" has no keywords to match by design. */
function buildAskEntriesBlock(analyses, entryDates, question,
  { topK = 12, recentFloor = 3, kind = "recall" } = {}) {
  const list = analyses || [];
  if (list.length === 0) return { block: "(none)", textById: new Map(), matched: 0 };

  const citableTextFor = (a) => [
    a.surfaceSummary || "",
    ...(a.phrasesToTrack || []),
    ...((a.episodes || []).map((e) => e && e.situation).filter(Boolean)),
  ].filter(Boolean).join(" ");

  const qWords = askTerms(question);
  const score = (a) => {
    const words = askTerms([
      citableTextFor(a),
      ...((a.people || []).map((p) => p && p.name).filter(Boolean)),
      ...(a.explicitEmotions || []),
    ].join(" "));
    let hits = 0;
    for (const w of qWords) if (words.has(w)) hits++;
    return hits;
  };

  const toMs = (d) => (d instanceof Date ? d.getTime() : (d ? new Date(d).getTime() : 0)) || 0;
  const byRecency = [...list].sort((a, b) => toMs(b.entryCreatedAt) - toMs(a.entryCreatedAt));
  const ranked = byRecency.map((a, i) => ({ a, s: score(a), i }))
    .sort((x, y) => (y.s - x.s) || (x.i - y.i));

  const picked = [];
  const seen = new Set();
  const take = (a) => {
    if (!a.entryId || seen.has(a.entryId)) return;
    seen.add(a.entryId);
    picked.push(a);
  };
  for (const r of ranked) if (r.s > 0 && picked.length < topK) take(r.a);
  const matched = picked.length;
  if (kind === "self") {
    for (const a of byRecency) {
      if (picked.length >= Math.max(topK, recentFloor)) break;
      take(a);
    }
  }

  const textById = new Map();
  const rendered = picked.map((a) => {
    textById.set(a.entryId, citableTextFor(a));
    return {
      entryId: a.entryId,
      date: entryDates[a.entryId] || null,
      situation: a.surfaceSummary || null,
      quotes: (a.phrasesToTrack || []).slice(0, 4),
      people: (a.people || []).map((p) => p && p.name).filter(Boolean),
      emotions: a.explicitEmotions || [],
      episodes: (a.episodes || []).slice(0, 3).map((e) => ({
        situation: e && e.situation, outcome: e && e.outcome,
      })),
    };
  });
  return {
    block: rendered.length ? JSON.stringify(rendered, null, 2) : "(none)",
    textById, matched,
  };
}

module.exports = {
  ASK_V2_PROMPT_VERSION,
  MAX_PASSAGES, MAX_PASSAGE_CHARS, MAX_TOTAL_PASSAGE_CHARS,
  askTerms,
  looksLikeSelfQuestion,
  sanitizeAskRequest,
  buildAskPassagesBlock,
  buildAskModelBlock,
  groundPassageCitations,
  finalizeAskResponse,
  buildAskEntriesBlock,
};
