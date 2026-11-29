import { runSigLipSmoke, smokeGate } from "@/lib/sports-news/runtime-smoke";

// FN11 FINAL QC-C smoke-only route (smoke branch only; never merge to main). Default-disabled, Preview-only, token-gated,
// fixed workload, no request inputs are read.
export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const maxDuration = 180;

export async function GET(request: Request) {
  const gate = smokeGate(process.env, request.headers.get("authorization"));
  if (!gate.ok) return Response.json({ error: gate.error }, { status: gate.status, headers: { "Cache-Control": "no-store" } });
  const report = await runSigLipSmoke();
  return Response.json(report, { headers: { "Cache-Control": "no-store" } });
}
