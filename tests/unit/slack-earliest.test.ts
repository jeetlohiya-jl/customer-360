import { describe, expect, it } from "vitest";
import { coverageLine, questionKeywords, wantsEarliest, type SlackFact } from "@/lib/slack/answer";
import { handleDm, type SlackDb } from "@/lib/slack/run";

const fact = (id: string, at: string, over: Partial<SlackFact> = {}): SlackFact => ({
  fact_id: id, customer_id: "c1", customer_name: "DiLuigi Foods", fact_type: "order", stance: "report", party: "customer",
  basis: "explicit", status: "not_applicable", status_basis: "none", stale: false, product: null, quantity: null, unit: null,
  unit_price: null, currency: null, price_basis: null, due_date: null, due_text: null, reference: null,
  summary: `Melvin listed PO ${id} for 170,280 trays.`, evidence_quote: null, confidence: 0.9, review_state: "auto",
  message_at: at, direction: "inbound", is_mine: false, source_owner_email: null, mailbox_email: null, gmail_message_id: null, ...over,
});

// The DiLuigi case: 200 newer facts, the first sample shipment in March, a sample proposal in November.
const FACTS: SlackFact[] = [
  ...Array.from({ length: 200 }, (_, i) => fact(`n${i}`, new Date(Date.UTC(2026, 10, 25) - i * 3_600_000).toISOString(), { fact_type: "delivery" })),
  fact("prop", "2026-11-16T10:00:00.000Z", { fact_type: "follow_up", stance: "proposal", summary: "Glenn (Cirkla) proposed sending 750 tray and liner samples to Steven." }),
  fact("sample", "2026-03-04T10:00:00.000Z", { fact_type: "delivery", summary: "Glenn (Cirkla) shipped the first 1.7 tray samples to Steven (DiLuigi) via FedEx.", evidence_quote: "samples shipped today via FedEx" }),
  fact("feb", "2026-02-27T10:00:00.000Z", { summary: "Cirkla listed DiLuigi PO 131993 for 170,280 trays." }),
].sort((a, b) => b.message_at.localeCompare(a.message_at));

function harness(earlier: { text: string; ts: string }[] = []) {
  const prompts: string[] = [];
  const fetched: number[] = [];
  const db: SlackDb = {
    eventSeen: async () => false,
    user: async () => ({ user_id: "u1", is_admin: false }),
    allow: async () => true,
    customers: async (q) => (/diluigi/i.test(q) ? [{ customer_id: "c1", customer_name: "DiLuigi Foods", matched: "diluigi" }] : []),
    facts: async (_u, _c, _o, limit) => (fetched.push(limit), FACTS),
    reserve: async () => "r1",
    settle: async () => undefined,
  };
  const deps = {
    db,
    slack: { userEmail: async () => "jeet@gocirkla.com", post: async () => undefined, earlierMessages: async () => earlier },
    model: { answer: async (p: string) => (prompts.push(p), { text: "ok [F1]", usage: { input_tokens: 1, output_tokens: 1, cache_read_input_tokens: 0, cache_creation_input_tokens: 0 } }) },
    appUrl: "https://c360.example",
    today: "2026-11-27",
  };
  return { deps, prompts, fetched };
}

describe("'first' and 'earliest' questions (the DiLuigi samples case)", () => {
  it("recognises them, and finds the question's own words", () => {
    expect(wantsEarliest("when was my first sample trays sent to DiLuigi Foods")).toBe(true);
    expect(wantsEarliest("from previous years?")).toBe(true);
    expect(wantsEarliest("what's the latest with DiLuigi")).toBe(false);
    expect(questionKeywords("when was my first sample trays sent to DiLuigi Foods", [{ customer_id: "c1", customer_name: "DiLuigi Foods", matched: "diluigi" }]))
      .toEqual(["sample", "tray"]); // "tray" is dropped later if most of the customer's facts mention trays
  });

  it("answers from the oldest matching fact, reading the whole history", async () => {
    const h = harness();
    expect(await handleDm(h.deps, { eventId: "E1", user: "U1", channel: "D1", text: "when was my first sample trays sent to DiLuigi Foods", ts: "100.0" })).toBe("answered");
    expect(h.fetched[0]).toBeGreaterThanOrEqual(1000);
    const p = h.prompts[0];
    expect(p).toContain("Answer style: EARLIEST.");
    expect(p).toMatch(/F1 \| 4 Mar 2026 \| delivery\/report[^\n]*first 1\.7 tray samples/); // the shipment, not the November proposal
    expect(p).toContain("Stored facts for this customer: 203, from 27 Feb 2026 to 25 Nov 2026.");
  });

  it("a follow-up without the customer's name keeps the subject of the question it follows", async () => {
    const h = harness([{ text: "when was my first sample trays sent to DiLuigi Foods", ts: "99.0" }]);
    expect(await handleDm(h.deps, { eventId: "E2", user: "U1", channel: "D1", text: "can we check from the earliest emails on when did this happen", ts: "100.0" })).toBe("answered");
    expect(h.prompts[0]).toContain("Answer style: EARLIEST.");
    expect(h.prompts[0]).toMatch(/F1 \| 4 Mar 2026[^\n]*samples/);
    const h2 = harness([{ text: "when was my first sample trays sent to DiLuigi Foods", ts: "99.0" }]);
    expect(await handleDm(h2.deps, { eventId: "E3", user: "U1", channel: "D1", text: "from previous years?", ts: "100.0" })).toBe("answered");
    expect(h2.prompts[0]).toContain("Emails before 27 Feb 2026 are not in Customer 360.");
  });

  it("an explicit month-by-month summary still gets the history style", async () => {
    const h = harness();
    await handleDm(h.deps, { eventId: "E4", user: "U1", channel: "D1", text: "month-wise summary of DiLuigi Foods since the beginning", ts: "100.0" });
    expect(h.prompts[0]).toContain("Answer style: HISTORY.");
  });

  it("the coverage line says when the stored facts may be cut off", () => {
    expect(coverageLine([fact("a", "2026-02-27T10:00:00.000Z")], 1000)).toBe("Stored facts for this customer: 1, from 27 Feb 2026 to 27 Feb 2026. Emails before 27 Feb 2026 are not in Customer 360.");
    expect(coverageLine([fact("a", "2026-02-27T10:00:00.000Z")], 1)).toContain("(at least; older ones may exist)");
  });
});

describe("whole-history search (0019): the newest 1,000 facts do not reach far enough back", () => {
  it("finds a 2024 sample discussion through the oldest-first and word searches, and states the true span", async () => {
    const prompts: string[] = [];
    const searches: { oldestFirst: boolean; keyword?: string }[] = [];
    const recent = FACTS.filter((f) => f.message_at >= "2026-04-01T00:00:00.000Z"); // what the newest-1000 window returns
    const old2024 = fact("s2024", "2024-08-12T10:00:00.000Z", { fact_type: "requirement", stance: "request", summary: "Steven (DiLuigi) asked Glenn for samples of the 1.7 tray." });
    const db: SlackDb = {
      eventSeen: async () => false,
      user: async () => ({ user_id: "u1", is_admin: true }),
      allow: async () => true,
      customers: async () => [{ customer_id: "c1", customer_name: "DiLuigi Foods", matched: "diluigi" }],
      facts: async () => recent,
      findFacts: async (_u, _c, o) => (searches.push({ oldestFirst: o.oldestFirst, keyword: o.keyword }), o.keyword === "sample" || !o.keyword ? [old2024] : []),
      factSpan: async () => ({ facts: 2391, first: "2024-08-08T10:00:00.000Z", last: "2026-11-25T10:00:00.000Z" }),
      reserve: async () => "r1",
      settle: async () => undefined,
    };
    const deps = {
      db,
      slack: { userEmail: async () => "jeet@gocirkla.com", post: async () => undefined, earlierMessages: async () => [] },
      model: { answer: async (p: string) => (prompts.push(p), { text: "ok [F1]", usage: { input_tokens: 1, output_tokens: 1, cache_read_input_tokens: 0, cache_creation_input_tokens: 0 } }) },
      appUrl: "https://c360.example",
      today: "2026-11-27",
    };
    expect(await handleDm(deps, { eventId: "E9", user: "U1", channel: "D1", text: "when was the first discussion with diluigi foods regarding samples?", ts: "1.0" })).toBe("answered");
    expect(searches).toContainEqual({ oldestFirst: true, keyword: undefined });
    expect(searches).toContainEqual({ oldestFirst: true, keyword: "sample" });
    expect(prompts[0]).toMatch(/F1 \| 12 Aug 2024 \|[^\n]*samples of the 1\.7 tray/);
    expect(prompts[0]).toContain("Stored facts for this customer: 2391, from 8 Aug 2024 to 25 Nov 2026.");
  });
});
