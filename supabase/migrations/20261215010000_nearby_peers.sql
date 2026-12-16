-- =====================================================================
-- Nearby peers for the map (2026-12-15)
--
-- Replaces the client streaming the ENTIRE profiles table (every column,
-- every user, re-sent on every location write). Returns only recently
-- active users within a radius, only public columns, closest first, capped.
-- Blocked users are excluded in both directions.
-- =====================================================================

-- Speeds up the "active recently" filter.
CREATE INDEX IF NOT EXISTS idx_profiles_last_updated
  ON public.profiles (last_updated DESC)
  WHERE lat IS NOT NULL AND long IS NOT NULL;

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
    -- Only these columns ever leave the server (allow-list, so columns added
    -- to profiles later are private by default).
    v_public_cols TEXT[] := ARRAY[
      'user_id', 'full_name', 'avatar_url', 'bio', 'is_tutor',
      'is_verified_tutor', 'is_business_owner', 'current_classes',
      'intent_tag', 'university_id', 'average_rating', 'review_count',
      'hourly_rate', 'lat', 'long', 'last_updated'
    ];
BEGIN
    IF v_me IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
    IF p_lat IS NULL OR p_long IS NULL
       OR p_lat NOT BETWEEN -90 AND 90 OR p_long NOT BETWEEN -180 AND 180 THEN
        RAISE EXCEPTION 'Invalid coordinates';
    END IF;

    -- Bounding box first (cheap), exact distance second.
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
