// FN11-D preflight: refuses to run the real-output audit unless an existing provider key is present
// in the isolated runner. Never prints secrets. Hard cap: 20 caption requests TOTAL (incl. retries).
const CAP = 20;
const has = (v) => typeof process.env[v] === "string" && process.env[v].trim().length >= 20;
const status = {
  cap_caption_requests: CAP,
  OPENAI_API_KEY_present: has("OPENAI_API_KEY"),
  OPENAI_MODEL_present: Boolean(process.env.OPENAI_MODEL?.trim()),
};
if (!status.OPENAI_API_KEY_present || !status.OPENAI_MODEL_present) {
  console.log(JSON.stringify({ result: "BLOCKED", reason: "provider credentials unavailable in isolated runner; no mock output substituted", ...status }, null, 2));
  process.exit(2);
}
console.log(JSON.stringify({ result: "READY", ...status }, null, 2));
