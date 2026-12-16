-- Milestone 2.3: run the batch jobs on a schedule (pg_cron).
--
-- Edge-function jobs authenticate with a shared secret that the database
-- generates and keeps in Vault: it never appears in this repo, in logs, or
-- in anyone's clipboard. Functions verify it via cron_secret_matches().

CREATE EXTENSION IF NOT EXISTS pg_cron;
CREATE EXTENSION IF NOT EXISTS pg_net;

-- ---------------------------------------------------------------------
-- 1. Shared secret (created once, inside the database).
-- ---------------------------------------------------------------------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM vault.secrets WHERE name = 'cron_secret') THEN
    PERFORM vault.create_secret(
      replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', ''),
      'cron_secret',
      'Shared secret for pg_cron -> edge function calls');
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.cron_secret_matches(p_secret text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT coalesce(length(p_secret) >= 32 AND p_secret = (
           SELECT decrypted_secret FROM vault.decrypted_secrets
            WHERE name = 'cron_secret' LIMIT 1), false);
$$;
REVOKE ALL ON FUNCTION public.cron_secret_matches(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.cron_secret_matches(text) TO service_role;

-- ---------------------------------------------------------------------
-- 2. Call an allow-listed batch edge function with the secret.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.invoke_batch_function(p_name text)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_secret text;
BEGIN
  IF p_name NOT IN ('proximity-matcher', 'compute-compatibility', 'compute-spot-occupancy') THEN
    RAISE EXCEPTION 'Unknown batch function %', p_name;
  END IF;
  SELECT decrypted_secret INTO v_secret
    FROM vault.decrypted_secrets WHERE name = 'cron_secret' LIMIT 1;
  RETURN net.http_post(
    url     := 'https://zzdasdmceaykwjsozums.supabase.co/functions/v1/' || p_name,
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'x-cron-secret', v_secret),
    body    := '{}'::jsonb,
    timeout_milliseconds := 120000);
END;
$$;
REVOKE ALL ON FUNCTION public.invoke_batch_function(text) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------
-- 3. Sponsorship renewals: never charge for lapsed periods.
--    Old version extended from the stale expiry one month per run, so a
--    long-lapsed spot would be charged $20 daily until it "caught up".
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.process_sponsorship_renewals()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  r record;
  v_cost   constant numeric := 20.00;
  v_balance numeric;
BEGIN
  FOR r IN
    SELECT s.id, s.owner_id, s.name, s.sponsorship_expiry
      FROM public.study_spots s
     WHERE s.is_sponsored = true
       AND s.auto_renew = true
       -- Due within a day, or lapsed by at most a day (missed run).
       AND s.sponsorship_expiry BETWEEN now() - interval '1 day' AND now() + interval '1 day'
     FOR UPDATE OF s SKIP LOCKED
  LOOP
    SELECT wallet_balance INTO v_balance
      FROM public.profiles WHERE user_id = r.owner_id FOR UPDATE;

    IF coalesce(v_balance, 0) >= v_cost THEN
      UPDATE public.profiles
         SET wallet_balance = wallet_balance - v_cost
       WHERE user_id = r.owner_id;

      INSERT INTO public.transactions (user_id, amount, type, description)
      VALUES (r.owner_id, -v_cost, 'sponsorship_renewal', 'Auto-renewal for ' || r.name);
      INSERT INTO public.transactions (user_id, amount, type, description)
      VALUES (NULL, v_cost, 'platform_revenue', 'Auto-renewal for spot ' || r.id);

      UPDATE public.study_spots
         SET sponsorship_expiry = greatest(sponsorship_expiry, now()) + interval '30 days'
       WHERE id = r.id;
    ELSE
      RAISE NOTICE 'Insufficient funds to renew spot %', r.id;
    END IF;
  END LOOP;
END;
$$;
REVOKE ALL ON FUNCTION public.process_sponsorship_renewals() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.process_sponsorship_renewals() TO service_role;

-- Defined here too (it previously lived only in database/*.sql).
CREATE OR REPLACE FUNCTION public.process_scheduled_deletions()
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  DELETE FROM public.study_spots
   WHERE admin_deletion_scheduled_at IS NOT NULL
     AND admin_deletion_scheduled_at <= now();
$$;
REVOKE ALL ON FUNCTION public.process_scheduled_deletions() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.process_scheduled_deletions() TO service_role;

-- ---------------------------------------------------------------------
-- 4. Schedules (UTC). Re-runnable: existing jobs with these names are replaced.
-- ---------------------------------------------------------------------
DO $$
DECLARE j text;
BEGIN
  FOREACH j IN ARRAY ARRAY['nh-proximity-matcher', 'nh-spot-occupancy', 'nh-compatibility',
                           'nh-sponsorship-renewals', 'nh-scheduled-deletions']
  LOOP
    PERFORM cron.unschedule(jobid) FROM cron.job WHERE jobname = j;
  END LOOP;
END $$;

-- Help requests -> nearby helpers: every 5 minutes.
SELECT cron.schedule('nh-proximity-matcher', '*/5 * * * *',
  $$SELECT public.invoke_batch_function('proximity-matcher')$$);

-- Study spot "how busy": every 15 minutes (pure SQL, no HTTP hop).
SELECT cron.schedule('nh-spot-occupancy', '*/15 * * * *',
  $$SELECT public.refresh_spot_occupancy()$$);

-- Student compatibility scores: nightly 03:30 UTC.
SELECT cron.schedule('nh-compatibility', '30 3 * * *',
  $$SELECT public.invoke_batch_function('compute-compatibility')$$);

-- Admin-scheduled spot deletions: daily 04:15 UTC.
SELECT cron.schedule('nh-scheduled-deletions', '15 4 * * *',
  $$SELECT public.process_scheduled_deletions()$$);

-- Sponsorship auto-renewals: daily 06:00 UTC.
SELECT cron.schedule('nh-sponsorship-renewals', '0 6 * * *',
  $$SELECT public.process_sponsorship_renewals()$$);

-- Keep cron history from growing forever: weekly purge of runs > 14 days.
SELECT cron.unschedule(jobid) FROM cron.job WHERE jobname = 'nh-cron-history-cleanup';
SELECT cron.schedule('nh-cron-history-cleanup', '0 5 * * 0',
  $$DELETE FROM cron.job_run_details WHERE end_time < now() - interval '14 days'$$);
