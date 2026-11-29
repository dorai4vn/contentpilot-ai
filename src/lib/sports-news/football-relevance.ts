/**
 * FN11-D5c: deterministic football-relevance gate, applied BEFORE any paid scoring/caption call.
 * It only excludes a story when it clearly belongs to another sport AND carries no football signal, so legitimate
 * football youth/women/transfer/national-team stories are never dropped by a broad keyword. Pure and offline.
 */
export type FootballRelevance = { football: boolean; reason: "football_signal" | "no_other_sport_signal" | "other_sport" };

const fold = (value: string) => value.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "").replace(/đ/g, "d").replace(/[^a-z0-9]+/g, " ").trim();

// Unambiguous football vocabulary (folded: no diacritics). "world cup", "doi tuyen", "hlv", "u17" are NOT here: other sports use them.
const FOOTBALL = /\b(bong da|cau thu|tien dao|tien ve|hau ve|thu mon|ban thang|chuyen nhuong|v league|premier league|ngoai hang anh|champions league|cup c1|europa league|la liga|serie a|bundesliga|ligue 1|asian cup|nations league|fifa|var|penalty|phat den|san van dong|futsal nu viet nam|arsenal|chelsea|liverpool|man city|man utd|manchester|tottenham|real madrid|barcelona|barca|atletico|juventus|inter milan|ac milan|napoli|bayern|dortmund|psg|messi|ronaldo|neymar|haaland|mbappe|salah|pochettino|arteta|guardiola|mourinho)\b/;

// Clear signals of other sports/multi-sport events.
const OTHER_SPORT = /\b(sea games|asiad|asian games|olympic|paralympic|dai hoi the thao|the thao quoc gia|boi loi|dien kinh|cau long|bong chuyen|bong ro|bong ban|bong chay|quan vot|tennis|golf|f1|dua xe|motogp|bida|billiards|co vua|co tuong|taekwondo|judo|karate|vo thuat|boxing|ban cung|cu ta|the hinh|the duc|leo nui|marathon|chay bo|dua thuyen|chay vu trang|rugby|bong bau duc|esports|lien minh huyen thoai)\b/;

export function classifyFootballRelevance(item: { title: string; summary?: string; categories?: string | null }): FootballRelevance {
  const headline = fold(item.title);
  const full = fold(`${item.title} ${item.summary ?? ""} ${item.categories ?? ""}`);
  // A football signal in the headline wins: "đội tuyển bóng đá ... tại SEA Games" is football.
  if (FOOTBALL.test(headline)) return { football: true, reason: "football_signal" };
  // Other sport in the headline and no football in it: not football (a football mention buried in a medal table does not rescue it).
  if (OTHER_SPORT.test(headline)) return { football: false, reason: "other_sport" };
  if (OTHER_SPORT.test(full)) return FOOTBALL.test(full) ? { football: true, reason: "football_signal" } : { football: false, reason: "other_sport" };
  return { football: true, reason: "no_other_sport_signal" };
}

/** Explicitly historical/retrospective source (not breaking news): the caption must say so instead of presenting it as current. */
const HISTORICAL = /\b(nhin lai|hoi tuong|ky niem|cach day \d+ nam|ngay nay nam|nam xua|thuo ay|huyen thoai tung|mot thoi|khoanh khac lich su|ngay nay \d+ nam)\b|^ngay (?!hom |nay|mai|qua|thi dau|dau )(?:\w+ ){1,4}?(?:bat dau|tung|lan dau|da tung)\b/;
export function isHistoricalStory(item: { title: string; summary?: string }): boolean {
  // "Ngày <subject> bắt đầu/từng ..." is a retrospective headline pattern; anchored on the title only (no dates are inferred).
  return HISTORICAL.test(fold(item.title)) || HISTORICAL.test(fold(item.summary ?? ""));
}
