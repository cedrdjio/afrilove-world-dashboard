-- Apply as database owner after the mobile schema. Password is provisioned separately.
DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='afrilove_admin_api') THEN CREATE ROLE afrilove_admin_api LOGIN NOINHERIT; END IF; END $$;
CREATE SCHEMA IF NOT EXISTS afrilove_admin;
REVOKE ALL ON SCHEMA afrilove_admin FROM PUBLIC;
GRANT USAGE ON SCHEMA afrilove_admin, public, auth TO afrilove_admin_api;
CREATE TABLE IF NOT EXISTS afrilove_admin.sessions (
 token_hash text PRIMARY KEY, user_id uuid NOT NULL, expires_at timestamptz NOT NULL
);
CREATE INDEX IF NOT EXISTS admin_session_expiry ON afrilove_admin.sessions(expires_at);
CREATE TABLE IF NOT EXISTS afrilove_admin.attempts (
 key text PRIMARY KEY, count integer NOT NULL, window_start timestamptz NOT NULL
);
GRANT SELECT,INSERT,UPDATE,DELETE ON afrilove_admin.sessions,afrilove_admin.attempts TO afrilove_admin_api;
CREATE OR REPLACE FUNCTION afrilove_admin.identity(p_id uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT to_jsonb(a)||jsonb_build_object('email',u.email) FROM public.admin_users a
 JOIN public.profiles p ON p.id=a.user_id JOIN afrilove_v2."user" u ON u.id=a.user_id::text
 WHERE a.user_id=p_id AND a.is_active AND u."emailVerified" AND p.account_status='active'
$$;
CREATE OR REPLACE FUNCTION afrilove_admin.credential(p_email text) RETURNS TABLE(user_id uuid,password text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT a.user_id,c.password FROM public.admin_users a JOIN public.profiles p ON p.id=a.user_id
 JOIN afrilove_v2."user" u ON u.id=a.user_id::text
 JOIN afrilove_v2.account c ON c."userId"=u.id AND c."providerId"='credential'
 WHERE a.is_active AND u."emailVerified" AND p.account_status='active' AND lower(u.email)=lower(p_email)
$$;
CREATE OR REPLACE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT CASE WHEN session_user IN ('afrilove_v2_api','afrilove_admin_api') THEN
  (SELECT p.id FROM afrilove_v2."user" u JOIN public.profiles p ON p.id::text=u.id
   WHERE u.id=current_setting('afrilove.member_id',true) AND u."emailVerified" AND p.account_status='active')
 ELSE
  (SELECT l.profile_id FROM auth.profile_links l JOIN neon_auth."user" u ON u.id=l.identity_id
   JOIN public.profiles p ON p.id=l.profile_id
   WHERE u.id=(nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid
   AND u."emailVerified" AND NOT coalesce(u.banned,false) AND p.account_status='active')
 END
$$;
CREATE OR REPLACE FUNCTION afrilove_admin.media(p_ref text,p_kyc boolean) RETURNS TABLE(blob_path text,mime text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT m.blob_path,m.mime FROM afrilove_v2.media m
 WHERE (m.id::text=p_ref OR m.blob_path=p_ref OR '/api/media/'||m.id::text=p_ref)
 AND ((p_kyc AND m.kind='kyc' AND public.admin_role_level()>=2 AND EXISTS(
 SELECT 1 FROM public.kyc_submissions k WHERE k.profile_id=m.owner_id AND (p_ref IN(k.id_front_path,k.id_back_path,k.selfie_path) OR m.id::text IN(k.id_front_path,k.id_back_path,k.selfie_path) OR m.blob_path IN(k.id_front_path,k.id_back_path,k.selfie_path))))
 OR (NOT p_kyc AND m.kind='photo' AND public.admin_role_level()>=1))
$$;
CREATE OR REPLACE FUNCTION afrilove_admin.plans() RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT CASE WHEN public.admin_role_level()>=3 THEN coalesce(jsonb_agg(to_jsonb(p) ORDER BY sort_order),'[]'::jsonb) ELSE NULL END FROM public.premium_plans p
$$;
CREATE OR REPLACE FUNCTION afrilove_admin.verify_email(p_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 PERFORM public.admin_verify_email(p_id);
 UPDATE afrilove_v2."user" SET "emailVerified"=true,"updatedAt"=now() WHERE id=p_id::text;
END $$;
CREATE OR REPLACE FUNCTION afrilove_admin.audit_session(p_id uuid,p_action text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF p_action NOT IN ('login','logout') OR afrilove_admin.identity(p_id) IS NULL THEN RETURN; END IF;
 INSERT INTO public.admin_audit_log(admin_id,action,target_type,target_id,meta) VALUES(p_id,'admin.'||p_action,'admin',p_id::text,'{}'::jsonb);
END $$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA afrilove_admin FROM PUBLIC;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA afrilove_admin TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION auth.uid() TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_analytics(integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_audience_count(jsonb) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_audit_list(text, text, integer, integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_cancel_broadcast(uuid) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_cancel_subscription(uuid, boolean) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_catalog_delete(text, uuid) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_catalog_list(text) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_catalog_upsert(text, jsonb) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_conversation_messages(uuid, integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_dashboard_charts(integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_dashboard_stats() TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_delete_coupon(text) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_delete_user(uuid) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_get_settings() TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_get_ticket(uuid) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_get_user_details(uuid) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_grant_role(text, public.admin_role, text) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_grant_subscription(uuid, text) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_list_admins() TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_list_coupons() TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_list_kyc(text, text, integer, integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_list_reports(text, text, integer, integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_list_subscriptions(text, text, integer, integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_list_templates() TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_list_tickets(text, text, integer, integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_list_users(text, text, text, boolean, integer, integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_login_logs(integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_moderation_stats() TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_notification_history(integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_premium_stats() TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_recent_activity(integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_reply_ticket(uuid, text, boolean) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_review_kyc(uuid[], text, text) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_review_reports(uuid[], text) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_revoke_role(uuid) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_search_profiles(text, integer) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_send_notification(text, text, jsonb, timestamp with time zone) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_set_account_status(uuid, text, text) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_set_admin_active(uuid, boolean) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_set_profile_verified(uuid, boolean) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_temp_ban(uuid, integer, text) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_update_profile(uuid, jsonb) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_update_setting(text, jsonb) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_update_ticket(uuid, jsonb) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_upsert_coupon(text, jsonb) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_upsert_plan(text, jsonb) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_upsert_template(uuid, jsonb) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_verify_email(uuid) TO afrilove_admin_api;
GRANT EXECUTE ON FUNCTION public.admin_warn_user(uuid, text) TO afrilove_admin_api;
-- Deactivation matches the mobile application's delete flow and preserves accounting/audit records.
CREATE OR REPLACE FUNCTION afrilove_admin.delete_member(p_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF public.admin_role_level()<4 OR p_id=auth.uid() OR EXISTS(SELECT 1 FROM public.admin_users WHERE user_id=p_id AND is_active) THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 UPDATE public.profiles SET account_status='deleted',status_changed_at=now() WHERE id=p_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'User not found' USING ERRCODE='P0002'; END IF;
 DELETE FROM afrilove_v2.session WHERE "userId"=p_id::text;
 DELETE FROM afrilove_admin.sessions WHERE user_id=p_id;
 INSERT INTO public.admin_audit_log(admin_id,action,target_type,target_id,meta) VALUES(auth.uid(),'user.delete','user',p_id::text,jsonb_build_object('mode','logical'));
END $$;
-- Scheduled delivery is transaction-safe, idempotent and can be triggered from a portable worker.
CREATE OR REPLACE FUNCTION afrilove_admin.dispatch_due() RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE b record; n int; total int:=0;
BEGIN
 FOR b IN SELECT * FROM public.admin_broadcasts WHERE status='scheduled' AND scheduled_for<=now() ORDER BY scheduled_for LIMIT 20 FOR UPDATE SKIP LOCKED LOOP
  INSERT INTO public.notifications(profile_id,type,title,body,data)
  SELECT p.profile_id,'admin',b.title,b.body,jsonb_build_object('broadcast_id',b.id) FROM public.admin_audience_profiles(b.audience) p;
  GET DIAGNOSTICS n=ROW_COUNT;
  UPDATE public.admin_broadcasts SET status='sent',sent_at=now(),recipients_count=n WHERE id=b.id;
  total:=total+1;
 END LOOP;
 RETURN total;
END $$;
REVOKE ALL ON FUNCTION afrilove_admin.delete_member(uuid),afrilove_admin.dispatch_due() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION afrilove_admin.delete_member(uuid),afrilove_admin.dispatch_due() TO afrilove_admin_api;
-- Actual confirmed payment revenue, in original plan cents (EUR), not granted subscriptions.
CREATE OR REPLACE FUNCTION afrilove_admin.financial_stats(p_kind text,p_days integer DEFAULT 30) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE value jsonb; start_at timestamptz:=date_trunc('day',now())-make_interval(days=>least(greatest(coalesce(p_days,30),7),365)-1);
BEGIN
 IF public.admin_role_level()<0 THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 IF p_kind='dashboard' THEN
  value:=public.admin_dashboard_stats();
  RETURN value||jsonb_build_object('revenue_cents',(SELECT coalesce(sum(amount_source_cents),0) FROM public.payment_transactions WHERE status='completed'));
 ELSIF p_kind='analytics' THEN
  value:=public.admin_analytics(p_days);
  RETURN value||jsonb_build_object('revenue_period_cents',(SELECT coalesce(sum(amount_source_cents),0) FROM public.payment_transactions WHERE status='completed' AND paid_at>=start_at));
 ELSIF p_kind='charts' THEN
  value:=public.admin_dashboard_charts(p_days);
  RETURN value||jsonb_build_object('series',(SELECT coalesce(jsonb_agg(e||jsonb_build_object('revenue_cents',(SELECT coalesce(sum(amount_source_cents),0) FROM public.payment_transactions WHERE status='completed' AND paid_at::date=(e->>'day')::date)) ORDER BY e->>'day'),'[]'::jsonb) FROM jsonb_array_elements(value->'series') e));
 ELSIF p_kind='premium' THEN
  value:=public.admin_premium_stats();
  RETURN value||jsonb_build_object('revenue_total_cents',(SELECT coalesce(sum(amount_source_cents),0) FROM public.payment_transactions WHERE status='completed'),'mrr_cents',(SELECT coalesce(round(sum(t.amount_source_cents::numeric*30/nullif(p.duration_days,0))),0) FROM public.payment_transactions t JOIN public.subscriptions s ON s.id=t.subscription_id JOIN public.premium_plans p ON p.key=t.plan_key WHERE t.status='completed' AND s.status='active' AND (s.expires_at IS NULL OR s.expires_at>now())));
 END IF;
 RAISE EXCEPTION 'Unknown report';
END $$;
REVOKE ALL ON FUNCTION afrilove_admin.financial_stats(text,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION afrilove_admin.financial_stats(text,integer) TO afrilove_admin_api;
