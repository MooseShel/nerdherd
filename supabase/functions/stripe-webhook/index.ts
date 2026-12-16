// Stripe webhook receiver.
//
// Deployed with verify_jwt = false (see supabase/config.toml): Stripe cannot
// send a Supabase JWT. Every request is instead authenticated by verifying the
// Stripe-Signature header against STRIPE_WEBHOOK_SECRET; anything unsigned or
// tampered with is rejected before it is parsed.
//
// Credits the wallet for:
//   * payment_intent.succeeded            (in-app PaymentSheet top-ups)
//   * checkout.session.completed          (web Checkout top-ups, when paid)
//   * checkout.session.async_payment_succeeded
// Crediting is idempotent per Stripe PaymentIntent (handle_successful_payment
// enforces a unique stripe_payment_id), so Stripe retries are safe.
import "jsr:@supabase/functions-js/edge-runtime.d.ts"
import Stripe from 'https://esm.sh/stripe@14.14.0'
import { createClient } from "https://esm.sh/@supabase/supabase-js@2"

const stripe = new Stripe(Deno.env.get('STRIPE_SECRET_KEY') ?? '', {
  apiVersion: '2024-12-18.acacia',
  httpClient: Stripe.createFetchHttpClient(),
})
// Deno has no sync crypto: signature checks must use the async provider.
const cryptoProvider = Stripe.createSubtleCryptoProvider()

const supabase = createClient(
  Deno.env.get('SUPABASE_URL') ?? '',
  Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '',
)

const WEBHOOK_SECRET = Deno.env.get('STRIPE_WEBHOOK_SECRET') ?? ''
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  })

type Credit = { userId: string; amount: number; stripeId: string }

/** Extract a wallet credit from a Stripe event, or null if it isn't one. */
function creditFromEvent(event: Stripe.Event): Credit | null {
  switch (event.type) {
    case 'payment_intent.succeeded': {
      const pi = event.data.object as Stripe.PaymentIntent
      const userId = pi.metadata?.user_id
      // Checkout-created PaymentIntents carry no metadata; those are credited
      // from the checkout.session event instead.
      if (!userId) return null
      return { userId, amount: pi.amount_received / 100, stripeId: pi.id }
    }
    case 'checkout.session.completed':
    case 'checkout.session.async_payment_succeeded': {
      const session = event.data.object as Stripe.Checkout.Session
      if (session.payment_status !== 'paid') return null // async: wait
      const userId = session.metadata?.user_id
      if (!userId || session.amount_total == null) return null
      const stripeId = typeof session.payment_intent === 'string'
        ? session.payment_intent
        : session.payment_intent?.id ?? session.id
      return { userId, amount: session.amount_total / 100, stripeId }
    }
    default:
      return null
  }
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return json({ error: 'Method not allowed' }, 405)
  if (!WEBHOOK_SECRET) {
    console.error('STRIPE_WEBHOOK_SECRET is not set')
    return json({ error: 'Not configured' }, 500)
  }

  const signature = req.headers.get('stripe-signature')
  if (!signature) return json({ error: 'Missing signature' }, 400)

  let event: Stripe.Event
  try {
    const body = await req.text()
    event = await stripe.webhooks.constructEventAsync(
      body, signature, WEBHOOK_SECRET, undefined, cryptoProvider,
    )
  } catch (err) {
    console.warn(`Rejected webhook: ${(err as Error).message}`)
    return json({ error: 'Invalid signature' }, 400)
  }

  const credit = creditFromEvent(event)
  if (!credit) {
    return json({ received: true, ignored: event.type })
  }

  if (!UUID_RE.test(credit.userId) || !(credit.amount > 0)) {
    // Signed by Stripe but malformed metadata: retrying won't help.
    console.error(`Unusable credit in ${event.id}`, credit)
    return json({ received: true, error: 'Invalid metadata' })
  }

  const { data, error } = await supabase.rpc('handle_successful_payment', {
    p_user_id: credit.userId,
    p_amount: credit.amount,
    p_stripe_id: credit.stripeId,
  })

  if (error) {
    // Non-2xx makes Stripe retry (with backoff, for up to 3 days).
    console.error(`Wallet credit failed for ${event.id}:`, error)
    return json({ error: 'Credit failed' }, 500)
  }

  console.log(`Credited ${credit.amount} to ${credit.userId} (${credit.stripeId})`, data)
  return json({ received: true })
})
