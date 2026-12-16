-- Tracks when summarize-spot-reviews last ran Gemini for a spot, so untrusted
-- callers get the cached summary instead of a new (billed) Gemini call.
ALTER TABLE public.study_spots
  ADD COLUMN IF NOT EXISTS ai_summary_updated_at timestamptz;
