// FN11-A3d collector v2: bounded Wikimedia Commons collection (public API, no auth, no bypass) that stores the ACTUAL
// Commons caption (file title + description + categories) as the provenance hint and derives labels only from
// caption/category corroboration (positives must name the expected entity). NOT human visual review.
// usage: node fn11-bench-collect-v2.mjs <outDir> <calibration|holdout>
import { writeFileSync, mkdirSync, readFileSync, existsSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";
const [out, split] = [process.argv[2], process.argv[3]]; mkdirSync(out, { recursive: true });
const UA = "contentpilot-fn11-bench/2.0 (offline benchmark; see repository issue #50)";
const here = dirname(fileURLToPath(import.meta.url));
// Files already exposed in A3c are excluded from the fresh holdout (and from calibration, to avoid leakage).
const exclude = new Set(JSON.parse(readFileSync(join(here, "../docs/benchmarks/fn11-a3c/provenance.json"), "utf8")).items.map((i) => i.commonsTitle));
// [cls, query, title, expectRegexOnCaption|null, perQuery]
const SETS = {
  calibration: [
    ["pos_match", "Manchester City match action", "Man City thắng trận Premier League", /city/i, 3],
    ["pos_match", "Bayern Munich match action", "Bayern Munich ghi bàn ở trận Bundesliga", /bayern/i, 3],
    ["pos_portrait", "Mikel Arteta", "Mikel Arteta nói về trận đấu sắp tới", /arteta/i, 3],
    ["pos_press", "Carlo Ancelotti press conference", "Carlo Ancelotti họp báo trước trận đấu", /ancelotti/i, 3],
    ["pos_transfer", "Kylian Mbappé", "Kylian Mbappé gia nhập Real Madrid", /mbapp/i, 3],
    ["pos_youth", "Under-17 football Japan", "Nhật Bản U17 thắng trận vòng loại", /(u-?|under[ -]?)17/i, 3],
    ["neg_wrong_team", "Liverpool FC match action", "Man City thắng trận Premier League", /liverpool/i, 3],
    ["neg_wrong_person", "Arsène Wenger", "Mikel Arteta nói về trận đấu sắp tới", /wenger/i, 3],
    ["neg_wrong_age", "Under-19 football match", "Arsenal thắng trận Premier League", /(u-?|under[ -]?)1\d/i, 2],
    ["neg_homonym", "Canaletto painting Venice", "Arsenal đối đầu Man City ở Premier League", null, 2],
    ["neg_homonym", "Brighton beach seafront", "Brighton thắng Everton ở Premier League", null, 2],
    ["neg_stadium", "empty football stadium seats", "Man City đấu Arsenal tại Etihad", null, 3],
    ["neg_logo", "football club crest emblem", "Bayern Munich chốt hợp đồng mới", null, 3],
    ["neg_nonfootball", "basketball game", "Tin bóng đá: đội bóng thắng trận cuối tuần", null, 2],
  ],
  holdout2: [
    ["pos_match", "Atlético Madrid match action", "Atlético Madrid thắng trận La Liga", /atl[eé]tico/i, 3],
    ["pos_match", "AC Milan match action", "AC Milan ghi bàn ở trận Serie A", /milan/i, 3],
    ["pos_portrait", "Thomas Tuchel", "Thomas Tuchel nói về trận đấu sắp tới", /tuchel/i, 3],
    ["pos_press", "José Mourinho press conference", "José Mourinho họp báo trước trận đấu", /mourinho/i, 3],
    ["pos_transfer", "Erling Haaland", "Erling Haaland ký hợp đồng mới", /haaland/i, 3],
    ["neg_wrong_team", "Napoli match action", "Atlético Madrid thắng trận La Liga", /napoli/i, 3],
    ["neg_wrong_person", "Antonio Conte", "Thomas Tuchel nói về trận đấu sắp tới", /conte/i, 3],
    ["neg_wrong_person", "Diego Simeone", "José Mourinho họp báo trước trận đấu", /simeone/i, 3],
    ["neg_homonym", "Milan cathedral Duomo", "AC Milan ghi bàn ở trận Serie A", null, 2],
    ["neg_homonym", "Newcastle quayside bridge", "Newcastle thắng trận Premier League", null, 2],
    ["neg_stadium", "football stadium empty exterior", "Atlético Madrid đấu Milan tại Metropolitano", null, 3],
    ["neg_logo", "football club badge crest", "Atlético Madrid chốt hợp đồng mới", null, 3],
    ["neg_nonfootball", "tennis match", "Tin bóng đá: đội bóng thắng trận cuối tuần", null, 2],
  ],
  holdout: [
    ["pos_match", "Borussia Dortmund match action", "Dortmund thắng trận Bundesliga", /dortmund/i, 3],
    ["pos_match", "Juventus match action", "Juventus ghi bàn ở trận Serie A", /juventus/i, 3],
    ["pos_portrait", "Zinedine Zidane", "Zinedine Zidane nói về trận đấu sắp tới", /zidane/i, 3],
    ["pos_press", "Jürgen Klopp press conference", "Jürgen Klopp họp báo trước trận đấu", /klopp/i, 3],
    ["pos_transfer", "Lionel Messi", "Lionel Messi ký hợp đồng mới", /messi/i, 3],
    ["pos_youth", "Under-20 football Honduras", "Honduras U20 thắng trận vòng loại", /(u-?|under[ -]?)20/i, 3],
    ["neg_wrong_team", "Real Madrid match action", "Dortmund thắng trận Bundesliga", /real madrid/i, 3],
    ["neg_wrong_person", "Pep Guardiola", "Zinedine Zidane nói về trận đấu sắp tới", /guardiola/i, 3],
    ["neg_wrong_age", "Under-17 football match", "Juventus thắng trận Serie A", /(u-?|under[ -]?)1\d/i, 2],
    ["neg_homonym", "Tottenham High Road street", "Tottenham thắng trận derby Bắc London", null, 2],
    ["neg_homonym", "Chelsea King's Road street", "Chelsea hòa Nottingham Forest 2-2", null, 2],
    ["neg_stadium", "stadium exterior building", "Juventus đấu Dortmund tại Allianz", null, 3],
    ["neg_logo", "football association logo emblem", "Liên đoàn bóng đá công bố lịch thi đấu", null, 3],
    ["neg_nonfootball", "cathedral interior", "Tin chuyển nhượng bóng đá nóng", null, 2],
  ],
}[split];
if (!SETS) throw new Error("split must be calibration|holdout");
const strip = (s) => (s ?? "").replace(/<[^>]*>/g, " ").replace(/&[a-z]+;/g, " ").replace(/\s+/g, " ").trim();
const api = async (p) => { const r = await fetch("https://commons.wikimedia.org/w/api.php?format=json&" + p, { headers: { "User-Agent": UA }, signal: AbortSignal.timeout(15000) }); if (!r.ok) throw new Error("api " + r.status); return r.json(); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const meta = [], prov = [], blocked = [], seen = new Set(); let n = 0; const t0 = Date.now();
const ONLY = process.argv[4] ? new RegExp(process.argv[4]) : null; const START = Number(process.argv[5] ?? 0); n = START;
for (const [cls, q, title, expect, per] of SETS) {
  if (ONLY && !ONLY.test(cls)) continue;
  if (Date.now() - t0 > 270000) { blocked.push("time budget hit before: " + q); continue; }
  try {
    const j = await api("action=query&generator=search&gsrsearch=" + encodeURIComponent(q + " filetype:bitmap") + "&gsrnamespace=6&gsrlimit=20&prop=imageinfo&iiprop=url|mime|size|extmetadata&iiurlwidth=640");
    const pages = Object.values(j.query?.pages ?? {}).sort((a, b) => a.index - b.index);
    let got = 0;
    for (const pg of pages) {
      if (got >= per) break; const ii = pg.imageinfo?.[0];
      if (!ii || seen.has(pg.title) || exclude.has(pg.title) || !/^image\/(jpeg|png)/.test(ii.mime) || ii.width < 500) continue;
      const x = ii.extmetadata ?? {}; const lic = x.LicenseShortName?.value ?? ""; if (!/^(CC|Public domain|PD|GFDL)/i.test(lic)) continue;
      const caption = `${pg.title.replace(/^File:/, "").replace(/\.[a-z]+$/i, "")}. ${strip(x.ImageDescription?.value)}`.slice(0, 400);
      const cats = strip(x.Categories?.value).slice(0, 300);
      if (expect && !expect.test(caption + " " + cats)) continue; // label must be corroborated by caption/categories
      try {
        const r = await fetch(ii.thumburl, { headers: { "User-Agent": UA }, signal: AbortSignal.timeout(15000) });
        if (!r.ok) { blocked.push(`${r.status} ${pg.title}`); if (r.status === 429) await sleep(3000); continue; }
        const buf = Buffer.from(await r.arrayBuffer()); const file = `${split.slice(0, 3)+(split.endsWith("2") ? "2" : "")}${String(++n).padStart(3, "0")}.${ii.thumbmime === "image/png" ? "png" : "jpg"}`;
        writeFileSync(join(out, file), buf); seen.add(pg.title); got++;
        // alternate provenance method: article-embedded (og_image, hint = article alt/caption) vs external image search.
        meta.push({ file, cls, title, split, method: n % 2 ? "og_image" : "image_search", hint: caption });
        prov.push({ file, cls, split, query: q, context: title, commonsTitle: pg.title, page: ii.descriptionurl, license: lic, categories: cats, caption, bytes: buf.length });
      } catch (e) { blocked.push(`dl ${pg.title}: ${e.message}`); }
      await sleep(500);
    }
    if (got < per) blocked.push(`short: ${q} got ${got}/${per}`);
  } catch (e) { blocked.push(`query ${q}: ${e.message}`); await sleep(2500); }
  await sleep(600);
}
if (ONLY) { console.log(JSON.stringify(meta)); }
writeFileSync(join(out, ONLY ? "meta.extra.json" : "meta.json"), JSON.stringify(meta, null, 1));
writeFileSync(join(out, ONLY ? "provenance.extra.json" : "provenance.json"), JSON.stringify({ source: "Wikimedia Commons API (public)", split, collectedAt: new Date().toISOString(), count: meta.length, labelBasis: "query + caption/category corroboration; NOT human visual review", blocked, items: prov }, null, 1));
console.log(split, meta.length, "images; blocked:", blocked.length, blocked.slice(0, 10));
