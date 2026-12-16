-- Milestone 2.2: profile privacy.
--
-- Until now any signed-in user could read every column of every profile
-- (wallet balance, push token, Stripe customer, address, exact location,
-- verification document path, moderation flags). After this migration:
--   * public.profiles rows are readable only by their owner and admins;
--   * other users are read through public.public_profiles, an allow-list
--     of display columns (new profile columns are private by default);
--   * locations of others are only available via get_nearby_peers().

-- ---------------------------------------------------------------------
-- 1. Public view (allow-list). Runs with the view owner's rights so it can
--    expose these columns of every non-banned profile, and nothing else.
-- ---------------------------------------------------------------------
DROP VIEW IF EXISTS public.public_profiles;
CREATE VIEW public.public_profiles
WITH (security_barrier = true)
AS
SELECT p.user_id,
       p.full_name,
       p.avatar_url,
       p.bio,
       p.intent_tag,
       p.current_classes,
       p.is_tutor,
       p.is_verified_tutor,
       p.is_business_owner,
       p.hourly_rate,
       p.university_id,
       p.average_rating,
       p.review_count,
       p.study_style_social,
       p.study_style_temporal,
       p.is_active,
       p.last_updated
  FROM public.profiles p
 WHERE coalesce(p.is_banned, false) = false;

COMMENT ON VIEW public.public_profiles IS
  'Display-safe columns of other users. Intentionally owner-rights (bypasses profiles RLS); add columns only if safe for every signed-in user.';

REVOKE ALL ON public.public_profiles FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.public_profiles TO authenticated, service_role;

-- ---------------------------------------------------------------------
-- 2. profiles: owner or admin only.
-- ---------------------------------------------------------------------
DO $$
DECLARE pol record;
BEGIN
  FOR pol IN SELECT policyname FROM pg_policies
              WHERE schemaname = 'public' AND tablename = 'profiles' AND cmd = 'SELECT'
  LOOP
    EXECUTE format('DROP POLICY %I ON public.profiles', pol.policyname);
  END LOOP;

  -- An ALL policy with USING (true) would still expose every row; flag it.
  FOR pol IN SELECT policyname FROM pg_policies
              WHERE schemaname = 'public' AND tablename = 'profiles'
                AND cmd = 'ALL' AND (qual IS NULL OR qual = 'true')
  LOOP
    RAISE WARNING 'profiles policy % (ALL, USING true) still allows reading every row', pol.policyname;
  END LOOP;
END $$;

CREATE POLICY "Users read own profile; admins read all" ON public.profiles
  FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_admin());

-- ---------------------------------------------------------------------
-- 3. get_nearby_peers: also return study styles (used by Constellation).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_nearby_peers(
    p_lat DOUBLE PRECISION,
    p_long DOUBLE PRECISION,
    p_radius_m INTEGER DEFAULT 20000,
    p_limit INTEGER DEFAULT 200,
    p_active_minutes INTEGER DEFAULT 30
)
RETURNS SETOF jsonb
LANGUAGE plpgsql STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
    v_me UUID := auth.uid();
    v_radius DOUBLE PRECISION := LEAST(GREATEST(COALESCE(p_radius_m, 20000), 100), 50000);
    v_limit INTEGER := LEAST(GREATEST(COALESCE(p_limit, 200), 1), 300);
    v_minutes INTEGER := LEAST(GREATEST(COALESCE(p_active_minutes, 30), 1), 120);
    v_dlat DOUBLE PRECISION;
    v_dlong DOUBLE PRECISION;
    v_public_cols TEXT[] := ARRAY[
      'user_id', 'full_name', 'avatar_url', 'bio', 'is_tutor',
      'is_verified_tutor', 'is_business_owner', 'current_classes',
      'intent_tag', 'university_id', 'average_rating', 'review_count',
      'hourly_rate', 'study_style_social', 'study_style_temporal',
      'lat', 'long', 'last_updated'
    ];
BEGIN
    IF v_me IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
    IF p_lat IS NULL OR p_long IS NULL
       OR p_lat NOT BETWEEN -90 AND 90 OR p_long NOT BETWEEN -180 AND 180 THEN
        RAISE EXCEPTION 'Invalid coordinates';
    END IF;

    v_dlat := v_radius / 111320.0;
    v_dlong := v_radius / (111320.0 * GREATEST(cos(radians(p_lat)), 0.01));

    RETURN QUERY
    SELECT (SELECT jsonb_object_agg(e.key, e.value)
            FROM jsonb_each(to_jsonb(p)) e
            WHERE e.key = ANY (v_public_cols))
    FROM public.profiles p
    WHERE p.user_id <> v_me
      AND p.lat IS NOT NULL AND p.long IS NOT NULL
      AND p.last_updated > now() - make_interval(mins => v_minutes)
      AND p.lat BETWEEN p_lat - v_dlat AND p_lat + v_dlat
      AND p.long BETWEEN p_long - v_dlong AND p_long + v_dlong
      AND COALESCE((to_jsonb(p) ->> 'is_banned')::boolean, false) = false
      AND COALESCE((to_jsonb(p) ->> 'is_active')::boolean, true) = true
      AND NOT EXISTS (
        SELECT 1 FROM public.blocked_users b
        WHERE (b.blocker_id = v_me AND b.blocked_id = p.user_id)
           OR (b.blocker_id = p.user_id AND b.blocked_id = v_me)
      )
      AND 2 * 6371000 * asin(sqrt(
            power(sin(radians(p.lat - p_lat) / 2), 2) +
            cos(radians(p_lat)) * cos(radians(p.lat)) *
            power(sin(radians(p.long - p_long) / 2), 2)
          )) <= v_radius
    ORDER BY power(p.lat - p_lat, 2) + power((p.long - p_long) * cos(radians(p_lat)), 2)
    LIMIT v_limit;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.get_nearby_peers(double precision, double precision, integer, integer, integer) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.get_nearby_peers(double precision, double precision, integer, integer, integer) TO authenticated;
