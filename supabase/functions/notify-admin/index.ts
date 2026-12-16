// Emails the admin when a tutor submits verification documents.
//
// Must be called by the signed-in tutor. Everything in the email comes from
// that user's profile in the database (HTML-escaped); nothing from the
// request body is trusted, and it only fires for users not yet verified.
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { adminClient, escapeHtml, identifyCaller, jsonResponse } from "../_shared/auth.ts";

const RESEND_API_KEY = Deno.env.get("RESEND_API_KEY");
const ADMIN_EMAIL = Deno.env.get("ADMIN_EMAIL") ?? "Hussein.shel@outlook.com";

serve(async (req) => {
  try {
    const caller = await identifyCaller(req);
    if (caller.kind !== "user") return jsonResponse({ error: "Unauthorized" }, 401);

    const { type } = await req.json().catch(() => ({}));
    if (type !== "tutor_verification") return jsonResponse({ message: "Unknown type" }, 400);

    const { data: profile, error } = await adminClient
      .from("profiles")
      .select("full_name, verification_status, verification_document_url")
      .eq("user_id", caller.userId)
      .maybeSingle();
    if (error) throw error;
    if (!profile?.verification_document_url || profile.verification_status === "verified") {
      return jsonResponse({ message: "Nothing to review" }, 200);
    }

    if (!RESEND_API_KEY) {
      console.log(`No RESEND_API_KEY configured. Would email about ${caller.userId}.`);
      return jsonResponse({ message: "Email logged (No API Key)" }, 200);
    }

    const name = escapeHtml(profile.full_name || "Unnamed user");
    const res = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${RESEND_API_KEY}` },
      body: JSON.stringify({
        from: "Nerd Herd App <onboarding@resend.dev>",
        to: [ADMIN_EMAIL],
        // Subject is plain text; strip line breaks to prevent header tricks.
        subject: `New Tutor Verification: ${String(profile.full_name ?? "").replace(/[\r\n]+/g, " ").slice(0, 80)}`,
        html: `
          <h1>New Tutor Verification Submitted</h1>
          <p><strong>User:</strong> ${name}</p>
          <p><strong>User ID:</strong> ${escapeHtml(caller.userId)}</p>
          <p>The document is stored privately. Review it in the Admin Dashboard
             (Tutor Verification).</p>
        `,
      }),
    });

    return jsonResponse({ sent: res.ok }, res.ok ? 200 : 502);
  } catch (e: any) {
    console.error("notify-admin error:", e?.message);
    return jsonResponse({ error: "Failed" }, 500);
  }
});
