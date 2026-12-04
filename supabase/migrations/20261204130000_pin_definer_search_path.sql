-- Pin the RLS helper functions to an empty search_path. Their object
-- references are schema-qualified in the function bodies.
ALTER FUNCTION public.is_admin() SET search_path = '';
ALTER FUNCTION public.has_role(text) SET search_path = '';
ALTER FUNCTION public.is_club_group(uuid) SET search_path = '';
