/**
 * FN11-A3b typed entity / alias matching for image provenance. Pure, no I/O.
 * Article provenance is NOT unconditional proof: a hint (alt/caption/filename) that names a known club different from
 * the clubs in the title, or a different age group, rejects the candidate even when the image came from the article.
 */

const norm = (text: string) => text.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "").replace(/đ/g, "d");

/** canonical club -> aliases (normalised, whole-word / phrase). Extend freely; unknown clubs only get token matching. */
export const TEAM_ALIASES: Record<string, string[]> = {
  arsenal: ["arsenal", "phao thu", "gunners"],
  "man city": ["man city", "manchester city", "man xanh", "mancity"],
  "man united": ["man united", "manchester united", "man utd", "quy do"],
  chelsea: ["chelsea"],
  liverpool: ["liverpool"],
  tottenham: ["tottenham", "spurs", "tottenham hotspur"],
  brighton: ["brighton"],
  "nottingham forest": ["nottingham forest", "nottingham"],
  newcastle: ["newcastle"],
  "aston villa": ["aston villa"],
  "west ham": ["west ham"],
  everton: ["everton"],
  "real madrid": ["real madrid"],
  barcelona: ["barcelona", "barca"],
  "atletico madrid": ["atletico madrid", "atletico"],
  juventus: ["juventus", "juve"],
  milan: ["ac milan", "milan"],
  inter: ["inter milan", "inter"],
  napoli: ["napoli"],
  bayern: ["bayern munich", "bayern"],
  dortmund: ["dortmund", "borussia dortmund"],
  psg: ["psg", "paris saint germain"],
  "columbus crew": ["columbus crew", "columbus"],
  japan: ["japan", "nhat ban"],
  honduras: ["honduras"],
  vietnam: ["vietnam", "viet nam"],
  thailand: ["thailand", "thai lan"],
  brazil: ["brazil"],
  argentina: ["argentina"],
  france: ["france"],
  england: ["england"],
  germany: ["germany"],
  spain: ["spain", "tay ban nha"],
};

export const COMPETITION_ALIASES: Record<string, string[]> = {
  "premier league": ["premier league", "ngoai hang anh"],
  "champions league": ["champions league", "cup c1"],
  "europa league": ["europa league", "cup c2"],
  "la liga": ["la liga"],
  "serie a": ["serie a"],
  bundesliga: ["bundesliga"],
  "ligue 1": ["ligue 1"],
  "world cup": ["world cup"],
  "v league": ["v league", "v-league"],
};

export type Topic = "match" | "portrait" | "press_conference" | "transfer" | "injury";

function present(text: string, phrase: string) {
  return new RegExp(`(?:^|[^a-z0-9])${phrase.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}(?:$|[^a-z0-9])`).test(text);
}

function find(text: string, table: Record<string, string[]>): Set<string> {
  const n = ` ${norm(text)} `;
  const out = new Set<string>();
  for (const [canonical, aliases] of Object.entries(table)) if (aliases.some((alias) => present(n, alias))) out.add(canonical);
  return out;
}

export const teamsIn = (text: string) => find(text, TEAM_ALIASES);
export const competitionsIn = (text: string) => find(text, COMPETITION_ALIASES);

export function topicOf(title: string): Topic {
  const n = norm(title);
  if (/(chan thuong|chấn thương|injur|nghi dai han|phau thuat|dut day chang)/.test(n)) return "injury";
  if (/(hop bao|press conference|phat bieu|cho biet sau tran)/.test(n)) return "press_conference";
  if (/(chuyen nhuong|transfer|gia nhap|ky hop dong|here we go|hop dong|roi |tai hop)/.test(n)) return "transfer";
  if (/(\bvs\b|\bv\b|thang|thua|hoa|tran |ket qua|bang dong|ghi ban|dau voi|ty so|\d+\s*-\s*\d+)/.test(n)) return "match";
  return "portrait";
}

/** Capitalised multi-word names from the ORIGINAL title (typed as person/other when not a known club/competition). */
export function personLikeNames(title: string): string[] {
  const known = new Set([...teamsIn(title), ...competitionsIn(title)]);
  const matches = title.match(/\p{Lu}[\p{Ll}'’-]{2,}(?:\s+\p{Lu}[\p{Ll}'’-]{2,})+/gu) ?? [];
  return matches.filter((name) => ![...known].some((k) => norm(name).includes(k))).map(norm);
}

/** Runs (>=2) of capitalised tokens in a hint, split at generic words / clubs so "Pep Guardiola Training FC Bayern" -> [pep, guardiola]. */
function hintPersonRuns(hint: string): string[][] {
  const runs: string[][] = [];
  let current: string[] = [];
  const flush = () => { if (current.length >= 2) runs.push(current); current = []; };
  for (const raw of hint.split(/[\s.,;:()\[\]_\-–/]+/)) {
    const token = norm(raw);
    if (/^\p{Lu}[\p{Ll}'’]{2,}$/u.test(raw) && !HINT_GENERIC.has(token) && teamsIn(token).size === 0 && competitionsIn(token).size === 0) current.push(token);
    else flush();
  }
  flush();
  return runs;
}

const HINT_GENERIC = new Set(["stadium", "football", "soccer", "club", "match", "press", "conference", "training", "session", "players", "player", "team", "supporters", "fans", "league", "cup", "final", "semi", "road", "street", "park", "ground", "arena", "national", "premier", "champions", "world", "women", "men", "cropped", "file", "wikimedia", "commons", "action", "game", "manager", "coach", "head", "trophy", "celebration"]);

export type EntityVerdict = "match" | "conflict" | "none";

/**
 * Compares title entities with candidate hint entities.
 *  - conflict: hint names a known club that is not in the title (wrong team), or the title has clubs and the hint
 *    names only OTHER clubs.
 *  - match: >=1 shared typed team/competition, or a shared multi-word person name (full name / two tokens), or >=2
 *    distinct shared tokens of length>=4. A single shared generic token is NOT enough (ambiguous).
 *  - none: nothing to decide.
 */
export function compareEntities(title: string, hint: string): EntityVerdict {
  const titleTeams = teamsIn(title);
  const hintTeams = teamsIn(hint);
  const hintNorm = norm(hint);
  const titleNames = personLikeNames(title);
  // A3d: a full person name from the title found in the hint is stronger than a team mismatch (players change clubs
  // and play for national teams), so it is checked first.
  for (const name of titleNames) if (name.split(/\s+/).every((part) => hintNorm.includes(part))) return "match";
  if (hintTeams.size > 0 && titleTeams.size > 0) {
    const shared = [...hintTeams].filter((team) => titleTeams.has(team));
    const extra = [...hintTeams].filter((team) => !titleTeams.has(team));
    if (shared.length === 0) return "conflict"; // hint names only OTHER clubs (wrong team)
    // Hint adds a team that is not part of the story (title Arsenal-City, hint Arsenal v Chelsea): stay strict.
    return extra.length > 0 ? "conflict" : "match";
  }
  if ([...hintTeams].some((team) => titleTeams.has(team))) return "match";
  // A3d: the hint names a DIFFERENT person (typed full name) and none of the title's people => wrong person, not "none".
  if (titleNames.length > 0) {
    const titleParts = new Set(titleNames.flatMap((name) => name.split(/\s+/)));
    const otherPeople = hintPersonRuns(hint).filter((parts) => !parts.some((part) => titleParts.has(part)));
    if (otherPeople.length > 0) return "conflict";
  }
  const shared = new Set<string>();
  const titleTokens = norm(title).match(/[a-z0-9]{4,}/g) ?? [];
  const hintTokens = new Set(hintNorm.match(/[a-z0-9]{4,}/g) ?? []);
  const generic = new Set(["football", "soccer", "match", "stadium", "player", "players", "team", "league", "cup", "photo", "image", "jpeg", "jpg", "webp", "png", "tran", "doi", "cua", "bong"]);
  for (const token of titleTokens) if (hintTokens.has(token) && !generic.has(token) && !/^\d+$/.test(token)) shared.add(token);
  if (shared.size >= 2) return "match";
  return "none";
}
