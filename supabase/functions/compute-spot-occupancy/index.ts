import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { identifyCaller, isTrusted } from "../_shared/auth.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.23.0";

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

serve(async (req: Request) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  // Batch job: only the service role or a scheduler presenting CRON_SECRET
  // may run it (the anon key ships in the app).
  if (!isTrusted(await identifyCaller(req))) {
    return new Response(JSON.stringify({ error: "Unauthorized" }), {
      status: 401, headers: { "Content-Type": "application/json" },
    });
  }


  try {
    const supabaseUrl = Deno.env.get("SUPABASE_URL") ?? "";
    const supabaseKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";

    const supabase = createClient(supabaseUrl, supabaseKey);

    // Call the RPC function to refresh occupancy
    const { error: rpcError } = await supabase.rpc('refresh_spot_occupancy');

    if (rpcError) throw rpcError;

    return new Response(JSON.stringify({ success: true, message: "Occupancy refreshed successfully" }), {
      status: 200,
      headers: { ...corsHeaders, "Content-Type": "application/json" }
    });

  } catch (error: any) {
    console.error("Occupancy Refresh Error:", error.message);
    return new Response(JSON.stringify({ error: error.message }), {
      status: 500,
      headers: { ...corsHeaders, "Content-Type": "application/json" }
    });
  }
});
