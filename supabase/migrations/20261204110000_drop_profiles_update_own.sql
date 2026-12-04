-- Profile edits are not supported through PostgREST, so users must not update their own row.
DROP POLICY IF EXISTS "profiles_update_own" ON public.profiles;
