// Caller identification shared by edge functions.
//
// The project's anon key ships inside the app, so "has a valid JWT" proves
// nothing. Functions must decide what to trust based on WHO is calling:
//   * service  - the service-role key (server-side code, cron, webhooks)
//   * cron     - a request carrying the CRON_SECRET header (schedulers)
//   * user     - a signed-in end user (identity from their access token)
//   * anon     - anything else (incl. database triggers using the anon key)
import { createClient, SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2";

export type Caller =
  | { kind: "service" }
  | { kind: "cron" }
  | { kind: "user"; userId: string; email?: string }
  | { kind: "anon" };

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const CRON_SECRET = Deno.env.get("CRON_SECRET") ?? "";

/** Service-role client for privileged reads/writes inside functions. */
export const adminClient: SupabaseClient = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, {
  auth: { persistSession: false },
});

/** Constant-time string comparison. */
function safeEqual(a: string, b: string): boolean {
  if (!a || !b || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

function bearer(req: Request): string {
  return (req.headers.get("Authorization") ?? "").replace(/^Bearer\s+/i, "").trim();
}

export async function identifyCaller(req: Request): Promise<Caller> {
  const token = bearer(req);
  if (token && safeEqual(token, SERVICE_ROLE_KEY)) return { kind: "service" };

  const cronHeader = req.headers.get("x-cron-secret") ?? "";
  if (cronHeader) {
    if (CRON_SECRET && safeEqual(cronHeader, CRON_SECRET)) return { kind: "cron" };
    // pg_cron jobs send the Vault-held secret; the comparison happens in the
    // database so the value never has to exist anywhere else.
    if (cronHeader.length >= 32 && cronHeader.length <= 128) {
      const { data, error } = await adminClient.rpc("cron_secret_matches", { p_secret: cronHeader });
      if (!error && data === true) return { kind: "cron" };
    }
  }

  if (token) {
    // Anon-key JWTs fail getUser (no subject); user tokens succeed.
    const { data, error } = await adminClient.auth.getUser(token);
    if (!error && data?.user) {
      return { kind: "user", userId: data.user.id, email: data.user.email ?? undefined };
    }
  }
  return { kind: "anon" };
}

export const isTrusted = (c: Caller) => c.kind === "service" || c.kind === "cron";

export function jsonResponse(body: unknown, status = 200, extraHeaders: Record<string, string> = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", ...extraHeaders },
  });
}

/** Escape text for safe interpolation into HTML. */
export function escapeHtml(s: unknown): string {
  return String(s ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}
