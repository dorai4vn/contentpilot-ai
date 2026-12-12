import { describe, expect, it } from "vitest";
import { claimInRegistry } from "./registry";
import { entities } from "./fixtures";

const reg = { entities, outlets: ["Báo Mẫu"] };
const team = entities.filter((e) => e.kind === "team").map((e) => e.id), person = entities.find((e) => e.kind === "person")!.id;
const mr = { subject: team[0], predicate: "match_result", object: team[1], value: "2-1", unit: "goals", polarity: "affirmed", modality: "stated" };

describe("claimInRegistry (mirror of SQL cv_claim_in_registry)", () => {
  it("accepts registry teams for match_result and a reported rumour from an approved Unicode outlet", () => {
    expect(claimInRegistry(mr, reg)).toBe(true);
    expect(claimInRegistry({ subject: person, predicate: "transfer_status", object: team[0], stage: "talks", modality: "rumour", attributedTo: "Báo Mẫu" }, reg)).toBe(true);
  });
  it("rejects unknown ids, scalars as entities, wrong kinds, same team twice, unapproved outlets, non-person speaker", () => {
    expect(claimInRegistry({ ...mr, subject: "ghost" }, reg)).toBe(false);
    expect(claimInRegistry({ ...mr, object: "2-1" }, reg)).toBe(false);
    expect(claimInRegistry({ ...mr, subject: person }, reg)).toBe(false);
    expect(claimInRegistry({ ...mr, object: team[0] }, reg)).toBe(false);
    expect(claimInRegistry({ subject: person, predicate: "transfer_status", modality: "reported", attributedTo: "Báo Lạ" }, reg)).toBe(false);
    expect(claimInRegistry({ subject: person, predicate: "quote", speaker: team[0] }, reg)).toBe(false);
    expect(claimInRegistry({ ...mr, subject: 5 }, reg)).toBe(false);
  });
});
