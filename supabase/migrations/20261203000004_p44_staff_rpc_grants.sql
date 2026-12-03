-- P44 - lock the staff administration RPCs down to signed-in callers
--
-- `revoke all ... from public` is not enough on Supabase: new functions also
-- receive explicit EXECUTE grants for `anon`, `authenticated` and
-- `service_role` from the project's default privileges. A probe confirmed that
-- anon could still invoke `staff_admin_list()` (it failed with UNAUTHENTICATED
-- inside the guard, so nothing leaked, but the function was reachable).
--
-- This migration removes the anonymous grant from every P44 staff RPC and from
-- the internal guard. `authenticated` keeps EXECUTE because the RPCs do their
-- own `is_staff('roles_manage')` check.
--
-- Rollback:
--   grant execute on function public.staff_admin_list() to anon;  -- etc.

revoke all on function public.staff_admin_guard() from public, anon, authenticated;
revoke all on function public.staff_admin_list() from public, anon;
revoke all on function public.staff_admin_search(text) from public, anon;
revoke all on function public.staff_grant_role(uuid, text) from public, anon;
revoke all on function public.staff_revoke_role(uuid) from public, anon;
revoke all on function public.staff_set_capability(uuid, text, boolean) from public, anon;
revoke all on function public.staff_admin_audit(integer) from public, anon;

grant execute on function public.staff_admin_list() to authenticated;
grant execute on function public.staff_admin_search(text) to authenticated;
grant execute on function public.staff_grant_role(uuid, text) to authenticated;
grant execute on function public.staff_revoke_role(uuid) to authenticated;
grant execute on function public.staff_set_capability(uuid, text, boolean) to authenticated;
grant execute on function public.staff_admin_audit(integer) to authenticated;
