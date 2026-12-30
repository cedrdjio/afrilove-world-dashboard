-- Independent administrative identities. Apply transactionally as database owner.
-- auth.users rows for staff are FK anchors ONLY: no email, profile, password, or login.
CREATE TABLE IF NOT EXISTS afrilove_admin.staff (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 email text NOT NULL UNIQUE CHECK (email=lower(trim(email)) AND position('@' in email)>1),
 created_at timestamptz NOT NULL DEFAULT now(),
 last_sign_in_at timestamptz,
 revoked_at timestamptz
);
CREATE TABLE IF NOT EXISTS afrilove_admin.staff_credentials (
 staff_id uuid PRIMARY KEY REFERENCES afrilove_admin.staff(id),
 password text NOT NULL CHECK (password ~ '^[0-9a-f]{32}:[0-9a-f]{128}$'),
 must_change_password boolean NOT NULL DEFAULT true,
 updated_at timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON afrilove_admin.staff,afrilove_admin.staff_credentials FROM PUBLIC,afrilove_v2_api,afrilove_admin_api;
-- Preserve mobile profile creation, but retire the old email-based automatic admin grants.
CREATE OR REPLACE FUNCTION public.handle_new_user() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM afrilove_admin.staff s WHERE s.id=NEW.id) AND NEW.aud='afrilove_staff' AND NEW.email IS NULL THEN RETURN NEW; END IF;
 INSERT INTO public.profiles(id,email,first_name) VALUES(NEW.id,NEW.email,nullif(trim(coalesce(NEW.raw_user_meta_data->>'first_name','')),'')) ON CONFLICT(id) DO NOTHING;
 RETURN NEW;
END $$;
CREATE OR REPLACE FUNCTION afrilove_admin.identity(p_id uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT to_jsonb(a)||jsonb_build_object('email',s.email,'must_change_password',c.must_change_password)
 FROM afrilove_admin.staff s JOIN public.admin_users a ON a.user_id=s.id
 JOIN afrilove_admin.staff_credentials c ON c.staff_id=s.id
 WHERE s.id=p_id AND a.is_active AND s.revoked_at IS NULL
$$;
CREATE OR REPLACE FUNCTION afrilove_admin.credential(p_email text) RETURNS TABLE(user_id uuid,password text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT s.id,c.password FROM afrilove_admin.staff s JOIN public.admin_users a ON a.user_id=s.id
 JOIN afrilove_admin.staff_credentials c ON c.staff_id=s.id
 WHERE a.is_active AND s.revoked_at IS NULL AND s.email=lower(trim(p_email))
$$;
CREATE OR REPLACE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT CASE WHEN session_user='afrilove_admin_api' THEN
  (SELECT s.id FROM afrilove_admin.staff s JOIN public.admin_users a ON a.user_id=s.id JOIN afrilove_admin.staff_credentials c ON c.staff_id=s.id
   WHERE s.id::text=current_setting('afrilove.staff_id',true) AND a.is_active AND s.revoked_at IS NULL AND NOT c.must_change_password)
 WHEN session_user='afrilove_v2_api' THEN
  (SELECT p.id FROM afrilove_v2."user" u JOIN public.profiles p ON p.id::text=u.id
   WHERE u.id=current_setting('afrilove.member_id',true) AND u."emailVerified" AND p.account_status='active')
 ELSE
  (SELECT l.profile_id FROM auth.profile_links l JOIN neon_auth."user" u ON u.id=l.identity_id JOIN public.profiles p ON p.id=l.profile_id
   WHERE u.id=(nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid AND u."emailVerified" AND NOT coalesce(u.banned,false) AND p.account_status='active')
 END
$$;
CREATE OR REPLACE FUNCTION public.admin_role_level() RETURNS integer LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT CASE WHEN session_user<>'afrilove_admin_api' THEN -1 ELSE coalesce((
 SELECT CASE a.role WHEN 'super_admin' THEN 4 WHEN 'admin' THEN 3 WHEN 'moderator' THEN 2 WHEN 'support' THEN 1 WHEN 'viewer' THEN 0 ELSE -1 END
 FROM public.admin_users a JOIN afrilove_admin.staff s ON s.id=a.user_id
 WHERE a.user_id=auth.uid() AND a.is_active AND s.revoked_at IS NULL),-1) END
$$;
CREATE OR REPLACE FUNCTION public.is_admin() RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT public.admin_role_level()>=0
$$;
-- Only a DB owner or the guarded create_staff routine can invoke the primitive.
CREATE OR REPLACE FUNCTION afrilove_admin.provision_staff(p_email text,p_name text,p_role public.admin_role,p_hash text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE new_id uuid;
BEGIN
 IF p_email IS NULL OR length(p_email)>254 OR p_email !~ '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$' OR p_role IS NULL OR length(coalesce(p_name,''))>120 THEN RAISE EXCEPTION 'Invalid staff account' USING ERRCODE='22023'; END IF;
 INSERT INTO afrilove_admin.staff(email) VALUES(lower(trim(p_email))) RETURNING id INTO new_id;
 -- Existing audit / support / settings FK references need an actor ID. It is NOT a client account.
 INSERT INTO auth.users(id,aud,role,created_at,updated_at) VALUES(new_id,'afrilove_staff','staff_actor',now(),now());
 INSERT INTO public.admin_users(user_id,role,display_name,is_active) VALUES(new_id,p_role,coalesce(nullif(trim(p_name),''),split_part(p_email,'@',1)),true);
 INSERT INTO afrilove_admin.staff_credentials(staff_id,password) VALUES(new_id,p_hash);
 RETURN new_id;
END $$;
REVOKE ALL ON FUNCTION afrilove_admin.provision_staff(text,text,public.admin_role,text) FROM PUBLIC,afrilove_admin_api,afrilove_v2_api;
CREATE OR REPLACE FUNCTION afrilove_admin.create_staff(p_email text,p_name text,p_role public.admin_role,p_hash text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE new_id uuid;
BEGIN
 IF public.admin_role_level()<4 THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 new_id:=afrilove_admin.provision_staff(p_email,p_name,p_role,p_hash);
 INSERT INTO public.admin_audit_log(admin_id,action,target_type,target_id,meta) VALUES(auth.uid(),'admin.create','admin',new_id::text,jsonb_build_object('role',p_role));
 RETURN new_id;
END $$;
CREATE OR REPLACE FUNCTION public.admin_grant_role(p_email text,p_role public.admin_role,p_display_name text DEFAULT NULL) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN RAISE EXCEPTION 'Create a staff account instead' USING ERRCODE='42501'; END $$;
CREATE OR REPLACE FUNCTION public.admin_list_admins() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF public.admin_role_level()<4 THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('user_id',s.id,'email',s.email,'role',a.role,'display_name',a.display_name,'is_active',a.is_active,'created_at',s.created_at,'last_sign_in_at',s.last_sign_in_at,'must_change_password',c.must_change_password,'revoked',s.revoked_at IS NOT NULL) ORDER BY s.created_at),'[]'::jsonb) FROM afrilove_admin.staff s JOIN public.admin_users a ON a.user_id=s.id JOIN afrilove_admin.staff_credentials c ON c.staff_id=s.id);
END $$;
CREATE OR REPLACE FUNCTION public.admin_set_admin_active(p_user_id uuid,p_active boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF public.admin_role_level()<4 OR p_user_id=auth.uid() OR p_active IS NULL OR NOT EXISTS(SELECT 1 FROM afrilove_admin.staff WHERE id=p_user_id AND revoked_at IS NULL) THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 UPDATE public.admin_users SET is_active=p_active WHERE user_id=p_user_id;
 DELETE FROM afrilove_admin.sessions WHERE user_id=p_user_id;
 INSERT INTO public.admin_audit_log(admin_id,action,target_type,target_id,meta) VALUES(auth.uid(),CASE WHEN p_active THEN 'admin.enable' ELSE 'admin.disable' END,'admin',p_user_id::text,'{}'::jsonb);
END $$;
CREATE OR REPLACE FUNCTION public.admin_revoke_role(p_user_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF public.admin_role_level()<4 OR p_user_id=auth.uid() OR NOT EXISTS(SELECT 1 FROM afrilove_admin.staff WHERE id=p_user_id AND revoked_at IS NULL) THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 UPDATE afrilove_admin.staff SET revoked_at=now() WHERE id=p_user_id;
 UPDATE public.admin_users SET is_active=false WHERE user_id=p_user_id;
 DELETE FROM afrilove_admin.sessions WHERE user_id=p_user_id;
 INSERT INTO public.admin_audit_log(admin_id,action,target_type,target_id,meta) VALUES(auth.uid(),'admin.revoke','admin',p_user_id::text,'{}'::jsonb);
END $$;
CREATE OR REPLACE FUNCTION afrilove_admin.audit_session(p_id uuid,p_action text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF p_action NOT IN ('login','logout') OR afrilove_admin.identity(p_id) IS NULL THEN RETURN; END IF;
 IF p_action='login' THEN UPDATE afrilove_admin.staff SET last_sign_in_at=now() WHERE id=p_id; END IF;
 INSERT INTO public.admin_audit_log(admin_id,action,target_type,target_id,meta) VALUES(p_id,'admin.'||p_action,'admin',p_id::text,'{}'::jsonb);
END $$;
-- Authenticate against the current hash under lock; a concurrent password reset cannot leave a stale session.
CREATE OR REPLACE FUNCTION afrilove_admin.open_session(p_id uuid,p_hash text,p_token_hash text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_admin jsonb;
BEGIN
 PERFORM 1 FROM afrilove_admin.staff_credentials WHERE staff_id=p_id AND password=p_hash FOR UPDATE;
 IF NOT FOUND THEN RETURN NULL; END IF;
 v_admin:=afrilove_admin.identity(p_id);
 IF v_admin IS NULL THEN RETURN NULL; END IF;
 INSERT INTO afrilove_admin.sessions(token_hash,user_id,expires_at) VALUES(p_token_hash,p_id,now()+interval '12 hours');
 PERFORM afrilove_admin.audit_session(p_id,'login');
 RETURN v_admin;
END $$;
REVOKE ALL ON FUNCTION afrilove_admin.open_session(uuid,text,text) FROM PUBLIC,afrilove_v2_api;
GRANT EXECUTE ON FUNCTION afrilove_admin.open_session(uuid,text,text) TO afrilove_admin_api;
-- Password change is bound to the authenticated session and expected old hash (race-safe).
CREATE OR REPLACE FUNCTION afrilove_admin.change_password(p_token_hash text,p_old_hash text,p_new_hash text) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v_id uuid;
BEGIN
 SELECT user_id INTO v_id FROM afrilove_admin.sessions WHERE token_hash=p_token_hash AND expires_at>now();
 IF v_id IS NULL OR afrilove_admin.identity(v_id) IS NULL THEN RETURN false; END IF;
 UPDATE afrilove_admin.staff_credentials SET password=p_new_hash,must_change_password=false,updated_at=now() WHERE staff_id=v_id AND password=p_old_hash;
 IF NOT FOUND THEN RETURN false; END IF;
 DELETE FROM afrilove_admin.sessions WHERE user_id=v_id;
 INSERT INTO public.admin_audit_log(admin_id,action,target_type,target_id,meta) VALUES(v_id,'admin.password_change','admin',v_id::text,'{}'::jsonb);
 RETURN true;
END $$;
CREATE OR REPLACE FUNCTION afrilove_admin.reset_staff_password(p_id uuid,p_hash text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF public.admin_role_level()<4 OR p_id=auth.uid() OR NOT EXISTS(SELECT 1 FROM afrilove_admin.staff WHERE id=p_id AND revoked_at IS NULL) THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 UPDATE afrilove_admin.staff_credentials SET password=p_hash,must_change_password=true,updated_at=now() WHERE staff_id=p_id;
 DELETE FROM afrilove_admin.sessions WHERE user_id=p_id;
 INSERT INTO public.admin_audit_log(admin_id,action,target_type,target_id,meta) VALUES(auth.uid(),'admin.password_reset','admin',p_id::text,'{}'::jsonb);
END $$;
CREATE OR REPLACE FUNCTION public.admin_audit_list(p_query text DEFAULT NULL,p_target_type text DEFAULT NULL,p_limit integer DEFAULT 40,p_offset integer DEFAULT 0) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE result jsonb;
BEGIN
 IF public.admin_role_level()<3 THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 WITH base AS (
 SELECT a.*,au.display_name AS admin_name,coalesce(s.email,u.email) AS admin_email
 FROM public.admin_audit_log a LEFT JOIN public.admin_users au ON au.user_id=a.admin_id LEFT JOIN afrilove_admin.staff s ON s.id=a.admin_id LEFT JOIN auth.users u ON u.id=a.admin_id
 WHERE (coalesce(p_target_type,'')='' OR a.target_type=p_target_type) AND (coalesce(p_query,'')='' OR a.action ILIKE '%'||p_query||'%' OR au.display_name ILIKE '%'||p_query||'%')
 )
 SELECT jsonb_build_object('total',(SELECT count(*) FROM base),'items',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',b.id,'action',b.action,'target_type',b.target_type,'target_id',b.target_id,'meta',b.meta,'created_at',b.created_at,'admin_name',b.admin_name,'admin_email',b.admin_email) ORDER BY b.created_at DESC),'[]'::jsonb) FROM (SELECT * FROM base ORDER BY created_at DESC LIMIT least(greatest(coalesce(p_limit,40),1),100) OFFSET greatest(coalesce(p_offset,0),0)) b)) INTO result;
 RETURN result;
END $$;
CREATE OR REPLACE FUNCTION public.admin_login_logs(p_limit integer DEFAULT 40) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF public.admin_role_level()<3 THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('action',replace(t.action,'admin.',''),'actor',t.email,'ip',NULL,'created_at',t.created_at) ORDER BY t.created_at DESC),'[]'::jsonb) FROM (SELECT a.action,s.email,a.created_at FROM public.admin_audit_log a JOIN afrilove_admin.staff s ON s.id=a.admin_id WHERE a.action IN ('admin.login','admin.logout','admin.password_change','admin.password_reset') ORDER BY a.created_at DESC LIMIT least(greatest(coalesce(p_limit,40),1),100)) t);
END $$;
REVOKE ALL ON FUNCTION afrilove_admin.create_staff(text,text,public.admin_role,text),afrilove_admin.change_password(text,text,text),afrilove_admin.reset_staff_password(uuid,text) FROM PUBLIC,afrilove_v2_api;
GRANT EXECUTE ON FUNCTION afrilove_admin.create_staff(text,text,public.admin_role,text),afrilove_admin.change_password(text,text,text),afrilove_admin.reset_staff_password(uuid,text) TO afrilove_admin_api;
-- Historical client-linked roles remain for audit only. No client receives staff access.
UPDATE public.admin_users SET is_active=false WHERE is_active AND NOT EXISTS(SELECT 1 FROM afrilove_admin.staff s WHERE s.id=user_id);
