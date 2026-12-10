-- Issue #87: guarantee the roles required by the member lifecycle RPCs
-- (initialize_member needs '仮部員', retire_member needs 'OB・OG') exist in
-- every environment. Idempotent: checks by name only (any accounting group)
-- so it never creates a duplicate that would break the RPCs' "exactly one"
-- checks.
INSERT INTO public.roles (name, type, accounting_group_id)
SELECT v.name, 'general', NULL
FROM (VALUES ('仮部員'), ('OB・OG')) AS v(name)
WHERE NOT EXISTS (
  SELECT 1 FROM public.roles r WHERE r.name = v.name
);
