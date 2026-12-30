-- Reference SQL exported from the shared PostgreSQL schema. Apply only after its referenced tables/types exist.\nCREATE OR REPLACE FUNCTION public.admin_analytics(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_days int := least(greatest(coalesce(p_days, 30), 7), 365);
  v_start timestamptz := date_trunc('day', now()) - make_interval(days => v_days - 1);
begin
  if public.admin_role_level() < 0 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'dau', (select count(distinct id) from public.profiles
            where last_active_at >= date_trunc('day', now())),
    'mau', (select count(distinct id) from public.profiles
            where last_active_at >= now() - interval '30 days'),
    'total_users', (select count(*) from public.profiles),
    'new_users', (select count(*) from public.profiles where created_at >= v_start),
    'verified_users', (select count(*) from public.profiles where is_verified),
    'premium_users', (select count(distinct profile_id) from public.subscriptions
                      where status = 'active' and (expires_at is null or expires_at > now())),
    'conversion_rate', (
      select case when count(*) = 0 then 0
        else round(100.0 * count(*) filter (where exists (
          select 1 from public.subscriptions s
          where s.profile_id = p.id and s.status = 'active'
            and (s.expires_at is null or s.expires_at > now())
        )) / count(*), 1) end
      from public.profiles p
    ),
    'retention_7d', (
      -- % des membres inscrits il y a >7 j actifs dans les 7 derniers jours.
      select case when count(*) = 0 then 0
        else round(100.0 * count(*) filter (where last_active_at >= now() - interval '7 days') / count(*), 1) end
      from public.profiles where created_at < now() - interval '7 days'
    ),
    'revenue_period_cents', (
      select coalesce(sum(pp.price_cents), 0)
      from public.subscriptions s join public.premium_plans pp on pp.key = s.plan_key
      where s.created_at >= v_start
    ),
    'top_countries', (
      select coalesce(jsonb_agg(t), '[]'::jsonb) from (
        select country as label, count(*)::int as count from public.profiles
        where country is not null group by country order by count(*) desc limit 6
      ) t
    ),
    'top_cities', (
      select coalesce(jsonb_agg(t), '[]'::jsonb) from (
        select city as label, count(*)::int as count from public.profiles
        where city is not null group by city order by count(*) desc limit 6
      ) t
    ),
    'top_interests', (
      select coalesce(jsonb_agg(t), '[]'::jsonb) from (
        select i.label, count(*)::int as count
        from public.profile_interests pi join public.interests i on i.id = pi.interest_id
        group by i.label order by count(*) desc limit 8
      ) t
    ),
    'most_active_users', (
      select coalesce(jsonb_agg(t), '[]'::jsonb) from (
        select p.id, coalesce(p.first_name, split_part(coalesce(p.email,''),'@',1)) as name,
               p.avatar_url,
               (select count(*) from public.messages m where m.sender_id = p.id) +
               (select count(*) from public.swipes sw where sw.swiper_id = p.id) as activity
        from public.profiles p
        order by activity desc limit 8
      ) t
    ),
    'heatmap', (
      -- Activité par jour de semaine (0=dim) × heure, sur la période.
      select coalesce(jsonb_agg(jsonb_build_object('dow', dow, 'hour', hour, 'count', cnt)), '[]'::jsonb)
      from (
        select extract(dow from created_at)::int as dow,
               extract(hour from created_at)::int as hour,
               count(*)::int as cnt
        from (
          select created_at from public.messages where created_at >= v_start
          union all
          select created_at from public.swipes where created_at >= v_start
        ) act
        group by 1, 2
      ) h
    )
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_audience_count(p_audience jsonb)
 RETURNS integer
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_count int;
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  select count(*) into v_count from public.admin_audience_profiles(p_audience);
  return v_count;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_audience_profiles(p_audience jsonb)
 RETURNS TABLE(profile_id uuid)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_type text := coalesce(p_audience ->> 'type', 'all');
begin
  return query
  select p.id
  from public.profiles p
  where p.account_status = 'active'
    and case v_type
      when 'all' then true
      when 'country' then p.country = (p_audience ->> 'country')
      when 'gender' then p.gender = (p_audience ->> 'gender')
      when 'premium' then (
        (p_audience ->> 'premium')::boolean = exists (
          select 1 from public.subscriptions s
          where s.profile_id = p.id and s.status = 'active'
            and (s.expires_at is null or s.expires_at > now())
        )
      )
      when 'age' then (
        p.birth_date is not null
        and extract(year from age(p.birth_date)) >= coalesce((p_audience ->> 'age_min')::int, 18)
        and extract(year from age(p.birth_date)) <= coalesce((p_audience ->> 'age_max')::int, 120)
      )
      else false
    end;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_audit_list(p_query text DEFAULT NULL::text, p_target_type text DEFAULT NULL::text, p_limit integer DEFAULT 40, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
  v_limit int := least(greatest(coalesce(p_limit, 40), 1), 100);
  v_offset int := greatest(coalesce(p_offset, 0), 0);
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  with base as (
    select al.*, au.display_name as admin_name, u.email as admin_email
    from public.admin_audit_log al
    left join public.admin_users au on au.user_id = al.admin_id
    left join auth.users u on u.id = al.admin_id
    where (p_target_type is null or p_target_type = '' or al.target_type = p_target_type)
      and (p_query is null or p_query = '' or al.action ilike '%' || p_query || '%'
           or au.display_name ilike '%' || p_query || '%')
  )
  select jsonb_build_object(
    'total', (select count(*) from base),
    'items', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', b.id, 'action', b.action, 'target_type', b.target_type,
        'target_id', b.target_id, 'meta', b.meta, 'created_at', b.created_at,
        'admin_name', b.admin_name, 'admin_email', b.admin_email
      ) order by b.created_at desc), '[]'::jsonb)
      from (select * from base order by created_at desc limit v_limit offset v_offset) b
    )
  ) into result;
  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_cancel_broadcast(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  update public.admin_broadcasts set status = 'canceled'
  where id = p_id and status = 'scheduled';

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'notification.cancel', 'broadcast', p_id::text, '{}'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_cancel_invite(p_email text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 4 then
    raise exception 'super admin required' using errcode = '42501';
  end if;
  delete from public.admin_invites where email = lower(trim(p_email));
  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'admin.invite_cancel', 'admin', lower(trim(p_email)), '{}'::jsonb);
end; $function$;

CREATE OR REPLACE FUNCTION public.admin_cancel_subscription(p_subscription_id uuid, p_refund boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_profile uuid;
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  update public.subscriptions set
    status = 'canceled',
    expires_at = case when p_refund then now() else expires_at end
  where id = p_subscription_id
  returning profile_id into v_profile;

  if v_profile is null then
    raise exception 'subscription not found' using errcode = 'P0002';
  end if;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()),
          case when p_refund then 'subscription.refund' else 'subscription.cancel' end,
          'subscription', p_subscription_id::text,
          jsonb_build_object('refund', p_refund, 'profile_id', v_profile));
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_catalog_allowed(p_catalog text)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select p_catalog = any (array[
    'interests','languages','religions','relationship_goals','education_levels',
    'countries','cities','lifestyle_options','occupations'
  ]);
$function$;

CREATE OR REPLACE FUNCTION public.admin_catalog_delete(p_catalog text, p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if not public.admin_catalog_allowed(p_catalog) then
    raise exception 'unknown catalog %', p_catalog;
  end if;

  execute format('delete from public.%I where id = $1', p_catalog) using p_id;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'catalog.delete', 'catalog', p_catalog,
          jsonb_build_object('id', p_id));
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_catalog_list(p_catalog text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
begin
  if public.admin_role_level() < 0 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if not public.admin_catalog_allowed(p_catalog) then
    raise exception 'unknown catalog %', p_catalog;
  end if;

  execute format(
    'select coalesce(jsonb_agg(to_jsonb(t) order by t.sort_order, t.label), ''[]''::jsonb) from public.%I t',
    p_catalog
  ) into result;
  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_catalog_upsert(p_catalog text, p_row jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_has_id boolean := (p_row ? 'id') and nullif(p_row ->> 'id', '') is not null;
  v_cols text;
  v_updates text;
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if not public.admin_catalog_allowed(p_catalog) then
    raise exception 'unknown catalog %', p_catalog;
  end if;

  select string_agg(quote_ident(column_name), ', '),
         string_agg(
           quote_ident(column_name) || ' = excluded.' || quote_ident(column_name),
           ', '
         ) filter (where column_name <> 'id')
    into v_cols, v_updates
  from information_schema.columns
  where table_schema = 'public' and table_name = p_catalog
    and (v_has_id or column_name <> 'id')
    and column_name = any (
      select jsonb_object_keys(p_row)
      union select 'id'
    );

  if v_cols is null then
    raise exception 'no valid columns supplied';
  end if;

  if v_has_id then
    execute format(
      'insert into public.%1$I (%2$s) select %2$s from jsonb_populate_record(null::public.%1$I, $1)
       on conflict (id) do update set %3$s',
      p_catalog, v_cols, v_updates
    ) using p_row;
  else
    execute format(
      'insert into public.%1$I (%2$s) select %2$s from jsonb_populate_record(null::public.%1$I, $1)',
      p_catalog, v_cols
    ) using p_row;
  end if;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'catalog.upsert', 'catalog', p_catalog, p_row);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_conversation_messages(p_match_id uuid, p_limit integer DEFAULT 50)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
begin
  if public.admin_role_level() < 2 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', msg.id,
    'sender_id', msg.sender_id,
    'sender_name', (select pr.first_name from public.profiles pr where pr.id = msg.sender_id),
    'content', msg.content,
    'created_at', msg.created_at,
    'read_at', msg.read_at
  ) order by msg.created_at), '[]'::jsonb) into result
  from (
    select * from public.messages
    where match_id = p_match_id
    order by created_at desc
    limit least(greatest(coalesce(p_limit, 50), 1), 200)
  ) msg;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'conversation.view', 'match', p_match_id::text, '{}'::jsonb);

  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_dashboard_charts(p_days integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
  v_days int := least(greatest(coalesce(p_days, 30), 7), 365);
  v_start timestamptz := date_trunc('day', now()) - make_interval(days => v_days - 1);
begin
  if not public.is_admin() then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  with days as (
    select d::date as day
    from generate_series(v_start, date_trunc('day', now()), interval '1 day') as d
  ),
  baseline as (
    select count(*) as cnt from public.profiles where created_at < v_start
  ),
  daily_profiles as (
    select created_at::date as day, count(*) as cnt
    from public.profiles where created_at >= v_start group by 1
  ),
  daily_revenue as (
    select s.created_at::date as day, sum(pp.price_cents) as cents
    from public.subscriptions s
    join public.premium_plans pp on pp.key = s.plan_key
    where s.created_at >= v_start group by 1
  ),
  daily_subs as (
    select created_at::date as day, count(*) as cnt
    from public.subscriptions where created_at >= v_start group by 1
  ),
  daily_matches as (
    select created_at::date as day, count(*) as cnt
    from public.matches where created_at >= v_start group by 1
  ),
  daily_messages as (
    select created_at::date as day, count(*) as cnt
    from public.messages where created_at >= v_start group by 1
  ),
  daily_active as (
    select activity.day, count(distinct activity.profile_id) as cnt from (
      select created_at::date as day, sender_id as profile_id
        from public.messages where created_at >= v_start
      union all
      select created_at::date, swiper_id
        from public.swipes where created_at >= v_start
      union all
      select last_active_at::date, id
        from public.profiles where last_active_at >= v_start
    ) activity group by 1
  ),
  merged as (
    select days.day,
      coalesce(dp.cnt, 0)    as new_users,
      coalesce(dr.cents, 0)  as revenue_cents,
      coalesce(da.cnt, 0)    as active_users,
      coalesce(dm.cnt, 0)    as matches,
      coalesce(dms.cnt, 0)   as messages,
      coalesce(ds.cnt, 0)    as subscriptions
    from days
    left join daily_profiles dp on dp.day = days.day
    left join daily_revenue  dr on dr.day = days.day
    left join daily_active   da on da.day = days.day
    left join daily_matches  dm on dm.day = days.day
    left join daily_messages dms on dms.day = days.day
    left join daily_subs     ds on ds.day = days.day
  ),
  cumulated as (
    select m.*,
      (select b.cnt from baseline b) + sum(m.new_users) over (order by m.day) as total_users
    from merged m
  )
  select jsonb_build_object(
    'series', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'day', to_char(c.day, 'YYYY-MM-DD'),
        'new_users', c.new_users,
        'total_users', c.total_users,
        'revenue_cents', c.revenue_cents,
        'active_users', c.active_users,
        'matches', c.matches,
        'messages', c.messages,
        'subscriptions', c.subscriptions
      ) order by c.day), '[]'::jsonb)
      from cumulated c
    ),
    'countries', (
      select coalesce(jsonb_agg(to_jsonb(t) order by t.count desc), '[]'::jsonb) from (
        select p.country, count(*)::int as count
        from public.profiles p group by p.country
        order by count(*) desc limit 8
      ) t
    ),
    'genders', (
      select coalesce(jsonb_agg(to_jsonb(g)), '[]'::jsonb) from (
        select p.gender, count(*)::int as count
        from public.profiles p group by p.gender
      ) g
    )
  ) into result;

  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_dashboard_stats()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
begin
  if not public.is_admin() then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  select jsonb_build_object(
    'total_users', (select count(*) from public.profiles),
    'online_users', (select count(*) from public.profiles
      where last_active_at > now() - interval '5 minutes'),
    'new_users_today', (select count(*) from public.profiles
      where created_at >= date_trunc('day', now())),
    'active_subscriptions', (select count(*) from public.subscriptions
      where status = 'active' and (expires_at is null or expires_at > now())),
    'revenue_cents', (select coalesce(sum(pp.price_cents), 0)
      from public.subscriptions s
      join public.premium_plans pp on pp.key = s.plan_key
      where s.status = 'active' and (s.expires_at is null or s.expires_at > now())),
    'matches_today', (select count(*) from public.matches
      where created_at >= date_trunc('day', now())),
    'messages_today', (select count(*) from public.messages
      where created_at >= date_trunc('day', now())),
    'reports_pending', (select count(*) from public.reports
      where status = 'pending'),
    'kyc_pending', (select count(*) from public.kyc_submissions
      where status = 'pending'),
    'registrations_14d', (
      select coalesce(
        jsonb_agg(jsonb_build_object('day', to_char(d.day, 'YYYY-MM-DD'),
                                     'count', coalesce(r.cnt, 0)) order by d.day),
        '[]'::jsonb)
      from generate_series(date_trunc('day', now()) - interval '13 days',
                           date_trunc('day', now()), interval '1 day') as d(day)
      left join (
        select date_trunc('day', created_at) as day, count(*) as cnt
        from public.profiles
        where created_at >= date_trunc('day', now()) - interval '13 days'
        group by 1
      ) r on r.day = d.day
    )
  ) into result;

  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_delete_coupon(p_code text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  delete from public.coupons where code = upper(trim(p_code));

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'coupon.delete', 'coupon', upper(trim(p_code)), '{}'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_delete_user(p_user_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_email text;
begin
  if public.admin_role_level() < 4 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if p_user_id = (select auth.uid()) then
    raise exception 'cannot delete your own account' using errcode = '42501';
  end if;
  if exists (select 1 from public.admin_users au where au.user_id = p_user_id and au.is_active) then
    raise exception 'cannot delete a back-office account' using errcode = '42501';
  end if;

  select email into v_email from auth.users where id = p_user_id;
  if v_email is null then
    raise exception 'user not found' using errcode = 'P0002';
  end if;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'user.delete', 'user', p_user_id::text,
          jsonb_build_object('email', v_email));

  delete from auth.users where id = p_user_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_get_settings()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  select jsonb_object_agg(key, value) into result from public.app_settings;
  return coalesce(result, '{}'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_get_ticket(p_ticket_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
begin
  if public.admin_role_level() < 1 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  select jsonb_build_object(
    'ticket', jsonb_build_object(
      'id', t.id, 'subject', t.subject, 'category', t.category, 'status', t.status,
      'priority', t.priority, 'created_at', t.created_at, 'updated_at', t.updated_at,
      'assigned_to', t.assigned_to,
      'assignee_name', (select au.display_name from public.admin_users au where au.user_id = t.assigned_to),
      'member', jsonb_build_object('id', p.id,
        'name', nullif(concat_ws(' ', p.first_name, p.last_name), ''),
        'email', p.email, 'avatar', p.avatar_url)
    ),
    'messages', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', m.id, 'body', m.body, 'is_internal', m.is_internal,
        'is_from_member', m.is_from_member, 'created_at', m.created_at,
        'author_name', case when m.is_from_member then coalesce(p.first_name, 'Membre')
                            else coalesce((select au.display_name from public.admin_users au where au.user_id = m.author_id), 'Équipe') end
      ) order by m.created_at), '[]'::jsonb)
      from public.support_messages m where m.ticket_id = t.id
    )
  ) into result
  from public.support_tickets t
  left join public.profiles p on p.id = t.profile_id
  where t.id = p_ticket_id;

  if result is null then
    raise exception 'ticket not found' using errcode = 'P0002';
  end if;
  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_get_user_details(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
begin
  if public.admin_role_level() < 0 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  select jsonb_build_object(
    'profile', to_jsonb(p) - 'location' - 'notification_prefs' - 'privacy_prefs',
    'auth', (
      select jsonb_build_object(
        'email', u.email,
        'created_at', u.created_at,
        'email_confirmed_at', u.email_confirmed_at,
        'last_sign_in_at', u.last_sign_in_at
      ) from auth.users u where u.id = p.id
    ),
    'is_admin_account', exists (
      select 1 from public.admin_users au where au.user_id = p.id and au.is_active
    ),
    'photos', (
      select coalesce(jsonb_agg(to_jsonb(ph) order by ph.position), '[]'::jsonb)
      from public.profile_photos ph where ph.profile_id = p.id
    ),
    'interests', (
      select coalesce(jsonb_agg(i.label order by i.label), '[]'::jsonb)
      from public.profile_interests pi
      join public.interests i on i.id = pi.interest_id
      where pi.profile_id = p.id
    ),
    'languages', (
      select coalesce(jsonb_agg(l.label order by l.label), '[]'::jsonb)
      from public.profile_languages pl
      join public.languages l on l.id = pl.language_id
      where pl.profile_id = p.id
    ),
    'relationship_goal', (
      select rg.label from public.relationship_goals rg where rg.id = p.relationship_goal_id
    ),
    'religion', (
      select r.label from public.religions r where r.id = p.religion_id
    ),
    'subscription', (
      select jsonb_build_object(
        'plan_label', pp.label, 'status', s.status,
        'starts_at', s.starts_at, 'expires_at', s.expires_at, 'provider', s.provider
      )
      from public.subscriptions s
      join public.premium_plans pp on pp.key = s.plan_key
      where s.profile_id = p.id
      order by s.created_at desc limit 1
    ),
    'devices', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'platform', pt.platform, 'updated_at', pt.updated_at,
        'token_preview', left(pt.token, 18) || '…'
      ) order by pt.updated_at desc), '[]'::jsonb)
      from public.push_tokens pt where pt.profile_id = p.id
    ),
    'kyc', (
      select coalesce(jsonb_agg(to_jsonb(k) order by k.submitted_at desc), '[]'::jsonb)
      from public.kyc_submissions k where k.profile_id = p.id
    ),
    'reports_received', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', r.id, 'reason', r.reason, 'details', r.details, 'status', r.status,
        'created_at', r.created_at,
        'reporter_name', (select pr.first_name from public.profiles pr where pr.id = r.reporter_id)
      ) order by r.created_at desc), '[]'::jsonb)
      from public.reports r where r.reported_id = p.id
    ),
    'reports_made', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', r.id, 'reason', r.reason, 'status', r.status, 'created_at', r.created_at,
        'reported_name', (select pr.first_name from public.profiles pr where pr.id = r.reported_id)
      ) order by r.created_at desc), '[]'::jsonb)
      from public.reports r where r.reporter_id = p.id
    ),
    'conversations', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'match_id', m.id,
        'matched_at', m.created_at,
        'partner_id', case when m.profile_a = p.id then m.profile_b else m.profile_a end,
        'partner_name', (select pr.first_name from public.profiles pr
                         where pr.id = case when m.profile_a = p.id then m.profile_b else m.profile_a end),
        'partner_avatar', (select pr.avatar_url from public.profiles pr
                           where pr.id = case when m.profile_a = p.id then m.profile_b else m.profile_a end),
        'message_count', (select count(*) from public.messages msg where msg.match_id = m.id),
        'last_message_at', (select max(msg.created_at) from public.messages msg where msg.match_id = m.id)
      ) order by m.created_at desc), '[]'::jsonb)
      from public.matches m
      where m.profile_a = p.id or m.profile_b = p.id
    ),
    'login_history', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'action', a.payload ->> 'action',
        'created_at', a.created_at,
        'ip', coalesce(nullif(a.ip_address, ''), null)
      ) order by a.created_at desc), '[]'::jsonb)
      from (
        select * from auth.audit_log_entries ale
        where ale.payload ->> 'actor_id' = p.id::text
          and ale.payload ->> 'action' in ('login', 'logout', 'user_signedup', 'user_recovery_requested')
        order by ale.created_at desc limit 15
      ) a
    ),
    'admin_log', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'action', al.action, 'meta', al.meta, 'created_at', al.created_at,
        'admin_name', (select au.display_name from public.admin_users au where au.user_id = al.admin_id)
      ) order by al.created_at desc), '[]'::jsonb)
      from (
        select * from public.admin_audit_log
        where target_type = 'user' and target_id = p.id::text
        order by created_at desc limit 10
      ) al
    )
  ) into result
  from public.profiles p
  where p.id = p_user_id;

  if result is null then
    raise exception 'user not found' using errcode = 'P0002';
  end if;

  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_grant_role(p_email text, p_role admin_role, p_display_name text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid uuid;
  v_email text := lower(trim(p_email));
begin
  if public.admin_role_level() < 4 then
    raise exception 'super admin required' using errcode = '42501';
  end if;
  if v_email is null or v_email = '' or position('@' in v_email) = 0 then
    raise exception 'Adresse e-mail invalide.' using errcode = '22023';
  end if;

  select id into v_uid from auth.users where lower(email) = v_email;

  if v_uid is null then
    insert into public.admin_invites (email, role, display_name, invited_by)
    values (v_email, p_role, nullif(trim(coalesce(p_display_name, '')), ''), (select auth.uid()))
    on conflict (email) do update set
      role = excluded.role,
      display_name = coalesce(excluded.display_name, public.admin_invites.display_name),
      invited_by = excluded.invited_by,
      created_at = now();
    insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
    values ((select auth.uid()), 'admin.invite', 'admin', v_email,
            jsonb_build_object('role', p_role, 'email', v_email));
    return;
  end if;

  insert into public.admin_users (user_id, role, display_name, is_active)
  values (v_uid, p_role, coalesce(nullif(trim(coalesce(p_display_name, '')), ''), split_part(v_email, '@', 1)), true)
  on conflict (user_id) do update set
    role = excluded.role,
    display_name = coalesce(excluded.display_name, public.admin_users.display_name),
    is_active = true;
  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'admin.grant', 'admin', v_uid::text,
          jsonb_build_object('role', p_role, 'email', v_email));
end; $function$;

CREATE OR REPLACE FUNCTION public.admin_grant_subscription(p_user_id uuid, p_plan_key text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_id uuid;
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  v_id := public.grant_subscription(p_user_id, p_plan_key, 'admin', 'manual-upgrade');

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'subscription.grant', 'user', p_user_id::text,
          jsonb_build_object('plan_key', p_plan_key, 'subscription_id', v_id));

  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_list_admins()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 4 then raise exception 'super admin required' using errcode = '42501'; end if;
  return (
    select coalesce(jsonb_agg(row_to_json(t)), '[]'::jsonb) from (
      select au.user_id, au.role::text as role, au.display_name, au.is_active,
             au.created_at, u.email, u.last_sign_in_at, false as pending
      from public.admin_users au join auth.users u on u.id = au.user_id
      union all
      select null::uuid, ai.role::text, ai.display_name, true, ai.created_at,
             ai.email, null::timestamptz, true
      from public.admin_invites ai
      order by pending, created_at
    ) t
  );
end; $function$;

CREATE OR REPLACE FUNCTION public.admin_list_coupons()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  return (
    select coalesce(jsonb_agg(to_jsonb(c) order by c.created_at desc), '[]'::jsonb)
    from public.coupons c
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_list_kyc(p_status text DEFAULT 'pending'::text, p_query text DEFAULT NULL::text, p_limit integer DEFAULT 25, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
  v_limit int := least(greatest(coalesce(p_limit, 25), 1), 100);
  v_offset int := greatest(coalesce(p_offset, 0), 0);
begin
  if public.admin_role_level() < 2 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  with base as (
    select k.*, p.first_name, p.last_name, p.email, p.avatar_url, p.city, p.country
    from public.kyc_submissions k
    join public.profiles p on p.id = k.profile_id
    where (p_status is null or k.status = p_status)
      and (
        p_query is null or p_query = '' or
        p.first_name ilike '%' || p_query || '%' or
        p.last_name ilike '%' || p_query || '%' or
        p.email ilike '%' || p_query || '%'
      )
  )
  select jsonb_build_object(
    'total', (select count(*) from base),
    'counts', (
      select jsonb_object_agg(s.status, s.cnt) from (
        select k.status, count(*) as cnt from public.kyc_submissions k group by k.status
      ) s
    ),
    'items', (
      select coalesce(jsonb_agg(to_jsonb(b)), '[]'::jsonb)
      from (select * from base
            order by submitted_at desc
            limit v_limit offset v_offset) b
    )
  ) into result;

  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_list_photos(p_status text DEFAULT NULL::text, p_query text DEFAULT NULL::text, p_limit integer DEFAULT 30, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
  v_limit int := least(greatest(coalesce(p_limit, 30), 1), 100);
  v_offset int := greatest(coalesce(p_offset, 0), 0);
begin
  if public.admin_role_level() < 2 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  with base as (
    select ph.id, ph.url, ph.profile_id, ph.is_primary, ph.moderation_status,
           ph.moderation_note, ph.moderated_at, ph.created_at,
           pr.first_name, pr.email, pr.account_status,
           (select count(*) from public.reports r
              where r.reported_id = ph.profile_id and r.status = 'open') as open_reports
    from public.profile_photos ph
    join public.profiles pr on pr.id = ph.profile_id
    where (p_status is null or p_status = '' or ph.moderation_status = p_status)
      and (p_query is null or p_query = ''
           or pr.first_name ilike '%' || p_query || '%'
           or pr.email ilike '%' || p_query || '%')
  )
  select jsonb_build_object(
    'total', (select count(*) from base),
    'items', (
      select coalesce(jsonb_agg(row_to_json(b) order by b.open_reports desc, b.created_at desc), '[]'::jsonb)
      from (select * from base order by open_reports desc, created_at desc limit v_limit offset v_offset) b
    )
  ) into result;
  return result;
end; $function$;

CREATE OR REPLACE FUNCTION public.admin_list_reports(p_status text DEFAULT 'pending'::text, p_query text DEFAULT NULL::text, p_limit integer DEFAULT 25, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
  v_limit int := least(greatest(coalesce(p_limit, 25), 1), 100);
  v_offset int := greatest(coalesce(p_offset, 0), 0);
begin
  if public.admin_role_level() < 2 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  with base as (
    select r.*,
      rep.first_name as reporter_name, rep.avatar_url as reporter_avatar,
      tgt.first_name as reported_name, tgt.last_name as reported_last,
      tgt.avatar_url as reported_avatar, tgt.account_status as reported_status,
      tgt.email as reported_email
    from public.reports r
    left join public.profiles rep on rep.id = r.reporter_id
    left join public.profiles tgt on tgt.id = r.reported_id
    where (p_status is null or r.status = p_status)
      and (
        p_query is null or p_query = '' or
        r.reason ilike '%' || p_query || '%' or
        tgt.first_name ilike '%' || p_query || '%' or
        tgt.email ilike '%' || p_query || '%'
      )
  )
  select jsonb_build_object(
    'total', (select count(*) from base),
    'counts', (
      select coalesce(jsonb_object_agg(s.status, s.cnt), '{}'::jsonb) from (
        select status, count(*) as cnt from public.reports group by status
      ) s
    ),
    'items', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', b.id,
        'reason', b.reason,
        'details', b.details,
        'status', b.status,
        'created_at', b.created_at,
        'reviewed_at', b.reviewed_at,
        'reporter', jsonb_build_object('id', b.reporter_id, 'name', b.reporter_name, 'avatar', b.reporter_avatar),
        'reported', jsonb_build_object(
          'id', b.reported_id,
          'name', nullif(concat_ws(' ', b.reported_name, b.reported_last), ''),
          'email', b.reported_email,
          'avatar', b.reported_avatar,
          'account_status', b.reported_status,
          'total_reports', (select count(*) from public.reports r2 where r2.reported_id = b.reported_id)
        )
      ) order by b.created_at desc), '[]'::jsonb)
      from (select * from base order by created_at desc limit v_limit offset v_offset) b
    )
  ) into result;

  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_list_subscriptions(p_status text DEFAULT NULL::text, p_query text DEFAULT NULL::text, p_limit integer DEFAULT 25, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
  v_limit int := least(greatest(coalesce(p_limit, 25), 1), 100);
  v_offset int := greatest(coalesce(p_offset, 0), 0);
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  with base as (
    select s.*, pp.label as plan_label, pp.price_cents, pp.currency,
      p.first_name, p.last_name, p.email, p.avatar_url
    from public.subscriptions s
    join public.premium_plans pp on pp.key = s.plan_key
    join public.profiles p on p.id = s.profile_id
    where (p_status is null or s.status = p_status)
      and (
        p_query is null or p_query = '' or
        p.first_name ilike '%' || p_query || '%' or
        p.email ilike '%' || p_query || '%'
      )
  )
  select jsonb_build_object(
    'total', (select count(*) from base),
    'counts', (
      select coalesce(jsonb_object_agg(s.status, s.cnt), '{}'::jsonb) from (
        select status, count(*) as cnt from public.subscriptions group by status
      ) s
    ),
    'items', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', b.id,
        'profile', jsonb_build_object(
          'id', b.profile_id,
          'name', nullif(concat_ws(' ', b.first_name, b.last_name), ''),
          'email', b.email, 'avatar', b.avatar_url
        ),
        'plan_key', b.plan_key,
        'plan_label', b.plan_label,
        'price_cents', b.price_cents,
        'currency', b.currency,
        'status', b.status,
        'provider', b.provider,
        'starts_at', b.starts_at,
        'expires_at', b.expires_at,
        'created_at', b.created_at
      ) order by b.created_at desc), '[]'::jsonb)
      from (select * from base order by created_at desc limit v_limit offset v_offset) b
    )
  ) into result;

  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_list_templates()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  return (select coalesce(jsonb_agg(to_jsonb(t) order by t.channel, t.name), '[]'::jsonb)
          from public.message_templates t);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_list_tickets(p_status text DEFAULT 'open'::text, p_query text DEFAULT NULL::text, p_limit integer DEFAULT 25, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
  v_limit int := least(greatest(coalesce(p_limit, 25), 1), 100);
  v_offset int := greatest(coalesce(p_offset, 0), 0);
begin
  if public.admin_role_level() < 1 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  with base as (
    select t.*, p.first_name, p.last_name, p.email, p.avatar_url,
      au.display_name as assignee_name,
      (select count(*) from public.support_messages m where m.ticket_id = t.id) as message_count
    from public.support_tickets t
    left join public.profiles p on p.id = t.profile_id
    left join public.admin_users au on au.user_id = t.assigned_to
    where (p_status is null or p_status = '' or t.status = p_status)
      and (p_query is null or p_query = '' or t.subject ilike '%' || p_query || '%'
           or p.first_name ilike '%' || p_query || '%' or p.email ilike '%' || p_query || '%')
  )
  select jsonb_build_object(
    'total', (select count(*) from base),
    'counts', (select coalesce(jsonb_object_agg(status, cnt), '{}'::jsonb)
               from (select status, count(*) as cnt from public.support_tickets group by status) s),
    'items', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', b.id, 'subject', b.subject, 'category', b.category, 'status', b.status,
        'priority', b.priority, 'created_at', b.created_at, 'updated_at', b.updated_at,
        'message_count', b.message_count, 'assignee_name', b.assignee_name, 'assigned_to', b.assigned_to,
        'member', jsonb_build_object('id', b.profile_id,
          'name', nullif(concat_ws(' ', b.first_name, b.last_name), ''),
          'email', b.email, 'avatar', b.avatar_url)
      ) order by b.updated_at desc), '[]'::jsonb)
      from (select * from base order by updated_at desc limit v_limit offset v_offset) b
    )
  ) into result;
  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_list_users(p_query text DEFAULT NULL::text, p_status text DEFAULT NULL::text, p_gender text DEFAULT NULL::text, p_verified boolean DEFAULT NULL::boolean, p_limit integer DEFAULT 25, p_offset integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
  v_limit int := least(greatest(coalesce(p_limit, 25), 1), 100);
  v_offset int := greatest(coalesce(p_offset, 0), 0);
begin
  if public.admin_role_level() < 0 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  with filtered as (
    select p.*
    from public.profiles p
    where (p_status is null or p.account_status = p_status)
      and (p_gender is null or p.gender = p_gender)
      and (p_verified is null or p.is_verified = p_verified)
      and (
        p_query is null or p_query = '' or
        p.first_name ilike '%' || p_query || '%' or
        p.last_name ilike '%' || p_query || '%' or
        p.email ilike '%' || p_query || '%' or
        p.city ilike '%' || p_query || '%'
      )
  )
  select jsonb_build_object(
    'total', (select count(*) from filtered),
    'users', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', f.id,
        'first_name', f.first_name,
        'last_name', f.last_name,
        'email', f.email,
        'gender', f.gender,
        'city', f.city,
        'country', f.country,
        'avatar_url', f.avatar_url,
        'account_status', f.account_status,
        'is_verified', f.is_verified,
        'profile_completed', f.profile_completed,
        'created_at', f.created_at,
        'last_active_at', f.last_active_at,
        'kyc_status', (select k.status from public.kyc_submissions k
                       where k.profile_id = f.id
                       order by k.submitted_at desc limit 1),
        'is_premium', exists (select 1 from public.subscriptions s
                              where s.profile_id = f.id and s.status = 'active'
                                and (s.expires_at is null or s.expires_at > now()))
      )), '[]'::jsonb)
      from (select * from filtered
            order by last_active_at desc
            limit v_limit offset v_offset) f
    )
  ) into result;

  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_login_logs(p_limit integer DEFAULT 40)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'action', ale.payload ->> 'action',
      'actor', ale.payload ->> 'actor_username',
      'ip', ale.ip_address,
      'created_at', ale.created_at
    ) order by ale.created_at desc), '[]'::jsonb)
    from (
      select * from auth.audit_log_entries
      where payload ->> 'action' in ('login','logout','user_signedup','user_recovery_requested','token_refreshed')
      order by created_at desc
      limit least(greatest(coalesce(p_limit, 40), 1), 100)
    ) ale
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_moderate_photo(p_photo_id uuid, p_action text, p_note text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_status text;
  v_owner uuid;
begin
  if public.admin_role_level() < 2 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  v_status := case p_action
    when 'approve' then 'approved'
    when 'flag' then 'flagged'
    when 'hide' then 'hidden'
    else null end;
  if v_status is null then
    raise exception 'unknown action %', p_action;
  end if;

  update public.profile_photos
    set moderation_status = v_status,
        moderation_note = nullif(trim(coalesce(p_note, '')), ''),
        moderated_by = (select auth.uid()),
        moderated_at = now()
    where id = p_photo_id
    returning profile_id into v_owner;

  if v_owner is null then
    raise exception 'photo introuvable';
  end if;

  if v_status = 'hidden' then
    insert into public.notifications (profile_id, type, title, body, data)
    values (v_owner, 'admin', 'Photo masquée',
            'Une de vos photos a été masquée car elle ne respecte pas nos règles. Vous pouvez la remplacer.',
            jsonb_build_object('photo_id', p_photo_id));
  end if;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'photo.' || p_action, 'photo', p_photo_id::text,
          jsonb_build_object('owner', v_owner, 'note', p_note));
end; $function$;

CREATE OR REPLACE FUNCTION public.admin_moderation_stats()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 2 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'reports_pending', (select count(*) from public.reports where status = 'pending'),
    'reports_total', (select count(*) from public.reports),
    'warnings_total', (select count(*) from public.admin_warnings),
    'suspended_users', (select count(*) from public.profiles where account_status = 'suspended'),
    'banned_users', (select count(*) from public.profiles where account_status = 'banned')
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_notification_history(p_limit integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  result jsonb;
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', b.id, 'title', b.title, 'body', b.body, 'audience', b.audience,
    'status', b.status, 'recipients_count', b.recipients_count,
    'scheduled_for', b.scheduled_for, 'sent_at', b.sent_at, 'created_at', b.created_at,
    'author', (select au.display_name from public.admin_users au where au.user_id = b.created_by)
  ) order by b.created_at desc), '[]'::jsonb) into result
  from (
    select * from public.admin_broadcasts order by created_at desc
    limit least(greatest(coalesce(p_limit, 30), 1), 100)
  ) b;

  return result;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_premium_stats()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  return jsonb_build_object(
    'active', (select count(*) from public.subscriptions where status = 'active' and (expires_at is null or expires_at > now())),
    'expired', (select count(*) from public.subscriptions where status = 'expired'),
    'canceled', (select count(*) from public.subscriptions where status = 'canceled'),
    'revenue_total_cents', (
      select coalesce(sum(pp.price_cents), 0)
      from public.subscriptions s join public.premium_plans pp on pp.key = s.plan_key
      where s.status in ('active', 'expired')
    ),
    'mrr_cents', (
      -- Revenu normalisé sur 30 jours des abonnements actifs.
      select coalesce(round(sum(pp.price_cents::numeric * 30 / nullif(pp.duration_days, 0))), 0)
      from public.subscriptions s join public.premium_plans pp on pp.key = s.plan_key
      where s.status = 'active' and (s.expires_at is null or s.expires_at > now())
    ),
    'by_plan', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'plan_key', pp.key, 'label', pp.label, 'price_cents', pp.price_cents,
        'active_count', (
          select count(*) from public.subscriptions s
          where s.plan_key = pp.key and s.status = 'active' and (s.expires_at is null or s.expires_at > now())
        )
      ) order by pp.sort_order), '[]'::jsonb)
      from public.premium_plans pp
    )
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_recent_activity(p_limit integer DEFAULT 20)
 RETURNS TABLE(kind text, label text, detail text, happened_at timestamp with time zone)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not public.is_admin() then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  return query
  select * from (
    (
      select 'signup'::text as kind,
        coalesce(p.first_name, split_part(coalesce(p.email, ''), '@', 1)) as label,
        nullif(concat_ws(' · ', p.city, p.country), '') as detail,
        p.created_at as happened_at
      from public.profiles p
      order by p.created_at desc limit 50
    )
    union all
    (
      select 'match',
        concat(coalesce(pa.first_name, '?'), ' & ', coalesce(pb.first_name, '?')),
        null::text,
        m.created_at
      from public.matches m
      join public.profiles pa on pa.id = m.profile_a
      join public.profiles pb on pb.id = m.profile_b
      order by m.created_at desc limit 50
    )
    union all
    (
      select 'kyc',
        coalesce(p.first_name, 'Membre'),
        k.status,
        k.submitted_at
      from public.kyc_submissions k
      join public.profiles p on p.id = k.profile_id
      order by k.submitted_at desc limit 50
    )
    union all
    (
      select 'report',
        r.reason,
        r.status,
        r.created_at
      from public.reports r
      order by r.created_at desc limit 50
    )
    union all
    (
      select 'subscription',
        concat(coalesce(p.first_name, 'Membre'), ' · ', pp.label),
        s.status,
        s.created_at
      from public.subscriptions s
      join public.profiles p on p.id = s.profile_id
      join public.premium_plans pp on pp.key = s.plan_key
      order by s.created_at desc limit 50
    )
  ) events
  order by events.happened_at desc
  limit least(greatest(coalesce(p_limit, 20), 1), 50);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_reply_ticket(p_ticket_id uuid, p_body text, p_internal boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 1 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if nullif(trim(coalesce(p_body, '')), '') is null then
    raise exception 'message required';
  end if;

  insert into public.support_messages (ticket_id, author_id, is_internal, is_from_member, body)
  values (p_ticket_id, (select auth.uid()), p_internal, false, p_body);

  update public.support_tickets
  set status = case when status = 'closed' then 'open' else status end, updated_at = now()
  where id = p_ticket_id;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), case when p_internal then 'ticket.note' else 'ticket.reply' end,
          'ticket', p_ticket_id::text, '{}'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_review_kyc(p_ids uuid[], p_status text, p_reason text DEFAULT NULL::text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_count int;
begin
  if public.admin_role_level() < 2 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if p_status not in ('approved', 'rejected') then
    raise exception 'invalid status %', p_status;
  end if;
  if p_status = 'rejected' and nullif(trim(coalesce(p_reason, '')), '') is null then
    raise exception 'rejection reason required';
  end if;

  update public.kyc_submissions set
    status = p_status,
    rejection_reason = case when p_status = 'rejected' then p_reason else null end,
    reviewed_at = now()
  where id = any (p_ids);

  get diagnostics v_count = row_count;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  select (select auth.uid()), 'kyc.' || p_status, 'kyc', k::text,
         jsonb_build_object('reason', p_reason)
  from unnest(p_ids) as k;

  return v_count;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_review_reports(p_ids uuid[], p_status text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_count int;
begin
  if public.admin_role_level() < 2 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if p_status not in ('resolved', 'dismissed', 'pending') then
    raise exception 'invalid status %', p_status;
  end if;

  update public.reports set
    status = p_status,
    reviewed_at = case when p_status = 'pending' then null else now() end
  where id = any (p_ids);
  get diagnostics v_count = row_count;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  select (select auth.uid()), 'report.' || p_status, 'report', r::text, '{}'::jsonb
  from unnest(p_ids) as r;

  return v_count;
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_revoke_role(p_user_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 4 then
    raise exception 'super admin required' using errcode = '42501';
  end if;
  if p_user_id = (select auth.uid()) then
    raise exception 'cannot revoke your own access' using errcode = '42501';
  end if;

  delete from public.admin_users where user_id = p_user_id;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'admin.revoke', 'admin', p_user_id::text, '{}'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_role_level()
 RETURNS integer
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select case (
    select role from public.admin_users
    where user_id = (select auth.uid()) and is_active
  )
    when 'super_admin' then 4
    when 'admin' then 3
    when 'moderator' then 2
    when 'support' then 1
    when 'viewer' then 0
    else -1
  end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_search_profiles(p_query text, p_limit integer DEFAULT 8)
 RETURNS TABLE(id uuid, first_name text, last_name text, email text, city text, country text, avatar_url text, account_status text, is_verified boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not public.is_admin() then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  return query
  select p.id, p.first_name, p.last_name, p.email, p.city, p.country,
         p.avatar_url, p.account_status, p.is_verified
  from public.profiles p
  where p.first_name ilike '%' || p_query || '%'
     or p.last_name ilike '%' || p_query || '%'
     or p.email ilike '%' || p_query || '%'
     or p.city ilike '%' || p_query || '%'
  order by p.last_active_at desc
  limit least(greatest(p_limit, 1), 25);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_send_notification(p_title text, p_body text, p_audience jsonb DEFAULT '{"type": "all"}'::jsonb, p_scheduled_for timestamp with time zone DEFAULT NULL::timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_count int;
  v_broadcast_id uuid;
  v_scheduled boolean := p_scheduled_for is not null and p_scheduled_for > now();
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if nullif(trim(coalesce(p_title, '')), '') is null
     or nullif(trim(coalesce(p_body, '')), '') is null then
    raise exception 'title and body are required';
  end if;

  select count(*) into v_count from public.admin_audience_profiles(p_audience);

  insert into public.admin_broadcasts (title, body, audience, status, recipients_count, scheduled_for, sent_at, created_by)
  values (
    p_title, p_body, p_audience,
    case when v_scheduled then 'scheduled' else 'sent' end,
    v_count,
    p_scheduled_for,
    case when v_scheduled then null else now() end,
    (select auth.uid())
  )
  returning id into v_broadcast_id;

  -- Envoi immédiat : une notification par membre ciblé.
  if not v_scheduled then
    insert into public.notifications (profile_id, type, title, body, data)
    select ap.profile_id, 'admin', p_title, p_body,
           jsonb_build_object('broadcast_id', v_broadcast_id)
    from public.admin_audience_profiles(p_audience) ap;
  end if;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()),
          case when v_scheduled then 'notification.schedule' else 'notification.send' end,
          'broadcast', v_broadcast_id::text,
          jsonb_build_object('recipients', v_count, 'audience', p_audience));

  return jsonb_build_object(
    'broadcast_id', v_broadcast_id,
    'recipients', v_count,
    'scheduled', v_scheduled
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_set_account_status(p_user_id uuid, p_status text, p_reason text DEFAULT NULL::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 2 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if p_status not in ('active', 'suspended', 'banned') then
    raise exception 'invalid status %', p_status;
  end if;
  if exists (select 1 from public.admin_users au where au.user_id = p_user_id and au.is_active) then
    raise exception 'cannot moderate a back-office account' using errcode = '42501';
  end if;

  update public.profiles set
    account_status = p_status,
    status_reason = case when p_status = 'active' then null else p_reason end,
    status_changed_at = now()
  where id = p_user_id;

  if not found then
    raise exception 'user not found' using errcode = 'P0002';
  end if;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'user.status.' || p_status, 'user', p_user_id::text,
          jsonb_build_object('reason', p_reason));
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_set_admin_active(p_user_id uuid, p_active boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 4 then
    raise exception 'super admin required' using errcode = '42501';
  end if;
  if p_user_id = (select auth.uid()) then
    raise exception 'cannot change your own access' using errcode = '42501';
  end if;

  update public.admin_users set is_active = p_active where user_id = p_user_id;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()),
          case when p_active then 'admin.enable' else 'admin.disable' end,
          'admin', p_user_id::text, '{}'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_set_profile_verified(p_user_id uuid, p_verified boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 2 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  update public.profiles set is_verified = p_verified where id = p_user_id;
  if not found then
    raise exception 'user not found' using errcode = 'P0002';
  end if;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()),
          case when p_verified then 'user.verify' else 'user.unverify' end,
          'user', p_user_id::text, '{}'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_temp_ban(p_user_id uuid, p_days integer, p_reason text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_days int := least(greatest(coalesce(p_days, 1), 1), 3650);
begin
  if public.admin_role_level() < 2 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if exists (select 1 from public.admin_users au where au.user_id = p_user_id and au.is_active) then
    raise exception 'cannot moderate a back-office account' using errcode = '42501';
  end if;

  update public.profiles set
    account_status = 'suspended',
    status_reason = p_reason,
    suspended_until = now() + make_interval(days => v_days),
    status_changed_at = now()
  where id = p_user_id;

  if not found then
    raise exception 'user not found' using errcode = 'P0002';
  end if;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'user.temp_ban', 'user', p_user_id::text,
          jsonb_build_object('days', v_days, 'reason', p_reason));
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_update_profile(p_user_id uuid, p_patch jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  updated public.profiles;
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  update public.profiles p set
    first_name = case when p_patch ? 'first_name' then nullif(trim(p_patch ->> 'first_name'), '') else p.first_name end,
    last_name  = case when p_patch ? 'last_name'  then nullif(trim(p_patch ->> 'last_name'), '')  else p.last_name end,
    bio        = case when p_patch ? 'bio'        then nullif(trim(p_patch ->> 'bio'), '')        else p.bio end,
    city       = case when p_patch ? 'city'       then nullif(trim(p_patch ->> 'city'), '')       else p.city end,
    country    = case when p_patch ? 'country'    then nullif(trim(p_patch ->> 'country'), '')    else p.country end,
    profession = case when p_patch ? 'profession' then nullif(trim(p_patch ->> 'profession'), '') else p.profession end,
    gender     = case when p_patch ? 'gender'     then nullif(p_patch ->> 'gender', '')           else p.gender end,
    birth_date = case when p_patch ? 'birth_date' then nullif(p_patch ->> 'birth_date', '')::date else p.birth_date end
  where p.id = p_user_id
  returning p.* into updated;

  if updated.id is null then
    raise exception 'user not found' using errcode = 'P0002';
  end if;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'user.update', 'user', p_user_id::text,
          jsonb_build_object('fields', (select jsonb_agg(k) from jsonb_object_keys(p_patch) k)));

  return to_jsonb(updated) - 'location' - 'notification_prefs' - 'privacy_prefs';
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_update_setting(p_key text, p_value jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  insert into public.app_settings (key, value, updated_at, updated_by)
  values (p_key, p_value, now(), (select auth.uid()))
  on conflict (key) do update set value = excluded.value, updated_at = now(), updated_by = excluded.updated_by;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'setting.update', 'setting', p_key, p_value);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_update_ticket(p_ticket_id uuid, p_patch jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 1 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  update public.support_tickets set
    status = case when p_patch ? 'status' then p_patch ->> 'status' else status end,
    priority = case when p_patch ? 'priority' then p_patch ->> 'priority' else priority end,
    assigned_to = case when p_patch ? 'assigned_to'
                       then nullif(p_patch ->> 'assigned_to', '')::uuid else assigned_to end,
    updated_at = now()
  where id = p_ticket_id;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'ticket.update', 'ticket', p_ticket_id::text, p_patch);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_upsert_coupon(p_code text, p_patch jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_code text := upper(trim(p_code));
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if v_code is null or v_code = '' then
    raise exception 'coupon code required';
  end if;

  insert into public.coupons (code, description, discount_percent, plan_key, max_redemptions, valid_until, is_active)
  values (
    v_code,
    p_patch ->> 'description',
    coalesce((p_patch ->> 'discount_percent')::int, 10),
    nullif(p_patch ->> 'plan_key', ''),
    nullif(p_patch ->> 'max_redemptions', '')::int,
    nullif(p_patch ->> 'valid_until', '')::timestamptz,
    coalesce((p_patch ->> 'is_active')::boolean, true)
  )
  on conflict (code) do update set
    description = case when p_patch ? 'description' then excluded.description else public.coupons.description end,
    discount_percent = case when p_patch ? 'discount_percent' then excluded.discount_percent else public.coupons.discount_percent end,
    plan_key = case when p_patch ? 'plan_key' then excluded.plan_key else public.coupons.plan_key end,
    max_redemptions = case when p_patch ? 'max_redemptions' then excluded.max_redemptions else public.coupons.max_redemptions end,
    valid_until = case when p_patch ? 'valid_until' then excluded.valid_until else public.coupons.valid_until end,
    is_active = case when p_patch ? 'is_active' then excluded.is_active else public.coupons.is_active end;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'coupon.upsert', 'coupon', v_code, p_patch);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_upsert_plan(p_key text, p_patch jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  insert into public.premium_plans (key, label, price_cents, currency, duration_days, description, is_active, sort_order)
  values (
    p_key,
    coalesce(p_patch ->> 'label', p_key),
    coalesce((p_patch ->> 'price_cents')::int, 0),
    coalesce(p_patch ->> 'currency', 'EUR'),
    coalesce((p_patch ->> 'duration_days')::int, 30),
    p_patch ->> 'description',
    coalesce((p_patch ->> 'is_active')::boolean, true),
    coalesce((p_patch ->> 'sort_order')::int, 99)
  )
  on conflict (key) do update set
    label = case when p_patch ? 'label' then excluded.label else public.premium_plans.label end,
    price_cents = case when p_patch ? 'price_cents' then excluded.price_cents else public.premium_plans.price_cents end,
    currency = case when p_patch ? 'currency' then excluded.currency else public.premium_plans.currency end,
    duration_days = case when p_patch ? 'duration_days' then excluded.duration_days else public.premium_plans.duration_days end,
    description = case when p_patch ? 'description' then excluded.description else public.premium_plans.description end,
    is_active = case when p_patch ? 'is_active' then excluded.is_active else public.premium_plans.is_active end,
    sort_order = case when p_patch ? 'sort_order' then excluded.sort_order else public.premium_plans.sort_order end;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'plan.upsert', 'plan', p_key, p_patch);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_upsert_template(p_id uuid, p_patch jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  if p_id is null then
    insert into public.message_templates (key, channel, name, subject, body, is_active)
    values (
      coalesce(p_patch ->> 'key', 'template_' || substr(gen_random_uuid()::text, 1, 8)),
      coalesce(p_patch ->> 'channel', 'email'),
      coalesce(p_patch ->> 'name', 'Nouveau modèle'),
      p_patch ->> 'subject',
      coalesce(p_patch ->> 'body', ''),
      coalesce((p_patch ->> 'is_active')::boolean, true)
    );
  else
    update public.message_templates set
      name = coalesce(p_patch ->> 'name', name),
      subject = case when p_patch ? 'subject' then p_patch ->> 'subject' else subject end,
      body = coalesce(p_patch ->> 'body', body),
      is_active = coalesce((p_patch ->> 'is_active')::boolean, is_active)
    where id = p_id;
  end if;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'template.upsert', 'template', coalesce(p_id::text, p_patch ->> 'key'), p_patch);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_verify_email(p_user_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 3 then
    raise exception 'admin access required' using errcode = '42501';
  end if;

  update auth.users set email_confirmed_at = coalesce(email_confirmed_at, now())
  where id = p_user_id;
  if not found then
    raise exception 'user not found' using errcode = 'P0002';
  end if;

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'user.email_verified', 'user', p_user_id::text, '{}'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION public.admin_warn_user(p_user_id uuid, p_message text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if public.admin_role_level() < 2 then
    raise exception 'admin access required' using errcode = '42501';
  end if;
  if nullif(trim(coalesce(p_message, '')), '') is null then
    raise exception 'warning message required';
  end if;

  insert into public.admin_warnings (profile_id, admin_id, message)
  values (p_user_id, (select auth.uid()), p_message);

  insert into public.admin_audit_log (admin_id, action, target_type, target_id, meta)
  values ((select auth.uid()), 'user.warn', 'user', p_user_id::text,
          jsonb_build_object('message', p_message));
end;
$function$;

CREATE OR REPLACE FUNCTION public.grant_subscription(p_profile_id uuid, p_plan_key text, p_provider text, p_provider_ref text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_days int;
  v_base timestamptz;
  v_id uuid;
begin
  select duration_days into v_days from public.premium_plans where key = p_plan_key and is_active;
  if not found then
    raise exception 'UNKNOWN_PLAN';
  end if;

  -- Buying while already premium stacks on top of the current expiry.
  select greatest(now(), coalesce(max(expires_at), now()))
    into v_base
    from public.subscriptions
    where profile_id = p_profile_id and status = 'active';

  insert into public.subscriptions (profile_id, plan_key, status, provider, provider_ref, starts_at, expires_at)
  values (p_profile_id, p_plan_key, 'active', p_provider, p_provider_ref, now(), v_base + make_interval(days => v_days))
  returning id into v_id;
  return v_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.is_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select exists (
    select 1 from public.admin_users
    where user_id = (select auth.uid()) and is_active
  );
$function$;
