-- P44 - in-app staff administration (list, grant, revoke, capabilities, audit)
--
-- Baseline: `staff_roles` (user_id PK, role ADMIN|MODERATOR), `staff_capabilities`
-- (user_id, capability), `is_staff(capability)` and the `staff_roles_last_admin`
-- trigger already existed, but there was no supported way to manage them from
-- the app: the tables have no client grants and no policies, so every change
-- required raw SQL.
--
-- Design:
--   * every mutation is a SECURITY DEFINER RPC that first requires
--     `is_staff('roles_manage')` (ADMIN only) - the client cannot write the
--     tables directly and cannot name its own role;
--   * role text is re-checked against the allowlist and against the table's own
--     CHECK constraint, so an unknown role can never be stored;
--   * `roles_manage` and `settings_manage` can never be granted as a capability,
--     so a MODERATOR cannot escalate into role management;
--   * the existing `staff_roles_last_admin` trigger still blocks deleting or
--     demoting the last ADMIN (the RPC does not bypass triggers);
--   * every mutation appends one row to `staff_role_audit`, which is append-only
--     by trigger and unreadable except through the admin RPC;
--   * account emails are never returned; the admin picks accounts by
--     username/display name and sees the uuid only.
--
-- Rollback:
--   drop function staff_admin_list(), staff_admin_search(text),
--     staff_grant_role(uuid,text), staff_revoke_role(uuid),
--     staff_set_capability(uuid,text,boolean), staff_admin_audit(integer);
--   drop table public.staff_role_audit;  -- destroys role history: export first

-- ---------------------------------------------------------------------------
-- 1. Append-only audit table
-- ---------------------------------------------------------------------------

create table if not exists public.staff_role_audit (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid not null references auth.users (id) on delete restrict,
  target_user_id uuid not null,
  action text not null check (
    action in ('grant', 'revoke', 'capability_on', 'capability_off')
  ),
  role_before text,
  role_after text,
  capability text,
  created_at timestamptz not null default now()
);

create index if not exists staff_role_audit_created_idx
  on public.staff_role_audit (created_at desc);

alter table public.staff_role_audit enable row level security;

revoke all on table public.staff_role_audit from anon, authenticated;

comment on table public.staff_role_audit is
  'P44 append-only record of staff role and capability changes. RLS on with no '
  'policies: reads go through staff_admin_audit() for ADMIN only.';

create or replace function public.staff_role_audit_append_only()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
begin
  raise exception 'APPEND_ONLY'
    using errcode = 'P0001',
          hint = 'Staff role history is append-only.';
end;
$function$;

drop trigger if exists staff_role_audit_immutable on public.staff_role_audit;
create trigger staff_role_audit_immutable
  before update or delete on public.staff_role_audit
  for each row execute function public.staff_role_audit_append_only();

-- ---------------------------------------------------------------------------
-- 2. Guard helper (owner-executed only)
-- ---------------------------------------------------------------------------

create or replace function public.staff_admin_guard()
returns uuid
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null then
    raise exception 'UNAUTHENTICATED' using errcode = '42501';
  end if;
  if not public.is_staff('roles_manage') then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;
  return v_uid;
end;
$function$;

revoke all on function public.staff_admin_guard() from public;

-- ---------------------------------------------------------------------------
-- 3. Read: staff list
-- ---------------------------------------------------------------------------

create or replace function public.staff_admin_list()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_uid uuid;
  v_rows jsonb;
begin
  v_uid := public.staff_admin_guard();

  select coalesce(jsonb_agg(entry order by role_rank, granted_at, label), '[]'::jsonb)
  into v_rows
  from (
    select
      jsonb_build_object(
        'user_id', r.user_id,
        'role', r.role,
        'granted_at', r.granted_at,
        'is_self', r.user_id = v_uid,
        'username', u.username,
        'display_name', coalesce(nullif(pr.display_name, ''), ''),
        'capabilities', case
          when r.role = 'ADMIN' then jsonb_build_array(
            'reports_review', 'content_hide', 'content_remove', 'members_warn',
            'members_suspend', 'audit_read', 'roles_manage', 'settings_manage'
          )
          else coalesce((
            select jsonb_agg(c.capability order by c.capability)
            from public.staff_capabilities c
            where c.user_id = r.user_id
          ), '[]'::jsonb)
        end
      ) as entry,
      case when r.role = 'ADMIN' then 0 else 1 end as role_rank,
      r.granted_at,
      coalesce(nullif(pr.display_name, ''), u.username, left(r.user_id::text, 8)) as label
    from public.staff_roles r
    left join public.profiles pr on pr.id = r.user_id
    left join public.usernames u on u.user_id = r.user_id
  ) rows;

  return v_rows;
end;
$function$;

revoke all on function public.staff_admin_list() from public;
grant execute on function public.staff_admin_list() to authenticated;

-- ---------------------------------------------------------------------------
-- 4. Read: account search (no emails)
-- ---------------------------------------------------------------------------

create or replace function public.staff_admin_search(p_query text)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_q text := btrim(coalesce(p_query, ''));
  v_rows jsonb;
begin
  perform public.staff_admin_guard();

  if char_length(v_q) < 2 then
    return '[]'::jsonb;
  end if;

  select coalesce(jsonb_agg(entry order by label), '[]'::jsonb)
  into v_rows
  from (
    select
      jsonb_build_object(
        'user_id', pr.id,
        'username', u.username,
        'display_name', coalesce(nullif(pr.display_name, ''), ''),
        'role', r.role
      ) as entry,
      coalesce(nullif(pr.display_name, ''), u.username, left(pr.id::text, 8)) as label
    from public.profiles pr
    left join public.usernames u on u.user_id = pr.id
    left join public.staff_roles r on r.user_id = pr.id
    where position(lower(v_q) in lower(coalesce(u.username, ''))) > 0
       or position(lower(v_q) in lower(coalesce(pr.display_name, ''))) > 0
    order by label
    limit 10
  ) rows;

  return v_rows;
end;
$function$;

revoke all on function public.staff_admin_search(text) from public;
grant execute on function public.staff_admin_search(text) to authenticated;

-- ---------------------------------------------------------------------------
-- 5. Mutation: grant a role
-- ---------------------------------------------------------------------------

create or replace function public.staff_grant_role(
  p_user_id uuid,
  p_role text
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_actor uuid;
  v_role text := upper(btrim(coalesce(p_role, '')));
  v_before text;
begin
  v_actor := public.staff_admin_guard();

  if v_role not in ('ADMIN', 'MODERATOR') then
    raise exception 'INVALID_ROLE' using errcode = '22023';
  end if;

  if not exists (select 1 from auth.users u where u.id = p_user_id) then
    raise exception 'UNKNOWN_USER' using errcode = '22023';
  end if;

  select r.role into v_before
  from public.staff_roles r where r.user_id = p_user_id;

  if v_before = v_role then
    return jsonb_build_object('user_id', p_user_id, 'role', v_role, 'changed', false);
  end if;

  insert into public.staff_roles (user_id, role, granted_by, granted_at)
  values (p_user_id, v_role, v_actor, now())
  on conflict (user_id) do update
    set role = excluded.role,
        granted_by = excluded.granted_by,
        granted_at = excluded.granted_at;

  -- A role change resets capabilities: MODERATOR starts with none until an
  -- admin grants them deliberately; ADMIN inherits everything.
  delete from public.staff_capabilities c where c.user_id = p_user_id;

  insert into public.staff_role_audit (
    actor_id, target_user_id, action, role_before, role_after
  ) values (
    v_actor, p_user_id, 'grant', v_before, v_role
  );

  return jsonb_build_object('user_id', p_user_id, 'role', v_role, 'changed', true);
end;
$function$;

revoke all on function public.staff_grant_role(uuid, text) from public;
grant execute on function public.staff_grant_role(uuid, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 6. Mutation: revoke a role (last ADMIN is protected by the table trigger)
-- ---------------------------------------------------------------------------

create or replace function public.staff_revoke_role(p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_actor uuid;
  v_before text;
begin
  v_actor := public.staff_admin_guard();

  select r.role into v_before
  from public.staff_roles r where r.user_id = p_user_id;

  if v_before is null then
    return jsonb_build_object('user_id', p_user_id, 'removed', false);
  end if;

  delete from public.staff_roles r where r.user_id = p_user_id;
  delete from public.staff_capabilities c where c.user_id = p_user_id;

  insert into public.staff_role_audit (
    actor_id, target_user_id, action, role_before, role_after
  ) values (
    v_actor, p_user_id, 'revoke', v_before, null
  );

  return jsonb_build_object('user_id', p_user_id, 'removed', true);
end;
$function$;

revoke all on function public.staff_revoke_role(uuid) from public;
grant execute on function public.staff_revoke_role(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 7. Mutation: one capability on a MODERATOR
-- ---------------------------------------------------------------------------

create or replace function public.staff_set_capability(
  p_user_id uuid,
  p_capability text,
  p_enabled boolean
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_actor uuid;
  v_cap text := btrim(coalesce(p_capability, ''));
  v_role text;
begin
  v_actor := public.staff_admin_guard();

  -- roles_manage / settings_manage are ADMIN-only and must never be handed to
  -- a MODERATOR: that would be privilege escalation.
  if v_cap not in (
    'reports_review', 'content_hide', 'content_remove', 'members_warn',
    'members_suspend', 'audit_read'
  ) then
    raise exception 'INVALID_CAPABILITY' using errcode = '22023';
  end if;

  select r.role into v_role
  from public.staff_roles r where r.user_id = p_user_id;

  if v_role is null then
    raise exception 'NOT_STAFF' using errcode = '22023';
  end if;
  if v_role = 'ADMIN' then
    raise exception 'ADMIN_HAS_ALL_CAPABILITIES' using errcode = '22023';
  end if;

  if p_enabled then
    insert into public.staff_capabilities (user_id, capability, granted_by, granted_at)
    values (p_user_id, v_cap, v_actor, now())
    on conflict (user_id, capability) do nothing;
  else
    delete from public.staff_capabilities c
    where c.user_id = p_user_id and c.capability = v_cap;
  end if;

  insert into public.staff_role_audit (
    actor_id, target_user_id, action, role_after, capability
  ) values (
    v_actor, p_user_id,
    case when p_enabled then 'capability_on' else 'capability_off' end,
    v_role, v_cap
  );

  return jsonb_build_object('user_id', p_user_id, 'capability', v_cap, 'enabled', p_enabled);
end;
$function$;

revoke all on function public.staff_set_capability(uuid, text, boolean) from public;
grant execute on function public.staff_set_capability(uuid, text, boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- 8. Read: append-only audit trail
-- ---------------------------------------------------------------------------

create or replace function public.staff_admin_audit(p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_rows jsonb;
begin
  perform public.staff_admin_guard();

  select coalesce(jsonb_agg(entry order by created_at desc), '[]'::jsonb)
  into v_rows
  from (
    select
      jsonb_build_object(
        'id', a.id,
        'action', a.action,
        'role_before', a.role_before,
        'role_after', a.role_after,
        'capability', a.capability,
        'created_at', a.created_at,
        'actor', coalesce(nullif(ap.display_name, ''), au.username, left(a.actor_id::text, 8)),
        'target', coalesce(nullif(tp.display_name, ''), tu.username, left(a.target_user_id::text, 8))
      ) as entry,
      a.created_at
    from public.staff_role_audit a
    left join public.profiles ap on ap.id = a.actor_id
    left join public.usernames au on au.user_id = a.actor_id
    left join public.profiles tp on tp.id = a.target_user_id
    left join public.usernames tu on tu.user_id = a.target_user_id
    order by a.created_at desc
    limit v_limit
  ) rows;

  return v_rows;
end;
$function$;

revoke all on function public.staff_admin_audit(integer) from public;
grant execute on function public.staff_admin_audit(integer) to authenticated;
