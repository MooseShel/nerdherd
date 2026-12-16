-- =====================================================================
-- Security hardening (2026-12-15)
-- Fixes critical issues found in the security audit:
--   * wallet RPCs trusted caller-supplied user IDs / negative amounts
--   * handle_successful_payment callable by any client (free money)
--   * users could edit wallet_balance / is_admin / is_banned / verification
--   * permissive "simulation" policies on profiles
--   * anyone could update any study spot / forge matches & notifications
--   * public verification_docs bucket
--   * SECURITY DEFINER functions without a fixed search_path
--
-- Idempotent: safe to run more than once. RUN IN A STAGING PROJECT FIRST.
-- Apply with:  supabase db push   (or paste into the SQL editor)
-- =====================================================================

BEGIN;

-- ---------------------------------------------------------------------
-- 0. Helper: is the current caller an admin?  (avoids recursive RLS)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE((SELECT is_admin FROM public.profiles WHERE user_id = auth.uid()), false);
$$;
REVOKE EXECUTE ON FUNCTION public.is_admin() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.is_admin() TO authenticated;

-- ---------------------------------------------------------------------
-- 1. Payments: payer is ALWAYS auth.uid(); amounts must be positive.
--    Signatures are unchanged so the current app keeps working.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.process_payment(
    p_sender_id UUID,
    p_receiver_id UUID,
    p_amount DECIMAL,
    p_description TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_sender UUID := auth.uid();
    v_balance DECIMAL;
    v_fee DECIMAL;
    v_payout DECIMAL;
BEGIN
    IF v_sender IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
    IF p_sender_id IS DISTINCT FROM v_sender THEN RAISE EXCEPTION 'Sender must be the current user'; END IF;
    IF p_amount IS NULL OR p_amount <= 0 OR p_amount > 10000 THEN RAISE EXCEPTION 'Invalid amount'; END IF;
    IF p_receiver_id IS NULL OR p_receiver_id = v_sender THEN RAISE EXCEPTION 'Invalid receiver'; END IF;

    SELECT wallet_balance INTO v_balance FROM public.profiles WHERE user_id = v_sender FOR UPDATE;
    IF v_balance IS NULL THEN RAISE EXCEPTION 'Sender not found'; END IF;
    IF v_balance < p_amount THEN RAISE EXCEPTION 'Insufficient funds'; END IF;
    PERFORM 1 FROM public.profiles WHERE user_id = p_receiver_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Receiver not found'; END IF;

    v_fee := round(p_amount * 0.20, 2);
    v_payout := p_amount - v_fee;

    UPDATE public.profiles SET wallet_balance = wallet_balance - p_amount WHERE user_id = v_sender;
    UPDATE public.profiles SET wallet_balance = wallet_balance + v_payout WHERE user_id = p_receiver_id;

    INSERT INTO public.transactions (user_id, amount, type, description)
    VALUES (v_sender, -p_amount, 'payment', 'Paid to Tutor: ' || COALESCE(p_description, '')),
           (p_receiver_id, v_payout, 'earnings', 'Received from Student: ' || COALESCE(p_description, '')),
           (NULL, v_fee, 'platform_fee', 'Fee from transaction between ' || v_sender || ' and ' || p_receiver_id);

    RETURN jsonb_build_object('success', true);
END;
$$;

CREATE OR REPLACE FUNCTION public.pay_sponsorship(
    p_user_id UUID,
    p_spot_id UUID,
    p_amount DECIMAL,
    p_description TEXT,
    p_auto_renew BOOLEAN DEFAULT false
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user UUID := auth.uid();
    v_balance DECIMAL;
BEGIN
    IF v_user IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
    IF p_user_id IS DISTINCT FROM v_user THEN RAISE EXCEPTION 'Payer must be the current user'; END IF;
    -- TODO: replace with a server-side price lookup once pricing is fixed.
    IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Invalid amount'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.study_spots WHERE id = p_spot_id AND owner_id = v_user) THEN
        RAISE EXCEPTION 'You do not own this spot';
    END IF;

    SELECT wallet_balance INTO v_balance FROM public.profiles WHERE user_id = v_user FOR UPDATE;
    IF v_balance IS NULL THEN RAISE EXCEPTION 'User not found'; END IF;
    IF v_balance < p_amount THEN RAISE EXCEPTION 'Insufficient funds in wallet. Please top up.'; END IF;

    UPDATE public.profiles SET wallet_balance = wallet_balance - p_amount WHERE user_id = v_user;
    INSERT INTO public.transactions (user_id, amount, type, description)
    VALUES (v_user, -p_amount, 'sponsorship_fee', p_description),
           (NULL, p_amount, 'platform_revenue', 'Sponsorship fee from user ' || v_user || ' for spot ' || p_spot_id);

    UPDATE public.study_spots
    SET is_sponsored = true, sponsorship_expiry = NOW() + INTERVAL '30 days', auto_renew = p_auto_renew
    WHERE id = p_spot_id;

    RETURN jsonb_build_object('success', true, 'new_balance', v_balance - p_amount);
END;
$$;

-- Refund a paid appointment. Either party may trigger it; the exact original
-- split is reversed (tutor returns payout, platform returns fee, student made whole).
CREATE OR REPLACE FUNCTION public.refund_appointment(p_appointment_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user UUID := auth.uid();
    v_appt RECORD;
    v_fee DECIMAL;
    v_payout DECIMAL;
BEGIN
    IF v_user IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;

    SELECT * INTO v_appt FROM public.appointments WHERE id = p_appointment_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Appointment not found'; END IF;
    IF v_user NOT IN (v_appt.host_id, v_appt.attendee_id) THEN RAISE EXCEPTION 'Not your appointment'; END IF;
    IF v_appt.status = 'completed' THEN RAISE EXCEPTION 'Completed sessions cannot be refunded'; END IF;
    IF NOT COALESCE(v_appt.is_paid, false) OR COALESCE(v_appt.price, 0) <= 0 THEN
        RETURN jsonb_build_object('success', true, 'refunded', 0);
    END IF;

    v_fee := round(v_appt.price * 0.20, 2);
    v_payout := v_appt.price - v_fee;

    PERFORM 1 FROM public.profiles WHERE user_id IN (v_appt.host_id, v_appt.attendee_id) FOR UPDATE;
    UPDATE public.profiles SET wallet_balance = wallet_balance - v_payout WHERE user_id = v_appt.host_id;
    UPDATE public.profiles SET wallet_balance = wallet_balance + v_appt.price WHERE user_id = v_appt.attendee_id;
    UPDATE public.appointments SET is_paid = false WHERE id = p_appointment_id;

    INSERT INTO public.transactions (user_id, amount, type, description)
    VALUES (v_appt.host_id, -v_payout, 'refund', 'Refund: Cancelled/Declined Session'),
           (v_appt.attendee_id, v_appt.price, 'refund', 'Refund: Cancelled/Declined Session'),
           (NULL, -v_fee, 'platform_fee', 'Fee reversal for appointment ' || p_appointment_id);

    RETURN jsonb_build_object('success', true, 'refunded', v_appt.price);
END;
$$;

-- Pay for an appointment the caller booked. The only way is_paid becomes true.
CREATE OR REPLACE FUNCTION public.pay_appointment(p_appointment_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user UUID := auth.uid();
    v_appt RECORD;
    v_balance DECIMAL;
    v_fee DECIMAL;
    v_payout DECIMAL;
BEGIN
    IF v_user IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
    SELECT * INTO v_appt FROM public.appointments WHERE id = p_appointment_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Appointment not found'; END IF;
    IF v_appt.attendee_id IS DISTINCT FROM v_user THEN RAISE EXCEPTION 'Not your booking'; END IF;
    IF COALESCE(v_appt.is_paid, false) THEN RETURN jsonb_build_object('success', true, 'already_paid', true); END IF;
    IF COALESCE(v_appt.price, 0) <= 0 OR v_appt.price > 10000 THEN RAISE EXCEPTION 'Invalid price'; END IF;

    SELECT wallet_balance INTO v_balance FROM public.profiles WHERE user_id = v_user FOR UPDATE;
    IF v_balance IS NULL OR v_balance < v_appt.price THEN RAISE EXCEPTION 'Insufficient funds'; END IF;
    PERFORM 1 FROM public.profiles WHERE user_id = v_appt.host_id FOR UPDATE;

    v_fee := round(v_appt.price * 0.20, 2);
    v_payout := v_appt.price - v_fee;

    UPDATE public.profiles SET wallet_balance = wallet_balance - v_appt.price WHERE user_id = v_user;
    UPDATE public.profiles SET wallet_balance = wallet_balance + v_payout WHERE user_id = v_appt.host_id;
    UPDATE public.appointments SET is_paid = true WHERE id = p_appointment_id;

    INSERT INTO public.transactions (user_id, amount, type, description)
    VALUES (v_user, -v_appt.price, 'payment', 'Paid to Tutor: session ' || p_appointment_id),
           (v_appt.host_id, v_payout, 'earnings', 'Received from Student: session ' || p_appointment_id),
           (NULL, v_fee, 'platform_fee', 'Fee for appointment ' || p_appointment_id);

    RETURN jsonb_build_object('success', true);
END;
$$;

-- Clients may not set is_paid, nor change price once paid.
CREATE OR REPLACE FUNCTION public.guard_appointment_payment_fields()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    IF COALESCE(NEW.is_paid, false) THEN
      RAISE EXCEPTION 'is_paid is set by the server' USING ERRCODE = '42501';
    END IF;
  ELSE
    IF NEW.is_paid IS DISTINCT FROM OLD.is_paid
       OR (COALESCE(OLD.is_paid, false) AND NEW.price IS DISTINCT FROM OLD.price) THEN
      RAISE EXCEPTION 'Payment fields are managed by the server' USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS guard_appointment_payment_fields ON public.appointments;
CREATE TRIGGER guard_appointment_payment_fields
  BEFORE INSERT OR UPDATE ON public.appointments
  FOR EACH ROW EXECUTE FUNCTION public.guard_appointment_payment_fields();

-- Withdrawals happen server-side so clients never write wallet_balance.
CREATE OR REPLACE FUNCTION public.request_withdrawal(p_amount DECIMAL)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_user UUID := auth.uid();
    v_balance DECIMAL;
BEGIN
    IF v_user IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
    IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Invalid amount'; END IF;
    SELECT wallet_balance INTO v_balance FROM public.profiles WHERE user_id = v_user FOR UPDATE;
    IF v_balance IS NULL OR v_balance < p_amount THEN RAISE EXCEPTION 'Insufficient funds'; END IF;

    UPDATE public.profiles SET wallet_balance = wallet_balance - p_amount WHERE user_id = v_user;
    INSERT INTO public.transactions (user_id, amount, type, description)
    VALUES (v_user, -p_amount, 'withdrawal', 'Withdrawal to Bank Account');
    RETURN jsonb_build_object('success', true, 'new_balance', v_balance - p_amount);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.process_payment(uuid, uuid, numeric, text) FROM public, anon;
REVOKE EXECUTE ON FUNCTION public.pay_sponsorship(uuid, uuid, numeric, text, boolean) FROM public, anon;
REVOKE EXECUTE ON FUNCTION public.refund_appointment(uuid) FROM public, anon;
REVOKE EXECUTE ON FUNCTION public.request_withdrawal(numeric) FROM public, anon;
REVOKE EXECUTE ON FUNCTION public.pay_appointment(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.pay_appointment(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.process_payment(uuid, uuid, numeric, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.pay_sponsorship(uuid, uuid, numeric, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.refund_appointment(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.request_withdrawal(numeric) TO authenticated;

-- Stripe top-ups: service role only (called from the stripe-payment webhook).
DO $$ BEGIN
  REVOKE EXECUTE ON FUNCTION public.handle_successful_payment(uuid, numeric, text) FROM public, anon, authenticated;
  GRANT EXECUTE ON FUNCTION public.handle_successful_payment(uuid, numeric, text) TO service_role;
EXCEPTION WHEN undefined_function THEN NULL; END $$;

-- Server-only helpers: never callable from the app.
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['create_notification','system_propose_match',
                           'process_sponsorship_renewals','process_scheduled_deletions']
  LOOP
    PERFORM 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = f;
    IF FOUND THEN
      EXECUTE (SELECT string_agg(format('REVOKE EXECUTE ON FUNCTION %s FROM public, anon, authenticated; GRANT EXECUTE ON FUNCTION %s TO service_role;',
                                        p.oid::regprocedure, p.oid::regprocedure), ' ')
               FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
               WHERE n.nspname = 'public' AND p.proname = f);
    END IF;
  END LOOP;
END $$;

-- ---------------------------------------------------------------------
-- 2. Profiles: drop permissive policies, guard privileged columns.
-- ---------------------------------------------------------------------
DROP POLICY IF EXISTS "Allow simulation updates" ON public.profiles;
DROP POLICY IF EXISTS "Allow simulation inserts" ON public.profiles;

-- Profiles readable only by signed-in users (was: everyone, incl. anon).
-- Drop every wide-open SELECT policy whatever it is named (policies are
-- OR-ed, so any one left behind would keep profiles public).
DO $$
DECLARE pol record;
BEGIN
  FOR pol IN SELECT policyname FROM pg_policies
             WHERE schemaname = 'public' AND tablename = 'profiles'
               AND cmd = 'SELECT' AND (qual = 'true' OR qual IS NULL)
  LOOP
    EXECUTE format('DROP POLICY %I ON public.profiles', pol.policyname);
  END LOOP;
END $$;
DROP POLICY IF EXISTS "Profiles viewable by authenticated users" ON public.profiles;
CREATE POLICY "Profiles viewable by authenticated users" ON public.profiles
  FOR SELECT TO authenticated USING (true);

-- Clients (role authenticated/anon) may not change privileged columns, except
-- admins for moderation fields. SECURITY DEFINER RPCs run as the owner and pass.
CREATE OR REPLACE FUNCTION public.guard_profile_privileged_columns()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN
    RETURN NEW;  -- service_role, postgres, SECURITY DEFINER functions
  END IF;

  IF NEW.wallet_balance IS DISTINCT FROM OLD.wallet_balance
     OR NEW.is_admin IS DISTINCT FROM OLD.is_admin
     OR NEW.stripe_customer_id IS DISTINCT FROM OLD.stripe_customer_id THEN
    RAISE EXCEPTION 'Not allowed to modify protected profile fields' USING ERRCODE = '42501';
  END IF;

  IF (NEW.is_banned IS DISTINCT FROM OLD.is_banned
      OR NEW.is_verified_tutor IS DISTINCT FROM OLD.is_verified_tutor
      OR NEW.verification_status IS DISTINCT FROM OLD.verification_status)
     AND NOT public.is_admin() THEN
    -- Users may submit themselves for review, nothing more.
    IF NOT (NEW.verification_status = 'pending'
            AND NEW.is_banned IS NOT DISTINCT FROM OLD.is_banned
            AND NEW.is_verified_tutor IS NOT DISTINCT FROM OLD.is_verified_tutor) THEN
      RAISE EXCEPTION 'Not allowed to modify moderation fields' USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS guard_profile_privileged_columns ON public.profiles;
CREATE TRIGGER guard_profile_privileged_columns
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.guard_profile_privileged_columns();

-- ---------------------------------------------------------------------
-- 3. Study spots: only the owner or an admin may update.
-- ---------------------------------------------------------------------
DROP POLICY IF EXISTS "Allow authenticated users to update study spots" ON public.study_spots;
DO $$
DECLARE pol record;
BEGIN
  -- Drop any other UPDATE policy that is wide open (USING true).
  FOR pol IN SELECT policyname FROM pg_policies
             WHERE schemaname = 'public' AND tablename = 'study_spots'
               AND cmd = 'UPDATE' AND (qual = 'true' OR qual IS NULL)
  LOOP
    EXECUTE format('DROP POLICY %I ON public.study_spots', pol.policyname);
  END LOOP;
END $$;
DROP POLICY IF EXISTS "Owners and admins can update spots" ON public.study_spots;
CREATE POLICY "Owners and admins can update spots" ON public.study_spots
  FOR UPDATE TO authenticated
  USING (owner_id = auth.uid() OR public.is_admin())
  WITH CHECK (owner_id = auth.uid() OR public.is_admin());

-- ---------------------------------------------------------------------
-- 4. Forged rows: matches, notifications, ledger.
-- ---------------------------------------------------------------------
DO $$
DECLARE pol record;
BEGIN
  FOR pol IN SELECT tablename, policyname FROM pg_policies
             WHERE schemaname = 'public'
               AND tablename IN ('notifications', 'serendipity_matches', 'transactions')
               AND cmd = 'INSERT'
  LOOP
    EXECUTE format('DROP POLICY %I ON public.%I', pol.policyname, pol.tablename);
  END LOOP;
END $$;
-- notifications, serendipity_matches & transactions are now inserted only by
-- triggers / SECURITY DEFINER RPCs (the app never inserts them directly).

-- ---------------------------------------------------------------------
-- 5. Storage: verification documents are private.
-- ---------------------------------------------------------------------
UPDATE storage.buckets SET public = false WHERE id = 'verification_docs';
DO $$
DECLARE pol record;
BEGIN
  FOR pol IN SELECT policyname FROM pg_policies
             WHERE schemaname = 'storage' AND tablename = 'objects'
               AND (qual LIKE '%verification_docs%' OR with_check LIKE '%verification_docs%')
  LOOP
    EXECUTE format('DROP POLICY %I ON storage.objects', pol.policyname);
  END LOOP;
END $$;
CREATE POLICY "verification_docs: owner uploads to own folder" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'verification_docs' AND (storage.foldername(name))[1] = auth.uid()::text);
CREATE POLICY "verification_docs: owner or admin reads" ON storage.objects
  FOR SELECT TO authenticated
  USING (bucket_id = 'verification_docs'
         AND ((storage.foldername(name))[1] = auth.uid()::text OR public.is_admin()));

-- ---------------------------------------------------------------------
-- 6. Pin search_path on every SECURITY DEFINER function in public.
-- ---------------------------------------------------------------------
DO $$
DECLARE fn record;
BEGIN
  FOR fn IN SELECT p.oid::regprocedure AS sig
            FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
            WHERE n.nspname = 'public' AND p.prosecdef
              -- Only our own functions: skip extension members (e.g. PostGIS)
              -- and anything owned by another role (we can't alter those).
              AND p.proowner = (SELECT oid FROM pg_roles WHERE rolname = current_user)
              AND NOT EXISTS (SELECT 1 FROM pg_depend d
                              WHERE d.classid = 'pg_proc'::regclass
                                AND d.objid = p.oid AND d.deptype = 'e')
  LOOP
    EXECUTE format('ALTER FUNCTION %s SET search_path = public, extensions, pg_temp', fn.sig);
  END LOOP;
END $$;

COMMIT;
