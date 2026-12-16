// Setup type definitions for built-in Supabase Runtime APIs
import "jsr:@supabase/functions-js/edge-runtime.d.ts"
import Stripe from 'https://esm.sh/stripe@14.14.0'
import { createClient } from "https://esm.sh/@supabase/supabase-js@2"

const stripe = new Stripe(Deno.env.get('STRIPE_SECRET_KEY') ?? '', {
  apiVersion: '2024-12-18.acacia',
  httpClient: Stripe.createFetchHttpClient(),
})

const supabase = createClient(
  Deno.env.get('SUPABASE_URL') ?? '',
  Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
)

console.log("Stripe Payment Function Initialized (v2 - Customer Support)")

Deno.serve(async (req) => {
  const url = new URL(req.url)
  const path = url.pathname.replace(/\/+$/, '')

  const corsHeaders = {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, stripe-signature',
  }

  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }

  // Stripe webhooks are handled by the separate `stripe-webhook` function
  // (verify_jwt = false, authenticated by Stripe-Signature).

  // -------------------------------------------------------------
  // MAIN PAYMENT/SETUP LOGIC
  // -------------------------------------------------------------
  try {
    const { amount, currency = 'usd', description, mode = 'payment', return_origin } = await req.json()

    // SECURITY: identity comes from the caller's verified JWT, never the request body.
    const authHeader = req.headers.get('Authorization') ?? ''
    const jwt = authHeader.replace(/^Bearer\s+/i, '')
    const { data: { user }, error: authError } = await supabase.auth.getUser(jwt)
    if (authError || !user) {
      return new Response(JSON.stringify({ error: 'Unauthorized' }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        status: 401,
      })
    }
    const user_id = user.id
    const customer_email = user.email

    if (amount !== undefined && amount !== null) {
      const n = Number(amount)
      if (!Number.isFinite(n) || n < 1 || n > 500) {
        throw new Error('Amount must be between 1 and 500')
      }
    }

    // Web-only modes redirect back to the web app. Only allow-listed origins
    // (APP_WEB_ORIGINS, comma-separated) or localhost, so this can never be
    // used as an open redirect.
    const webOrigin = (() => {
      if (typeof return_origin !== 'string') return null
      let o: URL
      try { o = new URL(return_origin) } catch { return null }
      const origin = o.origin
      const allowed = (Deno.env.get('APP_WEB_ORIGINS') ?? '')
        .split(',').map((s) => s.trim().replace(/\/+$/, '')).filter(Boolean)
      const isLocal = o.protocol === 'http:' && (o.hostname === 'localhost' || o.hostname === '127.0.0.1')
      return allowed.includes(origin) || isLocal ? origin : null
    })()
    if ((mode === 'portal' || mode === 'checkout') && !webOrigin) {
      return new Response(JSON.stringify({ error: 'Web payments are not enabled for this origin' }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        status: 400,
      })
    }

    // 1. GET OR CREATE STRIPE CUSTOMER
    const customerId = await getOrCreateCustomer(user_id, customer_email)

    // 2. SETUP MODE (Add Card)
    if (mode === 'setup') {
      // Create Ephemeral Key for Customer Sheet
      const ephemeralKey = await stripe.ephemeralKeys.create(
        { customer: customerId },
        { apiVersion: '2024-12-18.acacia' }
      )
      // Create SetupIntent
      const setupIntent = await stripe.setupIntents.create({
        customer: customerId,
        automatic_payment_methods: { enabled: true }, // or 'card'
      })

      return new Response(JSON.stringify({
        setupIntent: setupIntent.client_secret,
        ephemeralKey: ephemeralKey.secret,
        customer: customerId,
        publishableKey: Deno.env.get('STRIPE_PUBLISHABLE_KEY') // Optional convenience
      }), { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 200 })
    }

    // 3. PORTAL MODE (Manage Cards on Web)
    if (mode === 'portal') {
      const session = await stripe.billingPortal.sessions.create({
        customer: customerId,
        return_url: `${webOrigin}/?wallet=portal`,
      })
      return new Response(JSON.stringify({ url: session.url }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        status: 200,
      })
    }

    // 4. CHECKOUT MODE (Top-up on Web)
    if (mode === 'checkout') {
      if (!amount) throw new Error('Amount is required for checkout')
      const session = await stripe.checkout.sessions.create({
        customer: customerId,
        line_items: [{
          price_data: {
            currency: currency,
            product_data: { name: 'Wallet Top-up', description: description || 'Nerd Herd Wallet Top-up' },
            unit_amount: Math.round(amount * 100),
          },
          quantity: 1,
        }],
        mode: 'payment',
        success_url: `${webOrigin}/?wallet=success`,
        cancel_url: `${webOrigin}/?wallet=canceled`,
        metadata: { user_id: user_id, amount_raw: amount.toString() },
      })
      return new Response(JSON.stringify({ url: session.url }), {
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        status: 200,
      })
    }

    // 5. PAYMENT MODE (Mobile Charge via Sheet)
    if (!amount) throw new Error('Amount is required for payment mode')

    // Create Ephemeral Key for reusing saved cards
    const ephemeralKey = await stripe.ephemeralKeys.create(
      { customer: customerId },
      { apiVersion: '2024-12-18.acacia' }
    )

    const paymentIntent = await stripe.paymentIntents.create({
      amount: Math.round(amount * 100),
      currency: currency,
      description: description,
      customer: customerId, // Attach to customer!
      setup_future_usage: 'off_session', // Save card for future!
      receipt_email: customer_email,
      automatic_payment_methods: { enabled: true },
      metadata: {
        user_id: user_id,
        amount_raw: amount.toString(),
      },
    })

    return new Response(
      JSON.stringify({
        clientSecret: paymentIntent.client_secret,
        paymentIntentId: paymentIntent.id,
        ephemeralKey: ephemeralKey.secret, // Required for PaymentSheet
        customer: customerId,
        publishableKey: Deno.env.get('STRIPE_PUBLISHABLE_KEY'), // Add publishable key
      }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 200 },
    )

  } catch (error) {
    console.error(error)
    return new Response(
      JSON.stringify({ error: error.message }),
      { headers: { ...corsHeaders, 'Content-Type': 'application/json' }, status: 400 },
    )
  }
})

// Helper: Sync Supabase User -> Stripe Customer
async function getOrCreateCustomer(userId: string, email: string): Promise<string> {
  // 1. Check if user already has a stripe_customer_id in DB
  const { data, error } = await supabase
    .from('profiles')
    .select('stripe_customer_id')
    .eq('user_id', userId)
    .single()

  if (error && error.code !== 'PGRST116') {
    console.error("Error fetching profile:", error)
  }

  if (data?.stripe_customer_id) {
    try {
      // VERIFY: Check if customer still exists in Stripe
      const existingCustomer = await stripe.customers.retrieve(data.stripe_customer_id)
      if (existingCustomer && !existingCustomer.deleted) {
        return existingCustomer.id
      }
      console.log(`Stripe Customer ${data.stripe_customer_id} found in DB but is deleted/invalid in Stripe. Creating new one.`)
    } catch (err) {
      console.warn(`Stripe Customer ${data.stripe_customer_id} failed retrieval: ${err.message}. Creating new one.`)
    }
  }

  // 2. Create new Stripe Customer
  console.log(`Creating new Stripe Customer for ${email}`)
  const customer = await stripe.customers.create({
    email: email,
    metadata: { supabase_id: userId }
  })

  // 3. Save to DB
  const { error: updateError } = await supabase
    .from('profiles')
    .update({ stripe_customer_id: customer.id })
    .eq('user_id', userId)

  if (updateError) console.error("Error saving stripe_customer_id:", updateError)

  return customer.id
}
