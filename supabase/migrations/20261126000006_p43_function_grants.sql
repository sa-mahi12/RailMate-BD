-- P43 fix-up 2: match the executed grants to the design.
--
-- Found by the post-apply audit on 2026-12-01. `20261126000003` ends each
-- function with `revoke all on function ... from public;` and then grants the
-- one role that needs it. On hosted Supabase that revoke is not enough: the
-- project's default privileges grant EXECUTE on every new function in `public`
-- to `anon`, `authenticated` and `service_role` explicitly, so anon kept an
-- EXECUTE grant on all 18 P43 functions. `docs/P43_DATABASE_GATE.md` claims
-- "execute is revoked from public and granted only to the role that needs it",
-- which was only true for `reorder_post_attachments` (file 2 revokes anon
-- explicitly).
--
-- Nothing was exploitable: every member/staff RPC checks `auth.uid()` itself and
-- anon got UNAUTHENTICATED/FORBIDDEN on all of them (recorded in the gate doc,
-- section 6). This migration removes the wider grant anyway, so the executed
-- state matches the documented one and a future edit cannot turn an internal
-- guard into the only line of defence.
--
-- Kept for anon on purpose: is_staff, is_blocked, my_staff_identity (the
-- signed-out gate must answer neutrally) and post_media_visible (the Storage
-- read policy is evaluated for anon when a signed URL is requested).
--
-- Reverse (manual, only if needed): grant execute back to anon for the same
-- signatures, i.e. `grant execute on function public.<fn>(<args>) to anon;`.

begin;

revoke execute on function public.submit_report(text, uuid, text, text) from anon;
revoke execute on function public.moderation_queue(text, text, text, integer) from anon;
revoke execute on function public.moderation_case(uuid) from anon;
revoke execute on function public.moderation_decide(uuid, text, text, text) from anon;
revoke execute on function public.moderation_audit(text, integer) from anon;
revoke execute on function public.my_report_receipts() from anon;
revoke execute on function public.block_user(uuid) from anon;
revoke execute on function public.unblock_user(uuid) from anon;
revoke execute on function public.my_blocks() from anon;
revoke execute on function public.staff_role() from anon;
revoke execute on function public.is_suspended() from anon;
revoke execute on function public.reorder_post_attachments(uuid, uuid[]) from anon;

commit;
