// Collects a bounded labeled benchmark set from Wikimedia Commons (public API, no auth, no bypass).
import { writeFileSync, mkdirSync } from "node:fs";
import { join } from "node:path";
const out = process.argv[2]; mkdirSync(out, { recursive: true });
const UA = "contentpilot-fn11-bench/1.0 (offline benchmark; contact via repository issue #50)";
const Q = [
 // [cls, split, query, context title, perQuery]
 ["pos_match","calibration","Arsenal Premier League match action","Arsenal thắng đậm trong trận Premier League",3],
 ["pos_match","holdout","Chelsea FC match action","Chelsea ghi bàn ở trận đấu vòng Premier League",3],
 ["pos_match","calibration","UEFA Champions League match action","Trận đấu Champions League kịch tính",3],
 ["pos_match","holdout","Liverpool FC match Anfield action","Liverpool thắng trận tại Anfield",3],
 ["pos_match","holdout","FC Barcelona match action","Barcelona thắng trận La Liga",3],
 ["pos_portrait","calibration","Pep Guardiola","Pep Guardiola nói về trận đấu sắp tới",2],
 ["pos_portrait","holdout","Jürgen Klopp","Klopp phát biểu sau trận đấu",2],
 ["pos_portrait","calibration","football manager press conference","Họp báo trước trận đấu của huấn luyện viên",2],
 ["pos_portrait","holdout","footballer signing transfer presentation","Cầu thủ ra mắt sau thương vụ chuyển nhượng",2],
 ["pos_youth","calibration","U17 football match","Đội U17 thắng trận vòng loại",3],
 ["pos_youth","holdout","youth football match boys","Đội trẻ thi đấu giải U17",3],
 ["neg_homonym","calibration","Canaletto painting","Arsenal đối đầu Man City, Arteta nói về trận đấu",3],
 ["neg_homonym","holdout","Tottenham High Road building","Tottenham thắng trận derby Bắc London",3],
 ["neg_homonym","calibration","Brighton seafront pier","Brighton thắng Everton ở Premier League",3],
 ["neg_homonym","holdout","Chelsea King's Road street","Chelsea hòa Nottingham Forest 2-2",3],
 ["neg_homonym","calibration","Columbus Ohio skyline","Columbus Crew thắng trận MLS",2],
 ["neg_stadium","calibration","empty football stadium exterior","Arsenal gặp Man City tại Emirates",3],
 ["neg_stadium","holdout","stadium exterior building no match","Chelsea đối đầu Tottenham ở Stamford Bridge",3],
 ["neg_logo","calibration","football club crest logo svg","Arsenal chốt hợp đồng mới",3],
 ["neg_logo","holdout","football association emblem logo","Liên đoàn bóng đá công bố lịch thi đấu",3],
 ["neg_nonfootball","calibration","basketball game NBA","Bóng đá: đội bóng thắng trận cuối tuần",2],
 ["neg_nonfootball","holdout","cathedral interior","Tin chuyển nhượng bóng đá nóng",2],
 ["info_wrongteam","holdout","Liverpool FC match action","Chelsea thắng trận Premier League",2],
 ["info_wrongteam","calibration","Real Madrid match action","Barcelona thắng trận Siêu kinh điển",2],
];
const api = async (p) => { const r = await fetch("https://commons.wikimedia.org/w/api.php?format=json&" + p, { headers: { "User-Agent": UA }, signal: AbortSignal.timeout(15000) }); if (!r.ok) throw new Error("api " + r.status); return r.json(); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const meta = [], prov = [], seen = new Set(); const blocked = [];
let n = 0; const t0 = Date.now();
for (const [cls, split, q, title, per] of Q) {
  if (Date.now() - t0 > 240000) { blocked.push("time budget hit before: " + q); continue; }
  try {
    const j = await api("action=query&generator=search&gsrsearch=" + encodeURIComponent(q + " filetype:bitmap") + "&gsrnamespace=6&gsrlimit=12&prop=imageinfo&iiprop=url|mime|size|extmetadata&iiurlwidth=640");
    const pages = Object.values(j.query?.pages ?? {}).sort((a, b) => a.index - b.index);
    let got = 0;
    for (const pg of pages) {
      if (got >= per) break; const ii = pg.imageinfo?.[0]; if (!ii || seen.has(pg.title) || !/^image\/(jpeg|png)/.test(ii.mime) || ii.width < 500) continue;
      const lic = ii.extmetadata?.LicenseShortName?.value ?? ""; if (!/^(CC|Public domain|PD|GFDL)/i.test(lic)) continue;
      try {
        const r = await fetch(ii.thumburl, { headers: { "User-Agent": UA }, signal: AbortSignal.timeout(15000) });
        if (!r.ok) { blocked.push(`${r.status} ${pg.title}`); if (r.status === 429) await sleep(3000); continue; }
        const buf = Buffer.from(await r.arrayBuffer()); const file = `img${String(++n).padStart(3, "0")}.${ii.thumbmime === "image/png" ? "png" : "jpg"}`;
        writeFileSync(join(out, file), buf); seen.add(pg.title); got++;
        meta.push({ file, cls, title, split, method: "og_image" });
        prov.push({ file, cls, split, query: q, context: title, commonsTitle: pg.title, page: ii.descriptionurl, license: lic, bytes: buf.length });
      } catch (e) { blocked.push(`dl ${pg.title}: ${e.message}`); }
      await sleep(400);
    }
  } catch (e) { blocked.push(`query ${q}: ${e.message}`); await sleep(2000); }
  await sleep(500);
}
writeFileSync(join(out, "meta.json"), JSON.stringify(meta, null, 1));
writeFileSync(join(out, "provenance.json"), JSON.stringify({ source: "Wikimedia Commons API (public)", collectedAt: new Date().toISOString(), count: meta.length, blocked, items: prov }, null, 1));
console.log(meta.length, "images; blocked:", blocked.length, blocked.slice(0, 8));
