-- Milestone 2.1: profile ratings.
-- profiles.average_rating / review_count are read by the app and by
-- get_nearby_peers but never existed. They are now maintained from
-- public.reviews by trigger and cannot be written by clients.

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS average_rating numeric(3,2),
  ADD COLUMN IF NOT EXISTS review_count integer NOT NULL DEFAULT 0;

-- ---------------------------------------------------------------------
-- 1. Recompute one user's rating from their received reviews.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.refresh_profile_rating(p_user uuid)
RETURNS void
LANGUAGE sql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  UPDATE public.profiles p
     SET average_rating = s.avg_rating,
         review_count   = s.cnt
    FROM (SELECT round(avg(r.rating)::numeric, 2) AS avg_rating,
                 count(*)::int                  AS cnt
            FROM public.reviews r
           WHERE r.reviewee_id = p_user) s
   WHERE p.user_id = p_user
     AND (p.average_rating IS DISTINCT FROM s.avg_rating
          OR p.review_count IS DISTINCT FROM s.cnt);
$$;

REVOKE ALL ON FUNCTION public.refresh_profile_rating(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.reviews_refresh_rating()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    PERFORM public.refresh_profile_rating(OLD.reviewee_id);
  END IF;
  IF TG_OP IN ('INSERT', 'UPDATE')
     AND (TG_OP = 'INSERT' OR NEW.reviewee_id IS DISTINCT FROM OLD.reviewee_id
          OR NEW.rating IS DISTINCT FROM OLD.rating) THEN
    PERFORM public.refresh_profile_rating(NEW.reviewee_id);
  END IF;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS reviews_refresh_rating ON public.reviews;
CREATE TRIGGER reviews_refresh_rating
  AFTER INSERT OR UPDATE OF rating, reviewee_id OR DELETE ON public.reviews
  FOR EACH ROW EXECUTE FUNCTION public.reviews_refresh_rating();

-- ---------------------------------------------------------------------
-- 2. Reviews integrity: ratings now drive what everyone sees.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.guard_review_write()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    IF NEW.reviewer_id IS DISTINCT FROM auth.uid() THEN
      RAISE EXCEPTION 'You can only post reviews as yourself' USING ERRCODE = '42501';
    END IF;
    IF NEW.reviewee_id = NEW.reviewer_id THEN
      RAISE EXCEPTION 'You cannot review yourself' USING ERRCODE = '22023';
    END IF;
    IF NEW.rating IS NULL OR NEW.rating < 1 OR NEW.rating > 5 THEN
      RAISE EXCEPTION 'Rating must be between 1 and 5' USING ERRCODE = '22023';
    END IF;
  ELSE
    -- Only the reply may change after posting (by the reviewee).
    IF NEW.reviewer_id IS DISTINCT FROM OLD.reviewer_id
       OR NEW.reviewee_id IS DISTINCT FROM OLD.reviewee_id
       OR NEW.rating IS DISTINCT FROM OLD.rating
       OR NEW.appointment_id IS DISTINCT FROM OLD.appointment_id THEN
      IF NOT public.is_admin() THEN
        RAISE EXCEPTION 'Reviews cannot be edited' USING ERRCODE = '42501';
      END IF;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS guard_review_write ON public.reviews;
CREATE TRIGGER guard_review_write
  BEFORE INSERT OR UPDATE ON public.reviews
  FOR EACH ROW EXECUTE FUNCTION public.guard_review_write();

-- One review per appointment per reviewer (appointment-less reviews unaffected).
-- Skipped if existing data already has duplicates.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.reviews
                  WHERE appointment_id IS NOT NULL
                  GROUP BY reviewer_id, appointment_id HAVING count(*) > 1) THEN
    CREATE UNIQUE INDEX IF NOT EXISTS reviews_one_per_appointment
      ON public.reviews (reviewer_id, appointment_id)
      WHERE appointment_id IS NOT NULL;
  ELSE
    RAISE NOTICE 'reviews has duplicate (reviewer, appointment) rows; unique index skipped';
  END IF;
END $$;

-- ---------------------------------------------------------------------
-- 3. Clients may not write rating columns (or privileged ones on insert).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.guard_profile_privileged_columns()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN
    RETURN NEW;  -- service_role, postgres, SECURITY DEFINER functions
  END IF;

  IF TG_OP = 'INSERT' THEN
    -- A client-created profile starts with no privileges, money or ratings.
    NEW.wallet_balance     := 0;
    NEW.is_admin           := false;
    NEW.stripe_customer_id := NULL;
    NEW.is_banned          := false;
    NEW.is_verified_tutor  := false;
    NEW.average_rating     := NULL;
    NEW.review_count       := 0;
    -- Self-approval is never allowed; at most a user queues for review.
    IF NEW.verification_status IN ('verified', 'approved') THEN
      NEW.verification_status := 'pending';
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.wallet_balance IS DISTINCT FROM OLD.wallet_balance
     OR NEW.is_admin IS DISTINCT FROM OLD.is_admin
     OR NEW.stripe_customer_id IS DISTINCT FROM OLD.stripe_customer_id
     OR NEW.average_rating IS DISTINCT FROM OLD.average_rating
     OR NEW.review_count IS DISTINCT FROM OLD.review_count THEN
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
  BEFORE INSERT OR UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.guard_profile_privileged_columns();

-- ---------------------------------------------------------------------
-- 4. Backfill from existing reviews.
-- ---------------------------------------------------------------------
DO $$
DECLARE u uuid;
BEGIN
  FOR u IN SELECT DISTINCT reviewee_id FROM public.reviews WHERE reviewee_id IS NOT NULL LOOP
    PERFORM public.refresh_profile_rating(u);
  END LOOP;
END $$;
