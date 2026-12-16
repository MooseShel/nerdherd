-- =====================================================================
-- Idempotent Stripe wallet credits (2026-12-16)
--
-- handle_successful_payment previously de-duplicated with
--   description LIKE '%<stripe id>%'
-- which is racy (two concurrent Stripe retries could both credit) and
-- returned {success:false} instead of raising, so the webhook could not
-- tell Stripe to retry. Now:
--   * transactions.stripe_payment_id is UNIQUE; the ledger row is inserted
--     first with ON CONFLICT DO NOTHING, and the wallet is credited only if
--     that insert happened (atomic, race-free).
--   * errors raise, so the webhook returns 5xx and Stripe retries.
-- Still callable by service_role only.
-- =====================================================================

BEGIN;

ALTER TABLE public.transactions ADD COLUMN IF NOT EXISTS stripe_payment_id text;
CREATE UNIQUE INDEX IF NOT EXISTS transactions_stripe_payment_id_key
  ON public.transactions (stripe_payment_id);

CREATE OR REPLACE FUNCTION public.handle_successful_payment(
    p_user_id UUID,
    p_amount DECIMAL,
    p_stripe_id TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_tx_id UUID;
BEGIN
    IF p_user_id IS NULL OR p_stripe_id IS NULL OR p_stripe_id = '' THEN
        RAISE EXCEPTION 'Missing user or Stripe id';
    END IF;
    IF p_amount IS NULL OR p_amount <= 0 OR p_amount > 10000 THEN
        RAISE EXCEPTION 'Invalid amount %', p_amount;
    END IF;

    -- Payments recorded before this migration (no stripe_payment_id yet).
    IF EXISTS (SELECT 1 FROM public.transactions
               WHERE stripe_payment_id IS NULL
                 AND type = 'deposit'
                 AND description = 'Stripe Top-up (ID: ' || p_stripe_id || ')') THEN
        RETURN jsonb_build_object('success', true, 'message', 'Payment already processed');
    END IF;

    INSERT INTO public.transactions (user_id, amount, type, description, stripe_payment_id)
    VALUES (p_user_id, p_amount, 'deposit', 'Stripe Top-up (ID: ' || p_stripe_id || ')', p_stripe_id)
    ON CONFLICT (stripe_payment_id) DO NOTHING
    RETURNING id INTO v_tx_id;

    IF v_tx_id IS NULL THEN
        RETURN jsonb_build_object('success', true, 'message', 'Payment already processed');
    END IF;

    UPDATE public.profiles SET wallet_balance = wallet_balance + p_amount
    WHERE user_id = p_user_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Profile % not found', p_user_id;  -- rolls back the ledger row
    END IF;

    RETURN jsonb_build_object('success', true, 'credited', p_amount);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.handle_successful_payment(uuid, numeric, text) FROM public, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.handle_successful_payment(uuid, numeric, text) TO service_role;

COMMIT;
