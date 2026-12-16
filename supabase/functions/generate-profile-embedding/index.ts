// Generates the profile's bio embedding with Gemini (server-side; the Gemini
// key never ships in the app).
//
// Callers:
//   * the app, as the signed-in user  -> embeds THAT user's profile
//   * a DB trigger / service role     -> embeds record.user_id's profile
// The text is always read from the database, never from the request body, so
// a caller can at most trigger a recompute of real data, never poison it.
import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { adminClient, identifyCaller, jsonResponse } from "../_shared/auth.ts";

const corsHeaders = {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// gemini-embedding-001 truncated to 768 dims (Matryoshka) to match the
// existing vector(768) column and previously stored embeddings.
const MODEL = "gemini-embedding-001";
const DIMENSIONS = 768;

serve(async (req) => {
    if (req.method === 'OPTIONS') {
        return new Response('ok', { headers: corsHeaders });
    }

    try {
        const geminiApiKey = Deno.env.get("GEMINI_API_KEY");
        if (!geminiApiKey) throw new Error("GEMINI_API_KEY not set");

        const caller = await identifyCaller(req);
        let userId: string | undefined;
        if (caller.kind === "user") {
            userId = caller.userId; // ignore any user id in the body
        } else {
            const payload = await req.json().catch(() => ({}));
            userId = payload?.record?.user_id;
        }
        if (!userId || !UUID_RE.test(userId)) {
            return jsonResponse({ error: "Missing or invalid user" }, 400, corsHeaders);
        }

        const { data: profile, error: profileError } = await adminClient
            .from("profiles")
            .select("bio, intent_tag")
            .eq("user_id", userId)
            .maybeSingle();
        if (profileError) throw profileError;
        if (!profile) return jsonResponse({ error: "Profile not found" }, 404, corsHeaders);

        const bio = (profile.bio ?? "").trim();
        const intent = (profile.intent_tag ?? "").trim();
        if (!bio && !intent) {
            return jsonResponse({ message: "No content to embed" }, 200, corsHeaders);
        }
        // Same text format the app used, so new vectors stay comparable.
        const inputText = `${intent}: ${bio}`.slice(0, 8000);

        const geminiRes = await fetch(
            `https://generativelanguage.googleapis.com/v1beta/models/${MODEL}:embedContent`,
            {
                method: "POST",
                headers: { "Content-Type": "application/json", "x-goog-api-key": geminiApiKey },
                body: JSON.stringify({
                    model: `models/${MODEL}`,
                    content: { parts: [{ text: inputText }] },
                    outputDimensionality: DIMENSIONS,
                }),
            },
        );
        if (!geminiRes.ok) {
            throw new Error(`Gemini API error ${geminiRes.status}: ${await geminiRes.text()}`);
        }
        const values: number[] = (await geminiRes.json())?.embedding?.values ?? [];
        if (values.length < DIMENSIONS) throw new Error(`Unexpected embedding size ${values.length}`);

        const { error: updateError } = await adminClient
            .from("profiles")
            .update({ bio_embedding: values.slice(0, DIMENSIONS) })
            .eq("user_id", userId);
        if (updateError) throw updateError;

        return jsonResponse({ success: true }, 200, corsHeaders);
    } catch (error: any) {
        console.error("Embedding Error:", error.message);
        return jsonResponse({ error: "Embedding failed" }, 500, corsHeaders);
    }
});
