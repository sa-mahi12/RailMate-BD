-- P43 moderation console - APPLIED 2026-12-01 (2026-11-26)
--
-- Status: APPLIED to `psuzlyingfmstnyfvlnj` on 2026-12-01. A worker must never
-- apply it; the coordinator does. A full rollback block is at the end of the
-- file.
--
-- Rehearsal finding (2026-12-01): `is_suspended()` was first declared in
-- section 2, before the `user_sanctions` table it reads. A `language sql` body
-- is validated at creation time, so the file aborted with 42P01. The helper now
-- sits directly after its table in section 5. This file was never applied in the
-- broken order.
--
-- Additive and backward compatible: no existing row is deleted or rewritten,
-- and `public.post_reports` / `public.user_reports` (P42) are left exactly as
-- they are. Two intentional behaviour changes are worth naming because they
-- are *tightenings*, not accidents:
--   * anon/authenticated read policies now hide `hidden`/`removed` board rows
--     (there are none on the host today, so nothing visible changes on apply);
--   * P42's `attachments_read using (true)` becomes parent-post-scoped, which
--     is the follow-up that migration itself recorded for "if post moderation
--     is ever added". It is added here.
-- No client that ships today starts failing: nothing currently writes
-- `visibility`, and no block rows exist yet.
--
-- What this adds
--   1. Staff directory: `staff_roles`, `staff_capabilities`, `is_staff(text)`,
--      `staff_role()`. No client read/write policy at all — every read goes
--      through a SECURITY DEFINER RPC so a non-staff client cannot enumerate
--      who is staff.
--   2. One queue: `moderation_cases` (one open case per target),
--      `moderation_reports` (one row per reporter per target, whatever the
--      client), `moderation_actions` (append-only audit trail).
--   3. Content visibility on `posts` / `post_comments` (`visible`, `hidden`,
--      `removed` + `moderated_at` / `moderated_by`) and read policies that
--      expose only `visible` to anon/authenticated while the author still
--      reads their own hidden row.
--   4. Member sanctions (`user_sanctions`): warning or *time-boxed*
--      suspension. There is deliberately no permanent ban: a suspension must
--      expire within 30 days (`user_sanctions_expiry_chk`).
--   5. User blocks (`user_blocks`, `is_blocked`) plus read-policy effects.
--   6. RPCs: `submit_report`, `my_staff_identity`, `moderation_queue`,
--      `moderation_case`, `moderation_decide`, `moderation_audit`,
--      `my_report_receipts`, `block_user`, `unblock_user`, `my_blocks`.
--
-- Two RPCs are beyond the packet's literal list and are called out so review
-- can reject them without hunting: `submit_report` (the client must never
-- write the queue directly, so the unified report path is a function) and
-- `my_staff_identity` (the console gate needs its own role/capabilities in
-- one call; calling `is_staff` per capability would leak nothing but would
-- still be seven round trips).
--
-- Security posture
--   * Every RPC is SECURITY DEFINER with `set search_path to ''`, uses only
--     schema-qualified names, re-checks the caller's capability on every
--     call, and bounds its inputs (page size <= 50, note <= 500, block list
--     <= 500, evidence <= 280 chars, reports/actions per case <= 50).
--   * `moderation_decide` is the only path that hides, removes, warns or
--     suspends, and it always writes a `moderation_actions` row first-class
--     (the audit table is append-only: UPDATE/DELETE raise).
--   * Submitting a report never changes anybody's content or visibility.
--   * No service-role key, no `auth.users` write, no email/phone/Telegram
--     field is exposed to the console; the case detail shows an opaque
--     reporter UUID at most.
--
-- Historic P42 reports are NOT in this queue
--   `public.post_reports` and `public.user_reports` already hold real rows
--   from the shipped client. They are not copied here, so the queue is
--   incomplete for anything reported before this migration is applied. The
--   console must say so in the UI (it does: see the honest note on the
--   overview, queue and My Reports screens) until a reviewed backfill runs.
--   A commented draft of that backfill is at the end of this file; it is
--   deliberately inert and needs a reason/target mapping review first.
--
-- Objects added
--   tables:   staff_roles, staff_capabilities, moderation_cases,
--             moderation_reports, moderation_actions, user_sanctions,
--             user_blocks
--   columns:  posts.visibility / moderated_at / moderated_by
--             post_comments.visibility / moderated_at / moderated_by
--   funcs:    staff_role, is_staff, is_suspended, is_blocked,
--             moderation_actions_append_only (trigger fn),
--             staff_roles_last_admin_guard (trigger fn),
--             guard_content_visibility (trigger fn),
--             reset_content_moderation_on_insert (trigger fn), submit_report,
--             my_staff_identity, moderation_queue, moderation_case,
--             moderation_decide, moderation_audit, my_report_receipts,
--             block_user, unblock_user, my_blocks
--   policies: posts_read, posts_insert_own, comments_read,
--             comments_insert_own, attachments_read (replaced, tightened),
--             user_blocks_read_own / insert_own / delete_own,
--             sanctions_read_own
--   views:    public_profile_cards (blocked-card filter), public_post_stats
--             (visible posts only) — same columns, same grants

begin;

-- ---------------------------------------------------------------------------
-- 1. Staff directory (RPC-readable only)
-- ---------------------------------------------------------------------------

create table if not exists public.staff_roles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null check (role in ('ADMIN', 'MODERATOR')),
  granted_by uuid references auth.users(id) on delete set null,
  granted_at timestamptz not null default now()
);

create table if not exists public.staff_capabilities (
  user_id uuid not null references auth.users(id) on delete cascade,
  capability text not null check (
    capability in (
      'reports_review',
      'content_hide',
      'content_remove',
      'members_warn',
      'members_suspend',
      'audit_read',
      'roles_manage',
      'settings_manage'
    )
  ),
  granted_by uuid references auth.users(id) on delete set null,
  granted_at timestamptz not null default now(),
  primary key (user_id, capability)
);

comment on table public.staff_roles is
  'P43 staff directory. ADMIN implies every capability in code '
  '(public.is_staff); MODERATOR needs explicit staff_capabilities rows. '
  'There is no client policy: reads happen only through SECURITY DEFINER '
  'RPCs (my_staff_identity), and no RPC grants or revokes a role in this '
  'release.';

comment on table public.staff_capabilities is
  'P43 per-capability grants for MODERATOR accounts. ADMIN ignores this '
  'table (is_staff returns true for any capability). Reserved capability '
  'names roles_manage / settings_manage exist so a later release can add '
  'role management without a schema change; no screen offers them yet.';

alter table public.staff_roles enable row level security;
alter table public.staff_capabilities enable row level security;

-- Default Supabase grants would otherwise expose these to PostgREST.
revoke all on public.staff_roles from anon, authenticated;
revoke all on public.staff_capabilities from anon, authenticated;

-- A staff list is never readable by clients: no policy is created on either
-- table, and the only readers are the SECURITY DEFINER functions below.

-- Removing or demoting the last ADMIN is refused at the table, so no RPC can
-- ever leave the project with zero administrators.
create or replace function public.staff_roles_last_admin_guard()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_admins integer;
begin
  if tg_op = 'DELETE' then
    if old.role <> 'ADMIN' then
      return old;
    end if;
    select count(*) into v_admins
    from public.staff_roles r
    where r.role = 'ADMIN' and r.user_id <> old.user_id;
    if v_admins = 0 then
      raise exception 'LAST_ADMIN_PROTECTED'
        using errcode = 'P0001',
              hint = 'Grant ADMIN to another account first.';
    end if;
    return old;
  end if;

  if new.role = 'ADMIN' then
    return new;
  end if;
  select count(*) into v_admins
  from public.staff_roles r
  where r.role = 'ADMIN' and r.user_id <> new.user_id;
  if v_admins = 0 then
    raise exception 'LAST_ADMIN_PROTECTED'
      using errcode = 'P0001',
            hint = 'Grant ADMIN to another account first.';
  end if;
  return new;
end;
$function$;

drop trigger if exists staff_roles_last_admin on public.staff_roles;
create trigger staff_roles_last_admin
  before update or delete on public.staff_roles
  for each row execute function public.staff_roles_last_admin_guard();

-- ---------------------------------------------------------------------------
-- 2. Capability helpers
-- ---------------------------------------------------------------------------

create or replace function public.staff_role()
returns text
language sql
stable
security definer
set search_path to ''
as $function$
  select r.role
  from public.staff_roles r
  where r.user_id = (select auth.uid());
$function$;

comment on function public.staff_role() is
  'ADMIN, MODERATOR or null for the calling account. Null for anon.';

create or replace function public.is_staff(p_capability text)
returns boolean
language sql
stable
security definer
set search_path to ''
as $function$
  select
    p_capability in (
      'reports_review',
      'content_hide',
      'content_remove',
      'members_warn',
      'members_suspend',
      'audit_read',
      'roles_manage',
      'settings_manage'
    )
    and (
      exists (
        select 1
        from public.staff_roles r
        where r.user_id = (select auth.uid())
          and r.role = 'ADMIN'
      )
      or exists (
        select 1
        from public.staff_capabilities c
        where c.user_id = (select auth.uid())
          and c.capability = p_capability
      )
    );
$function$;

comment on function public.is_staff(text) is
  'True when the caller is ADMIN or holds the named capability. An unknown '
  'capability name is false. Re-checked inside every moderation RPC.';

-- `public.is_suspended()` is defined in section 5, immediately after the
-- `user_sanctions` table it reads: this file is executed top-to-bottom and a
-- `language sql` function body is validated at creation time.

-- ---------------------------------------------------------------------------
-- 3. One queue: cases, reports, append-only actions
-- ---------------------------------------------------------------------------

create table if not exists public.moderation_cases (
  id uuid primary key default gen_random_uuid(),
  target_type text not null check (
    target_type in ('post', 'comment', 'profile')
  ),
  target_id uuid not null,
  status text not null default 'open' check (
    status in ('open', 'under_review', 'actioned', 'dismissed')
  ),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  last_report_at timestamptz not null default now()
);

-- At most one live case per target. A re-report after a case was actioned or
-- dismissed opens a fresh case, which is what the audit trail should show.
create unique index if not exists moderation_cases_open_target_uidx
  on public.moderation_cases (target_type, target_id)
  where status in ('open', 'under_review');

create index if not exists moderation_cases_queue_idx
  on public.moderation_cases (status, last_report_at desc, id desc);

comment on table public.moderation_cases is
  'P43 unification target for every report, whatever the client. A case is '
  'opened by submit_report and is never actioned by the act of reporting.';

create table if not exists public.moderation_reports (
  id uuid primary key default gen_random_uuid(),
  case_id uuid references public.moderation_cases(id) on delete set null,
  reporter_id uuid not null references public.profiles(id) on delete cascade,
  target_type text not null check (
    target_type in ('post', 'comment', 'profile')
  ),
  target_id uuid not null,
  reason text not null check (
    reason in (
      'spam',
      'harassment',
      'misinformation',
      'unsafe_media',
      'impersonation',
      'other'
    )
  ),
  details text,
  state text not null default 'open' check (
    state in ('open', 'resolved', 'dismissed')
  ),
  created_at timestamptz not null default now(),
  constraint moderation_reports_details_chk check (
    details is null or char_length(details) <= 500
  ),
  constraint moderation_reports_one_per_reporter unique (
    reporter_id,
    target_type,
    target_id
  )
);

create index if not exists moderation_reports_case_idx
  on public.moderation_reports (case_id, created_at desc);

create index if not exists moderation_reports_reporter_idx
  on public.moderation_reports (reporter_id, created_at desc);

comment on table public.moderation_reports is
  'P43 unified report row. One row per reporter per target: a repeat report '
  'updates the existing row (reason/details/created_at) rather than adding a '
  'duplicate. case_id is nullable only so a hard case delete never cascades '
  'reporter history away; submit_report always sets it.';

create table if not exists public.moderation_actions (
  id uuid primary key default gen_random_uuid(),
  case_id uuid not null references public.moderation_cases(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete restrict,
  action text not null check (
    action in ('dismiss', 'hide', 'restore', 'remove', 'warn', 'suspend')
  ),
  target_type text not null check (
    target_type in ('post', 'comment', 'profile')
  ),
  target_id uuid not null,
  reason_code text not null check (
    reason_code in (
      'spam',
      'harassment',
      'misinformation',
      'unsafe_media',
      'impersonation',
      'off_topic',
      'duplicate',
      'no_violation',
      'other'
    )
  ),
  note text,
  before_state jsonb not null default '{}'::jsonb,
  after_state jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  constraint moderation_actions_note_chk check (
    note is null or char_length(note) <= 500
  )
);

create index if not exists moderation_actions_audit_idx
  on public.moderation_actions (created_at desc, id desc);

create index if not exists moderation_actions_case_idx
  on public.moderation_actions (case_id, created_at desc);

comment on table public.moderation_actions is
  'P43 append-only moderation audit. There is no update or delete path: '
  'UPDATE/DELETE raise MODERATION_AUDIT_IMMUTABLE, and no role is granted '
  'them. actor_id uses ON DELETE RESTRICT so a staff account with history '
  'cannot be deleted; remove the modern role instead.';

create or replace function public.moderation_actions_append_only()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  raise exception 'MODERATION_AUDIT_IMMUTABLE'
    using errcode = 'P0001',
          hint = 'Moderation history is append-only; record a new action.';
end;
$function$;

drop trigger if exists moderation_actions_immutable on public.moderation_actions;
create trigger moderation_actions_immutable
  before update or delete on public.moderation_actions
  for each row execute function public.moderation_actions_append_only();

-- All three queue tables are RPC-only. RLS plus an explicit revoke means even
-- a mistake in a future policy cannot expose them to PostgREST.
alter table public.moderation_cases enable row level security;
alter table public.moderation_reports enable row level security;
alter table public.moderation_actions enable row level security;

revoke all on public.moderation_cases from anon, authenticated;
revoke all on public.moderation_reports from anon, authenticated;
revoke all on public.moderation_actions from anon, authenticated;

-- Belt and braces for the audit trail: no role may update or delete a row even
-- if a later migration grants something broader by accident.
revoke update, delete on public.moderation_actions from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Visibility columns on board content
-- ---------------------------------------------------------------------------

alter table public.posts
  add column if not exists visibility text not null default 'visible',
  add column if not exists moderated_at timestamptz,
  add column if not exists moderated_by uuid
    references auth.users(id) on delete set null;

alter table public.post_comments
  add column if not exists visibility text not null default 'visible',
  add column if not exists moderated_at timestamptz,
  add column if not exists moderated_by uuid
    references auth.users(id) on delete set null;

do $block$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'posts_visibility_chk'
      and conrelid = 'public.posts'::regclass
  ) then
    alter table public.posts
      add constraint posts_visibility_chk
      check (visibility in ('visible', 'hidden', 'removed'));
  end if;

  if not exists (
    select 1 from pg_constraint
    where conname = 'post_comments_visibility_chk'
      and conrelid = 'public.post_comments'::regclass
  ) then
    alter table public.post_comments
      add constraint post_comments_visibility_chk
      check (visibility in ('visible', 'hidden', 'removed'));
  end if;
end;
$block$;

create index if not exists posts_visible_feed_idx
  on public.posts (created_at desc, id desc)
  where visibility = 'visible';

create index if not exists post_comments_visible_idx
  on public.post_comments (post_id, created_at desc)
  where visibility = 'visible';

comment on column public.posts.visibility is
  'P43: visible = shown to everyone; hidden = withheld from readers while the '
  'author and staff can still see it; removed = withheld everywhere except '
  'staff evidence. Only moderation_decide writes this column.';
comment on column public.post_comments.visibility is
  'P43: same three states as posts.visibility.';

-- The P42 own-row UPDATE policies have no column restriction, so without this
-- guard an author could simply PATCH `visibility` back to 'visible' after a
-- staff decision (or hide their own row to dodge a report). Only staff with
-- content_hide (or content_remove), moderation_decide and the service role may
-- move these three columns; an ordinary edit of the row still passes.
create or replace function public.guard_content_visibility()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if new.visibility is distinct from old.visibility
     or new.moderated_at is distinct from old.moderated_at
     or new.moderated_by is distinct from old.moderated_by then
    if (select auth.uid()) is not null
       and not (
         public.is_staff('content_hide')
         or public.is_staff('content_remove')
       ) then
      raise exception 'VISIBILITY_STAFF_ONLY'
        using errcode = 'P0001',
              hint = 'Report the content; moderation is staff-only.';
    end if;
  end if;
  return new;
end;
$function$;

-- New content is always born visible and unmoderated, even if the client sends
-- `visibility`/`moderated_*` keys: a member can neither pre-hide their own row
-- (for example to dodge a report) nor attribute a fake moderation decision to a
-- staff id. Staff act only through moderation_decide on an existing row.
create or replace function public.reset_content_moderation_on_insert()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  new.visibility := 'visible';
  new.moderated_at := null;
  new.moderated_by := null;
  return new;
end;
$function$;

drop trigger if exists posts_moderation_reset_insert on public.posts;
create trigger posts_moderation_reset_insert
  before insert on public.posts
  for each row execute function public.reset_content_moderation_on_insert();

drop trigger if exists post_comments_moderation_reset_insert
  on public.post_comments;
create trigger post_comments_moderation_reset_insert
  before insert on public.post_comments
  for each row execute function public.reset_content_moderation_on_insert();

drop trigger if exists posts_visibility_guard on public.posts;
create trigger posts_visibility_guard
  before update on public.posts
  for each row execute function public.guard_content_visibility();

drop trigger if exists post_comments_visibility_guard on public.post_comments;
create trigger post_comments_visibility_guard
  before update on public.post_comments
  for each row execute function public.guard_content_visibility();

-- ---------------------------------------------------------------------------
-- 5. Member sanctions (no permanent ban)
-- ---------------------------------------------------------------------------

create table if not exists public.user_sanctions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles(id) on delete cascade,
  kind text not null check (kind in ('warning', 'suspension')),
  reason_code text not null check (
    reason_code in (
      'spam',
      'harassment',
      'misinformation',
      'unsafe_media',
      'impersonation',
      'off_topic',
      'duplicate',
      'no_violation',
      'other'
    )
  ),
  note text,
  created_at timestamptz not null default now(),
  expires_at timestamptz,
  issued_by uuid references auth.users(id) on delete set null,
  constraint user_sanctions_note_chk check (
    note is null or char_length(note) <= 500
  ),
  -- No permanent ban: a suspension must expire within 30 days of issue.
  constraint user_sanctions_expiry_chk check (
    (
      kind = 'warning'
      and (expires_at is null or expires_at > created_at)
    )
    or (
      kind = 'suspension'
      and expires_at is not null
      and expires_at > created_at
      and expires_at <= created_at + interval '30 days'
    )
  )
);

create index if not exists user_sanctions_user_idx
  on public.user_sanctions (user_id, created_at desc);

comment on table public.user_sanctions is
  'P43 member sanctions. Warnings are informational; suspensions are always '
  'time-boxed (<= 30 days) and only stop new posts/comments — they never '
  'delete or hide existing content and there is no permanent ban.';

alter table public.user_sanctions enable row level security;

revoke all on public.user_sanctions from anon, authenticated;
grant select on public.user_sanctions to authenticated;

drop policy if exists sanctions_read_own on public.user_sanctions;
create policy sanctions_read_own on public.user_sanctions
  for select to authenticated
  using (user_id = (select auth.uid()));

-- A suspension is time-boxed by user_sanctions_expiry_chk; this helper is
-- only used to stop a suspended member from adding new content. Existing
-- content is never deleted by a suspension.
--
-- Deliberately takes no argument: it answers only for the caller, so no client
-- can probe whether some other account is suspended.
--
-- Defined here, not with the other identity helpers: a `language sql` body is
-- validated when the function is created, so `user_sanctions` must already
-- exist. Rehearsed against the hosted schema on 2026-12-01; declaring it before
-- its table fails the whole migration with 42P01.
create or replace function public.is_suspended()
returns boolean
language sql
stable
security definer
set search_path to ''
as $function$
  select exists (
    select 1
    from public.user_sanctions s
    where s.user_id = (select auth.uid())
      and s.kind = 'suspension'
      and s.expires_at > now()
  );
$function$;

-- ---------------------------------------------------------------------------
-- 6. User blocks
-- ---------------------------------------------------------------------------

create table if not exists public.user_blocks (
  blocker_id uuid not null references auth.users(id) on delete cascade,
  blocked_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  constraint user_blocks_no_self check (blocker_id <> blocked_id)
);

create index if not exists user_blocks_blocked_idx
  on public.user_blocks (blocked_id, blocker_id);

comment on table public.user_blocks is
  'P43 one-way block: blocker_id no longer wants blocked_id to reach them. '
  'Exact semantics (enforced in the read policies below): the blocked account '
  'cannot read the blocker''s public profile card, attribution, posts, '
  'comments or post attachments, and cannot comment on the blocker''s posts. '
  'The blocker still sees the blocked account publicly, and an anonymous '
  'reader is unaffected. Blocks are never announced to the other account.';

alter table public.user_blocks enable row level security;

revoke all on public.user_blocks from anon, authenticated;
grant select, insert, delete on public.user_blocks to authenticated;

drop policy if exists user_blocks_read_own on public.user_blocks;
create policy user_blocks_read_own on public.user_blocks
  for select to authenticated
  using (blocker_id = (select auth.uid()));

drop policy if exists user_blocks_insert_own on public.user_blocks;
create policy user_blocks_insert_own on public.user_blocks
  for insert to authenticated
  with check (
    blocker_id = (select auth.uid())
    and blocked_id <> (select auth.uid())
  );

drop policy if exists user_blocks_delete_own on public.user_blocks;
create policy user_blocks_delete_own on public.user_blocks
  for delete to authenticated
  using (blocker_id = (select auth.uid()));

-- Directional check: does p_blocker block p_blocked? The caller must be one of
-- the two accounts, so this is never a general block oracle.
create or replace function public.is_blocked(p_blocker uuid, p_blocked uuid)
returns boolean
language sql
stable
security definer
set search_path to ''
as $function$
  select exists (
    select 1
    from public.user_blocks b
    where b.blocker_id = p_blocker
      and b.blocked_id = p_blocked
      and (select auth.uid()) in (p_blocker, p_blocked)
  );
$function$;

comment on function public.is_blocked(uuid, uuid) is
  'Directional block probe used by the P43 read policies. Only the two '
  'accounts involved can get a true answer; anyone else sees false.';

-- Helper privileges. Policies run with the caller's EXECUTE rights, so the
-- three helpers a read policy calls must stay callable; each exposes only the
-- caller's own facts. The trigger functions are never callable directly.
revoke all on function public.is_staff(text) from public;
grant execute on function public.is_staff(text) to anon, authenticated;
revoke all on function public.staff_role() from public;
grant execute on function public.staff_role() to authenticated;
revoke all on function public.is_suspended() from public;
grant execute on function public.is_suspended() to authenticated;
revoke all on function public.is_blocked(uuid, uuid) from public;
grant execute on function public.is_blocked(uuid, uuid) to anon, authenticated;
revoke all on function public.moderation_actions_append_only() from public;
revoke all on function public.staff_roles_last_admin_guard() from public;
revoke all on function public.guard_content_visibility() from public;
revoke all on function public.reset_content_moderation_on_insert() from public;

-- ---------------------------------------------------------------------------
-- 7. Read surfaces: visible content only, blocked readers excluded
-- ---------------------------------------------------------------------------
-- The author keeps their own row (`user_id = auth.uid()`), staff read through
-- SECURITY DEFINER, and anon never gets a blocked filter (a null uid cannot
-- be blocked).

drop policy if exists posts_read on public.posts;
create policy posts_read on public.posts
  for select to anon, authenticated
  using (
    (visibility = 'visible' or user_id = (select auth.uid()))
    and (
      (select auth.uid()) is null
      or not public.is_blocked(user_id, (select auth.uid()))
    )
  );

drop policy if exists comments_read on public.post_comments;
create policy comments_read on public.post_comments
  for select to anon, authenticated
  using (
    (visibility = 'visible' or user_id = (select auth.uid()))
    and (
      (select auth.uid()) is null
      or not public.is_blocked(
        (select p.user_id from public.posts p where p.id = post_id),
        (select auth.uid())
      )
    )
    -- A comment is only readable when its post is readable by the caller, so
    -- a hidden post never leaks its thread.
    and exists (
      select 1 from public.posts p where p.id = post_id
    )
  );

drop policy if exists posts_insert_own on public.posts;
create policy posts_insert_own on public.posts
  for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and not public.is_suspended()
  );

drop policy if exists comments_insert_own on public.post_comments;
create policy comments_insert_own on public.post_comments
  for insert to authenticated
  with check (
    user_id = (select auth.uid())
    and not public.is_suspended()
    -- The parent post must be readable by the commenter: visible to everyone,
    -- or their own row (an author keeps their own thread on a hidden post).
    and exists (
      select 1
      from public.posts p
      where p.id = post_id
        and (
          p.visibility = 'visible'
          or p.user_id = (select auth.uid())
        )
        and not public.is_blocked(p.user_id, (select auth.uid()))
    )
  );

-- P42 shipped `attachments_read using (true)` and noted it "must be revisited
-- if post moderation is ever added". It is added now, so an attachment is only
-- readable while its parent post is readable (the posts policy above also
-- applies inside this subquery).
drop policy if exists attachments_read on public.post_attachments;
create policy attachments_read on public.post_attachments
  for select to anon, authenticated
  using (
    exists (
      select 1 from public.posts p where p.id = post_id
    )
  );

-- The public card of an account that blocked the reader is unavailable. Same
-- columns, same grants; only a WHERE clause is added.
create or replace view public.public_profile_cards
with (security_invoker = false) as
select
  p.id,
  u.username,
  p.display_name,
  p.created_at as joined_at,
  (
    select count(*)
    from public.posts po
    where po.user_id = p.id
      and po.visibility = 'visible'
  ) as post_count
from public.profiles p
left join public.usernames u on u.user_id = p.id
where
  (select auth.uid()) is null
  or not public.is_blocked(p.id, (select auth.uid()));

comment on view public.public_profile_cards is
  'Safe public author identity for the Journey Board and public website. '
  'Never add email, phone, Telegram, auth metadata or booking fields here. '
  'P43: post_count ignores hidden/removed rows and an account that blocked '
  'the reader is not returned.';

-- Hidden/removed posts keep their rows (staff evidence, author view) but stop
-- contributing public aggregates.
create or replace view public.public_post_stats
with (security_invoker = false) as
select
  p.id as post_id,
  (
    select count(*) from public.post_reactions r
    where r.post_id = p.id and r.reaction = 'LIKE'
  ) as like_count,
  (
    select count(*) from public.post_reactions r
    where r.post_id = p.id and r.reaction = 'DISLIKE'
  ) as dislike_count,
  (
    select count(*) from public.post_ratings rt
    where rt.post_id = p.id
  ) as rating_count,
  (
    select round(avg(rt.stars)::numeric, 2) from public.post_ratings rt
    where rt.post_id = p.id
  ) as rating_average,
  (
    select count(*) from public.post_comments c
    where c.post_id = p.id and c.visibility = 'visible'
  ) as comment_count
from public.posts p
where p.visibility = 'visible';

comment on view public.public_post_stats is
  'Aggregate engagement (likes, dislikes, star average/count, comments) for '
  'one post. Read-only; personal reputation is never derived from this. '
  'P43: only visible posts and visible comments are counted.';

-- ---------------------------------------------------------------------------
-- 8. RPC: submit a report through the unified queue
-- ---------------------------------------------------------------------------

create or replace function public.submit_report(
  p_target_type text,
  p_target_id uuid,
  p_reason text,
  p_details text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_details text;
  v_owner uuid;
  v_case_id uuid;
  v_report_id uuid;
  v_state text;
  v_recent integer;
begin
  if v_uid is null then
    raise exception 'UNAUTHENTICATED' using errcode = '42501';
  end if;

  if p_target_type is null
     or p_target_type not in ('post', 'comment', 'profile') then
    raise exception 'INVALID_TARGET_TYPE' using errcode = '22023';
  end if;

  if p_target_id is null then
    raise exception 'INVALID_TARGET' using errcode = '22023';
  end if;

  if p_reason is null
     or p_reason not in (
       'spam',
       'harassment',
       'misinformation',
       'unsafe_media',
       'impersonation',
       'other'
     ) then
    raise exception 'INVALID_REASON' using errcode = '22023';
  end if;

  -- Same per-target reason matrix the P42 clients already offer.
  if p_target_type = 'profile' and p_reason = 'unsafe_media' then
    raise exception 'INVALID_REASON' using errcode = '22023';
  end if;
  if p_target_type <> 'profile' and p_reason = 'impersonation' then
    raise exception 'INVALID_REASON' using errcode = '22023';
  end if;

  v_details := nullif(btrim(coalesce(p_details, '')), '');
  if v_details is not null and char_length(v_details) > 500 then
    raise exception 'DETAILS_TOO_LONG' using errcode = '22023';
  end if;

  if p_target_type = 'post' then
    select p.user_id into v_owner
    from public.posts p where p.id = p_target_id;
  elsif p_target_type = 'comment' then
    select c.user_id into v_owner
    from public.post_comments c where c.id = p_target_id;
  else
    select pr.id into v_owner
    from public.profiles pr where pr.id = p_target_id;
  end if;

  if v_owner is null then
    raise exception 'TARGET_NOT_FOUND' using errcode = 'P0002';
  end if;
  if v_owner = v_uid then
    raise exception 'SELF_REPORT' using errcode = 'P0001';
  end if;

  -- Abuse guard, not moderation: 20 report submissions per account per hour.
  select count(*) into v_recent
  from public.moderation_reports r
  where r.reporter_id = v_uid
    and r.created_at > now() - interval '1 hour';
  if v_recent >= 20 then
    raise exception 'RATE_LIMITED'
      using errcode = 'P0001',
            hint = 'Wait before filing more reports.';
  end if;

  -- Find the live case or open one. Reporting never changes visibility: the
  -- case stays `open` until a staff decision writes moderation_actions.
  insert into public.moderation_cases (target_type, target_id)
  values (p_target_type, p_target_id)
  on conflict (target_type, target_id)
    where status in ('open', 'under_review')
  do update set
    last_report_at = now(),
    updated_at = now()
  returning id into v_case_id;

  insert into public.moderation_reports as r (
    case_id, reporter_id, target_type, target_id, reason, details
  )
  values (
    v_case_id, v_uid, p_target_type, p_target_id, p_reason, v_details
  )
  on conflict (reporter_id, target_type, target_id)
  do update set
    case_id = excluded.case_id,
    reason = excluded.reason,
    details = excluded.details,
    state = 'open',
    created_at = now()
  returning r.id, r.state into v_report_id, v_state;

  return jsonb_build_object(
    'case_id', v_case_id,
    'report_id', v_report_id,
    'state', v_state
  );
end;
$function$;

comment on function public.submit_report(text, uuid, text, text) is
  'P43 unified report path. Validates target/reason, refuses self-report, '
  'opens or reuses the live case, upserts the reporter''s single row, and '
  'never acts on content by itself.';

revoke all on function public.submit_report(text, uuid, text, text)
  from public;
grant execute on function public.submit_report(text, uuid, text, text)
  to authenticated;

-- ---------------------------------------------------------------------------
-- 9. RPC: who am I (console gate)
-- ---------------------------------------------------------------------------

create or replace function public.my_staff_identity()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_role text;
  v_caps jsonb;
begin
  if v_uid is null then
    return jsonb_build_object('role', null, 'capabilities', '[]'::jsonb);
  end if;

  v_role := public.staff_role();

  if v_role = 'ADMIN' then
    v_caps := jsonb_build_array(
      'reports_review', 'content_hide', 'content_remove', 'members_warn',
      'members_suspend', 'audit_read', 'roles_manage', 'settings_manage'
    );
  elsif v_role = 'MODERATOR' then
    select coalesce(jsonb_agg(c.capability order by c.capability), '[]'::jsonb)
    into v_caps
    from public.staff_capabilities c
    where c.user_id = v_uid;
  else
    v_role := null;
    v_caps := '[]'::jsonb;
  end if;

  return jsonb_build_object('role', v_role, 'capabilities', v_caps);
end;
$function$;

comment on function public.my_staff_identity() is
  'Role + effective capabilities for the caller. Returns role null and no '
  'capabilities for a normal account (and for anon), which is what lets the '
  'console gate show a neutral "not available" card without hinting that a '
  'panel exists.';

revoke all on function public.my_staff_identity() from public;
grant execute on function public.my_staff_identity() to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 10. RPC: queue, case detail, decision, audit
-- ---------------------------------------------------------------------------

create or replace function public.moderation_queue(
  p_status text default null,
  p_target_type text default null,
  p_cursor text default null,
  p_limit integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_limit integer;
  v_total integer;
  v_items jsonb;
  v_by_type jsonb;
  v_next text;
  v_cursor_ts timestamptz;
  v_cursor_id uuid;
  v_parts text[];
begin
  if not public.is_staff('reports_review') then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;

  if p_status is not null
     and p_status not in ('open', 'under_review', 'actioned', 'dismissed') then
    raise exception 'INVALID_STATUS' using errcode = '22023';
  end if;

  if p_target_type is not null
     and p_target_type not in ('post', 'comment', 'profile') then
    raise exception 'INVALID_TARGET_TYPE' using errcode = '22023';
  end if;

  v_limit := least(greatest(coalesce(p_limit, 25), 0), 50);

  if p_cursor is not null and p_cursor <> '' then
    v_parts := string_to_array(p_cursor, '|');
    if array_length(v_parts, 1) <> 2 then
      raise exception 'INVALID_CURSOR' using errcode = '22023';
    end if;
    begin
      v_cursor_ts := v_parts[1]::timestamptz;
      v_cursor_id := v_parts[2]::uuid;
    exception when others then
      raise exception 'INVALID_CURSOR' using errcode = '22023';
    end;
  end if;

  select count(*), jsonb_build_object(
    'post', count(*) filter (where c.target_type = 'post'),
    'comment', count(*) filter (where c.target_type = 'comment'),
    'profile', count(*) filter (where c.target_type = 'profile')
  )
  into v_total, v_by_type
  from public.moderation_cases c
  where (p_status is null or c.status = p_status);

  select coalesce(jsonb_agg(item order by sort_ts desc, sort_id desc), '[]'::jsonb)
  into v_items
  from (
    select
      c.last_report_at as sort_ts,
      c.id as sort_id,
      jsonb_build_object(
        'id', c.id,
        'target_type', c.target_type,
        'target_id', c.target_id,
        'status', c.status,
        'created_at', c.created_at,
        'updated_at', c.updated_at,
        'last_report_at', c.last_report_at,
        'report_count', (
          select count(*) from public.moderation_reports r
          where r.case_id = c.id
        ),
        'reasons', (
          select coalesce(jsonb_agg(d.reason order by d.reason), '[]'::jsonb)
          from (
            select distinct r.reason
            from public.moderation_reports r
            where r.case_id = c.id
          ) d
        )
      ) as item
    from public.moderation_cases c
    where (p_status is null or c.status = p_status)
      and (p_target_type is null or c.target_type = p_target_type)
      and (
        p_cursor is null
        or p_cursor = ''
        or (c.last_report_at, c.id) < (v_cursor_ts, v_cursor_id)
      )
    order by c.last_report_at desc, c.id desc
    limit v_limit
  ) q;

  if v_limit > 0 and jsonb_array_length(v_items) >= v_limit then
    v_next := (v_items -> -1 ->> 'last_report_at')
      || '|' || (v_items -> -1 ->> 'id');
  end if;

  return jsonb_build_object(
    'items', v_items,
    'total', v_total,
    'by_type', v_by_type,
    'next_cursor', v_next
  );
end;
$function$;

comment on function public.moderation_queue(text, text, text, integer) is
  'P43 queue page (reports_review). p_cursor is the opaque '
  '"<last_report_at>|<case id>" value returned as next_cursor. total/by_type '
  'counts ignore p_target_type so the overview can show the open split in '
  'one call.';

revoke all on function public.moderation_queue(text, text, text, integer)
  from public;
grant execute on function public.moderation_queue(text, text, text, integer)
  to authenticated;

create or replace function public.moderation_case(p_case_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_case public.moderation_cases;
  v_author uuid;
  v_label text;
  v_body text;
  v_truncated boolean := false;
  v_visibility text := 'visible';
  v_created timestamptz;
  v_target jsonb;
  v_reports jsonb;
  v_actions jsonb;
  v_sanctions jsonb;
begin
  if not public.is_staff('reports_review') then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;

  select * into v_case
  from public.moderation_cases c where c.id = p_case_id;
  if not found then
    raise exception 'CASE_NOT_FOUND' using errcode = 'P0002';
  end if;

  if v_case.target_type = 'post' then
    select p.user_id, left(p.body, 280), char_length(p.body) > 280,
           p.visibility, p.created_at
    into v_author, v_body, v_truncated, v_visibility, v_created
    from public.posts p where p.id = v_case.target_id;
  elsif v_case.target_type = 'comment' then
    select c.user_id, left(c.body, 280), char_length(c.body) > 280,
           c.visibility, c.created_at
    into v_author, v_body, v_truncated, v_visibility, v_created
    from public.post_comments c where c.id = v_case.target_id;
  else
    select pr.id, null::text, false, 'visible'::text, pr.created_at
    into v_author, v_body, v_truncated, v_visibility, v_created
    from public.profiles pr where pr.id = v_case.target_id;
  end if;

  if v_author is not null then
    select coalesce(c.display_name, c.username, 'Traveller') into v_label
    from public.public_profile_cards c where c.id = v_author;
  end if;

  v_target := jsonb_build_object(
    'target_type', v_case.target_type,
    'target_id', v_case.target_id,
    'author_id', v_author,
    'author_label', v_label,
    'body', v_body,
    'truncated', v_truncated,
    'visibility', v_visibility,
    'created_at', v_created
  );

  select coalesce(jsonb_agg(x.item order by x.sort_ts desc), '[]'::jsonb)
  into v_reports
  from (
    select
      r.created_at as sort_ts,
      jsonb_build_object(
        'id', r.id,
        'reporter_id', r.reporter_id,
        'reason', r.reason,
        'details', r.details,
        'state', r.state,
        'created_at', r.created_at
      ) as item
    from public.moderation_reports r
    where r.case_id = p_case_id
    order by r.created_at desc
    limit 50
  ) x;

  select coalesce(jsonb_agg(x.item order by x.sort_ts desc), '[]'::jsonb)
  into v_actions
  from (
    select
      a.created_at as sort_ts,
      jsonb_build_object(
        'id', a.id,
        'case_id', a.case_id,
        'actor_id', a.actor_id,
        'action', a.action,
        'target_type', a.target_type,
        'target_id', a.target_id,
        'reason_code', a.reason_code,
        'note', a.note,
        'before_state', a.before_state,
        'after_state', a.after_state,
        'created_at', a.created_at
      ) as item
    from public.moderation_actions a
    where a.case_id = p_case_id
    order by a.created_at desc
    limit 50
  ) x;

  select coalesce(jsonb_agg(x.item order by x.sort_ts desc), '[]'::jsonb)
  into v_sanctions
  from (
    select
      s.created_at as sort_ts,
      jsonb_build_object(
        'id', s.id,
        'kind', s.kind,
        'reason_code', s.reason_code,
        'note', s.note,
        'created_at', s.created_at,
        'expires_at', s.expires_at
      ) as item
    from public.user_sanctions s
    where s.user_id = v_author
      and (s.expires_at is null or s.expires_at > now())
    order by s.created_at desc
    limit 5
  ) x;

  return jsonb_build_object(
    'case', jsonb_build_object(
      'id', v_case.id,
      'target_type', v_case.target_type,
      'target_id', v_case.target_id,
      'status', v_case.status,
      'created_at', v_case.created_at,
      'updated_at', v_case.updated_at,
      'last_report_at', v_case.last_report_at,
      -- The real total, not the bounded evidence page below it (v_reports is
      -- capped at 50 for the reader).
      'report_count', (
        select count(*) from public.moderation_reports r where r.case_id = v_case.id
      ),
      'reasons', (
        select coalesce(jsonb_agg(d.reason order by d.reason), '[]'::jsonb)
        from (
          select distinct r.reason
          from public.moderation_reports r
          where r.case_id = v_case.id
        ) d
      )
    ),
    'target', v_target,
    'reports', v_reports,
    'actions', v_actions,
    'sanctions', v_sanctions
  );
end;
$function$;

comment on function public.moderation_case(uuid) is
  'P43 case detail (reports_review). Evidence is bounded: 280-char excerpt, '
  '50 newest reports, 50 newest actions, 5 current sanctions. Reporter '
  'contact data is never read; only the opaque reporter uuid appears.';

revoke all on function public.moderation_case(uuid) from public;
grant execute on function public.moderation_case(uuid) to authenticated;

create or replace function public.moderation_decide(
  p_case_id uuid,
  p_action text,
  p_reason_code text,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_case public.moderation_cases;
  v_author uuid;
  v_before_visibility text := 'visible';
  v_after_visibility text := 'visible';
  v_before jsonb;
  v_after jsonb;
  v_status text;
  v_expires timestamptz;
  v_note text;
  v_report_state text;
begin
  if v_uid is null then
    raise exception 'UNAUTHENTICATED' using errcode = '42501';
  end if;

  if p_action is null
     or p_action not in ('dismiss', 'hide', 'restore', 'remove', 'warn', 'suspend') then
    raise exception 'INVALID_ACTION' using errcode = '22023';
  end if;

  -- Capability is re-checked per action on every call.
  if p_action = 'dismiss' and not public.is_staff('reports_review') then
    raise exception 'FORBIDDEN' using errcode = '42501';
  elsif p_action in ('hide', 'restore')
        and not public.is_staff('content_hide') then
    raise exception 'FORBIDDEN' using errcode = '42501';
  elsif p_action = 'remove' and not public.is_staff('content_remove') then
    raise exception 'FORBIDDEN' using errcode = '42501';
  elsif p_action = 'warn' and not public.is_staff('members_warn') then
    raise exception 'FORBIDDEN' using errcode = '42501';
  elsif p_action = 'suspend' and not public.is_staff('members_suspend') then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;

  if p_reason_code is null
     or p_reason_code not in (
       'spam',
       'harassment',
       'misinformation',
       'unsafe_media',
       'impersonation',
       'off_topic',
       'duplicate',
       'no_violation',
       'other'
     ) then
    raise exception 'INVALID_REASON' using errcode = '22023';
  end if;

  v_note := nullif(btrim(coalesce(p_note, '')), '');
  if v_note is not null and char_length(v_note) > 500 then
    raise exception 'NOTE_TOO_LONG' using errcode = '22023';
  end if;

  select * into v_case
  from public.moderation_cases c
  where c.id = p_case_id
  for update;
  if not found then
    raise exception 'CASE_NOT_FOUND' using errcode = 'P0002';
  end if;

  if p_action = 'dismiss' and v_case.status = 'dismissed' then
    raise exception 'CASE_CLOSED' using errcode = 'P0001';
  end if;

  -- Resolve the affected member (author of the content, or the profile).
  if v_case.target_type = 'post' then
    select p.user_id, p.visibility into v_author, v_before_visibility
    from public.posts p where p.id = v_case.target_id;
  elsif v_case.target_type = 'comment' then
    select c.user_id, c.visibility into v_author, v_before_visibility
    from public.post_comments c where c.id = v_case.target_id;
  else
    select pr.id, 'visible'::text into v_author, v_before_visibility
    from public.profiles pr where pr.id = v_case.target_id;
  end if;

  if v_author is null then
    raise exception 'TARGET_NOT_FOUND' using errcode = 'P0002';
  end if;

  -- A moderator never decides a case about their own content.
  if v_author = v_uid and p_action <> 'dismiss' then
    raise exception 'SELF_MODERATION' using errcode = 'P0001';
  end if;

  -- Action applicability: hide/restore/remove are content actions; warn and
  -- suspend are member actions and need a resolvable member.
  if p_action in ('hide', 'restore', 'remove')
     and v_case.target_type = 'profile' then
    raise exception 'TARGET_NOT_SUPPORTED' using errcode = 'P0001';
  end if;
  if p_action in ('warn', 'suspend') and v_case.target_type = 'post'
     and v_author is null then
    raise exception 'TARGET_NOT_SUPPORTED' using errcode = 'P0001';
  end if;
  if p_action = 'restore' and v_before_visibility = 'visible' then
    raise exception 'NOTHING_TO_RESTORE' using errcode = 'P0001';
  end if;

  v_before := jsonb_build_object(
    'status', v_case.status,
    'visibility', v_before_visibility
  );
  v_expires := null;

  if p_action = 'hide' then
    v_after_visibility := 'hidden';
  elsif p_action = 'remove' then
    v_after_visibility := 'removed';
  elsif p_action = 'restore' then
    v_after_visibility := 'visible';
  end if;

  if p_action in ('hide', 'restore', 'remove') then
    if v_case.target_type = 'post' then
      update public.posts
      set visibility = v_after_visibility,
          moderated_at = now(),
          moderated_by = v_uid
      where id = v_case.target_id;
    else
      update public.post_comments
      set visibility = v_after_visibility,
          moderated_at = now(),
          moderated_by = v_uid
      where id = v_case.target_id;
    end if;
  end if;

  if p_action = 'warn' then
    insert into public.user_sanctions (
      user_id, kind, reason_code, note, issued_by
    ) values (
      v_author, 'warning', p_reason_code, v_note, v_uid
    );
  elsif p_action = 'suspend' then
    -- Fixed 7-day suspension; the table refuses anything longer than 30 days
    -- and refuses an open-ended suspension (no permanent ban).
    v_expires := now() + interval '7 days';
    insert into public.user_sanctions (
      user_id, kind, reason_code, note, expires_at, issued_by
    ) values (
      v_author, 'suspension', p_reason_code, v_note, v_expires, v_uid
    );
  end if;

  v_status := case
    when p_action = 'dismiss' then 'dismissed'
    else 'actioned'
  end;

  v_after := jsonb_build_object(
    'status', v_status,
    'visibility', v_after_visibility,
    'sanction_expires_at', v_expires
  );

  update public.moderation_cases
  set status = v_status, updated_at = now()
  where id = p_case_id;

  v_report_state := case
    when p_action = 'dismiss' then 'dismissed'
    else 'resolved'
  end;

  update public.moderation_reports
  set state = v_report_state
  where case_id = p_case_id and state = 'open';

  insert into public.moderation_actions (
    case_id, actor_id, action, target_type, target_id, reason_code, note,
    before_state, after_state
  ) values (
    p_case_id, v_uid, p_action, v_case.target_type, v_case.target_id,
    p_reason_code, v_note, v_before, v_after
  );

  return jsonb_build_object(
    'case_id', p_case_id,
    'action', p_action,
    'status', v_status,
    'visibility', v_after_visibility,
    'expires_at', v_expires
  );
end;
$function$;

comment on function public.moderation_decide(uuid, text, text, text) is
  'P43 the only state-changing moderation RPC. Re-checks the per-action '
  'capability, never moderates the actor''s own content, hides/removes the '
  'target, records a warning or 7-day suspension, closes the case, resolves '
  'its reports and appends the audit row. It never touches staff_roles, so '
  'the last-ADMIN guard lives on that table.';

revoke all on function public.moderation_decide(uuid, text, text, text)
  from public;
grant execute on function public.moderation_decide(uuid, text, text, text)
  to authenticated;

create or replace function public.moderation_audit(
  p_cursor text default null,
  p_limit integer default 25
)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_limit integer;
  v_total integer;
  v_items jsonb;
  v_next text;
  v_cursor_ts timestamptz;
  v_cursor_id uuid;
  v_parts text[];
begin
  if not public.is_staff('audit_read') then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;

  v_limit := least(greatest(coalesce(p_limit, 25), 0), 50);

  if p_cursor is not null and p_cursor <> '' then
    v_parts := string_to_array(p_cursor, '|');
    if array_length(v_parts, 1) <> 2 then
      raise exception 'INVALID_CURSOR' using errcode = '22023';
    end if;
    begin
      v_cursor_ts := v_parts[1]::timestamptz;
      v_cursor_id := v_parts[2]::uuid;
    exception when others then
      raise exception 'INVALID_CURSOR' using errcode = '22023';
    end;
  end if;

  select count(*) into v_total from public.moderation_actions;

  select coalesce(jsonb_agg(item order by sort_ts desc, sort_id desc), '[]'::jsonb)
  into v_items
  from (
    select
      a.created_at as sort_ts,
      a.id as sort_id,
      jsonb_build_object(
        'id', a.id,
        'case_id', a.case_id,
        'actor_id', a.actor_id,
        'action', a.action,
        'target_type', a.target_type,
        'target_id', a.target_id,
        'reason_code', a.reason_code,
        'note', a.note,
        'before_state', a.before_state,
        'after_state', a.after_state,
        'created_at', a.created_at
      ) as item
    from public.moderation_actions a
    where (
      p_cursor is null
      or p_cursor = ''
      or (a.created_at, a.id) < (v_cursor_ts, v_cursor_id)
    )
    order by a.created_at desc, a.id desc
    limit v_limit
  ) q;

  if v_limit > 0 and jsonb_array_length(v_items) >= v_limit then
    v_next := (v_items -> -1 ->> 'created_at')
      || '|' || (v_items -> -1 ->> 'id');
  end if;

  return jsonb_build_object(
    'items', v_items,
    'total', v_total,
    'next_cursor', v_next
  );
end;
$function$;

comment on function public.moderation_audit(text, integer) is
  'P43 read-only audit page (audit_read). There is no RPC, grant or policy '
  'that updates or deletes a moderation_actions row.';

revoke all on function public.moderation_audit(text, integer) from public;
grant execute on function public.moderation_audit(text, integer)
  to authenticated;

-- ---------------------------------------------------------------------------
-- 11. RPC: reporter receipts (status only)
-- ---------------------------------------------------------------------------

create or replace function public.my_report_receipts()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_receipts jsonb;
begin
  if v_uid is null then
    raise exception 'UNAUTHENTICATED' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(x.item order by x.sort_ts desc), '[]'::jsonb)
  into v_receipts
  from (
    select
      r.created_at as sort_ts,
      jsonb_build_object(
        'target_type', r.target_type,
        'target_id', r.target_id,
        'reason', r.reason,
        'created_at', r.created_at,
        'state', r.state,
        'case_status', c.status
      ) as item
    from public.moderation_reports r
    left join public.moderation_cases c on c.id = r.case_id
    where r.reporter_id = v_uid
    order by r.created_at desc
    limit 100
  ) x;

  return v_receipts;
end;
$function$;

comment on function public.my_report_receipts() is
  'P43 the reporter''s own receipts: target, reason, submitted time, '
  'report state and case status only. Never reviewer identity, reviewer '
  'notes, other reporters or evidence.';

revoke all on function public.my_report_receipts() from public;
grant execute on function public.my_report_receipts() to authenticated;

-- ---------------------------------------------------------------------------
-- 12. RPC: blocks
-- ---------------------------------------------------------------------------

create or replace function public.block_user(p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_count integer;
begin
  if v_uid is null then
    raise exception 'UNAUTHENTICATED' using errcode = '42501';
  end if;
  if p_user_id is null or p_user_id = v_uid then
    raise exception 'INVALID_BLOCK_TARGET' using errcode = '22023';
  end if;
  if not exists (select 1 from auth.users u where u.id = p_user_id) then
    raise exception 'USER_NOT_FOUND' using errcode = 'P0002';
  end if;

  select count(*) into v_count
  from public.user_blocks b where b.blocker_id = v_uid;
  if v_count >= 500 then
    raise exception 'BLOCK_LIMIT_REACHED'
      using errcode = 'P0001',
            hint = 'Unblock somebody before adding another block.';
  end if;

  insert into public.user_blocks (blocker_id, blocked_id)
  values (v_uid, p_user_id)
  on conflict (blocker_id, blocked_id) do nothing;

  return jsonb_build_object('blocked_id', p_user_id, 'blocked', true);
end;
$function$;

comment on function public.block_user(uuid) is
  'P43 one-way block, idempotent. The blocked account is never notified and '
  'cannot see the block.';

revoke all on function public.block_user(uuid) from public;
grant execute on function public.block_user(uuid) to authenticated;

create or replace function public.unblock_user(p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null then
    raise exception 'UNAUTHENTICATED' using errcode = '42501';
  end if;
  if p_user_id is null or p_user_id = v_uid then
    raise exception 'INVALID_BLOCK_TARGET' using errcode = '22023';
  end if;

  delete from public.user_blocks b
  where b.blocker_id = v_uid and b.blocked_id = p_user_id;

  return jsonb_build_object('blocked_id', p_user_id, 'blocked', false);
end;
$function$;

comment on function public.unblock_user(uuid) is
  'P43 idempotent unblock: removing a block that does not exist is not an '
  'error.';

revoke all on function public.unblock_user(uuid) from public;
grant execute on function public.unblock_user(uuid) to authenticated;

create or replace function public.my_blocks()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_blocks jsonb;
begin
  if v_uid is null then
    raise exception 'UNAUTHENTICATED' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(x.item order by x.sort_ts desc), '[]'::jsonb)
  into v_blocks
  from (
    select
      b.created_at as sort_ts,
      jsonb_build_object(
        'user_id', b.blocked_id,
        'display_name', p.display_name,
        'username', u.username,
        'blocked_at', b.created_at
      ) as item
    from public.user_blocks b
    left join public.profiles p on p.id = b.blocked_id
    left join public.usernames u on u.user_id = b.blocked_id
    where b.blocker_id = v_uid
    order by b.created_at desc
    limit 200
  ) x;

  return v_blocks;
end;
$function$;

comment on function public.my_blocks() is
  'P43 the caller''s own block list, with the public display name and '
  '@username of each blocked account (never contact data).';

revoke all on function public.my_blocks() from public;
grant execute on function public.my_blocks() to authenticated;

commit;

-- ---------------------------------------------------------------------------
-- Historic P42 backfill — DOCUMENTATION ONLY, NOT EXECUTED
-- ---------------------------------------------------------------------------
-- `public.post_reports` / `public.user_reports` rows written by the shipped
-- P42 client are NOT in the queue. Do not run the sketch below until the
-- coordinator has reviewed (a) the reason mapping (post: spam, harassment,
-- misinformation, unsafe_media, other; profile: spam, harassment,
-- impersonation, other — both already fit moderation_reports.reason), (b)
-- the reporter/target identity mapping, and (c) whether `reviewed` /
-- `dismissed` P42 states should close the copied receipt. It is commented so
-- this migration cannot silently rewrite history.
--
-- begin;
--   insert into public.moderation_cases (target_type, target_id, status,
--     created_at, updated_at, last_report_at)
--   select 'post', r.post_id, 'open', min(r.created_at), max(r.created_at),
--     max(r.created_at)
--   from public.post_reports r
--   where r.status = 'open'
--   group by r.post_id
--   on conflict (target_type, target_id)
--     where status in ('open', 'under_review') do nothing;
--
--   insert into public.moderation_reports (case_id, reporter_id, target_type,
--     target_id, reason, details, state, created_at)
--   select c.id, r.reporter_id, 'post', r.post_id, r.reason, r.details,
--     'open', r.created_at
--   from public.post_reports r
--   join public.moderation_cases c
--     on c.target_type = 'post' and c.target_id = r.post_id
--   where r.status = 'open'
--   on conflict (reporter_id, target_type, target_id) do nothing;
--
--   -- Same shape for public.user_reports mapped to 'profile', with the
--   -- reported_user_id as target_id.
-- commit;
--
-- Until that run is recorded, the console states that pre-queue reports are
-- missing from the queue and the receipt list, and that the owner still
-- reviews them by hand (docs/moderation/p42-moderation.md).

-- ---------------------------------------------------------------------------
-- OWNER BOOTSTRAP — manual, not part of this migration
-- ---------------------------------------------------------------------------
-- There is no role-management RPC in this release (the console shows no
-- roles_manage control, so it has no dead button). An administrator is seeded
-- by the project owner with a service-role/psql session:
--
-- insert into public.staff_roles (user_id, role, granted_by)
-- values ('<auth user uuid>', 'ADMIN', '<your auth user uuid>')
-- on conflict (user_id) do update set role = excluded.role,
--   granted_by = excluded.granted_by, granted_at = now();
--
-- -- a moderator only gets what is listed here (ADMIN needs no rows)
-- insert into public.staff_capabilities (user_id, capability, granted_by)
-- values ('<auth user uuid>', 'reports_review', '<your auth user uuid>'),
--        ('<auth user uuid>', 'audit_read', '<your auth user uuid>')
-- on conflict (user_id, capability) do nothing;
--
-- Never delete the only ADMIN row: `staff_roles_last_admin` raises
-- LAST_ADMIN_PROTECTED. To hand over, grant ADMIN to the second account first.

-- ---------------------------------------------------------------------------
-- ROLLBACK — manual, only after a reviewed decision
-- ---------------------------------------------------------------------------
-- Restores the P42 read surface exactly. Drops every object added above in
-- reverse dependency order; no user content row is deleted (the dropped
-- tables only hold moderation history).
--
-- begin;
--   -- 12. blocks
--   drop function if exists public.my_blocks();
--   drop function if exists public.unblock_user(uuid);
--   drop function if exists public.block_user(uuid);
--   drop table if exists public.user_blocks;
--   drop function if exists public.is_blocked(uuid, uuid);
--   -- 11. receipts
--   drop function if exists public.my_report_receipts();
--   -- 10. read surfaces (P42 originals)
--   create or replace view public.public_profile_cards
--   with (security_invoker = false) as
--   select p.id, u.username, p.display_name, p.created_at as joined_at,
--     (select count(*) from public.posts po where po.user_id = p.id)
--       as post_count
--   from public.profiles p
--   left join public.usernames u on u.user_id = p.id;
--   create or replace view public.public_post_stats
--   with (security_invoker = false) as
--   select p.id as post_id,
--     (select count(*) from public.post_reactions r
--       where r.post_id = p.id and r.reaction = 'LIKE') as like_count,
--     (select count(*) from public.post_reactions r
--       where r.post_id = p.id and r.reaction = 'DISLIKE') as dislike_count,
--     (select count(*) from public.post_ratings rt
--       where rt.post_id = p.id) as rating_count,
--     (select round(avg(rt.stars)::numeric, 2) from public.post_ratings rt
--       where rt.post_id = p.id) as rating_average,
--     (select count(*) from public.post_comments c
--       where c.post_id = p.id) as comment_count
--   from public.posts p;
--   drop policy if exists posts_read on public.posts;
--   create policy posts_read on public.posts
--     for select to anon, authenticated using (true);
--   drop policy if exists posts_insert_own on public.posts;
--   create policy posts_insert_own on public.posts
--     for insert to authenticated
--     with check ((select auth.uid()) = user_id);
--   drop policy if exists comments_read on public.post_comments;
--   create policy comments_read on public.post_comments
--     for select to anon, authenticated using (true);
--   drop policy if exists comments_insert_own on public.post_comments;
--   create policy comments_insert_own on public.post_comments
--     for insert to authenticated
--     with check ((select auth.uid()) = user_id);
--   drop policy if exists attachments_read on public.post_attachments;
--   create policy attachments_read on public.post_attachments
--     for select to anon, authenticated using (true);
--   -- 9./8. RPCs
--   drop function if exists public.moderation_audit(text, integer);
--   drop function if exists public.moderation_decide(uuid, text, text, text);
--   drop function if exists public.moderation_case(uuid);
--   drop function if exists public.moderation_queue(text, text, text, integer);
--   drop function if exists public.my_staff_identity();
--   drop function if exists public.submit_report(text, uuid, text, text);
--   -- 7. sanctions
--   drop policy if exists sanctions_read_own on public.user_sanctions;
--   drop table if exists public.user_sanctions;
--   -- 6. visibility columns
--   drop trigger if exists posts_visibility_guard on public.posts;
--   drop trigger if exists post_comments_visibility_guard
--     on public.post_comments;
--   drop trigger if exists post_comments_moderation_reset_insert
--     on public.post_comments;
--   drop trigger if exists posts_moderation_reset_insert on public.posts;
--   drop function if exists public.reset_content_moderation_on_insert();
--   drop function if exists public.guard_content_visibility();
--   alter table public.posts
--     drop constraint if exists posts_visibility_chk,
--     drop column if exists moderated_by,
--     drop column if exists moderated_at,
--     drop column if exists visibility;
--   alter table public.post_comments
--     drop constraint if exists post_comments_visibility_chk,
--     drop column if exists moderated_by,
--     drop column if exists moderated_at,
--     drop column if exists visibility;
--   drop index if exists public.posts_visible_feed_idx;
--   drop index if exists public.post_comments_visible_idx;
--   -- 5. audit
--   drop trigger if exists moderation_actions_immutable
--     on public.moderation_actions;
--   drop function if exists public.moderation_actions_append_only();
--   drop table if exists public.moderation_actions;
--   drop table if exists public.moderation_reports;
--   drop table if exists public.moderation_cases;
--   -- 4. capability helpers
--   drop function if exists public.is_suspended();
--   drop function if exists public.is_staff(text);
--   drop function if exists public.staff_role();
--   -- 3. staff directory
--   drop trigger if exists staff_roles_last_admin on public.staff_roles;
--   drop function if exists public.staff_roles_last_admin_guard();
--   drop table if exists public.staff_capabilities;
--   drop table if exists public.staff_roles;
-- commit;
