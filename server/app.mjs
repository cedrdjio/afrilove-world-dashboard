import {Hono} from 'hono';
import {getCookie,setCookie,deleteCookie} from 'hono/cookie';
import {createHash,randomBytes} from 'node:crypto';
import {verifyPassword,hashPassword} from 'better-auth/crypto';
import {db,tx} from './db.mjs';
import {compile} from './rpc.mjs';
import {readObject} from './media.mjs';
const levels={viewer:0,support:1,moderator:2,admin:3,super_admin:4};
const cookie='alw_staff_session',hash=v=>createHash('sha256').update(v).digest('hex');
const fail=(status,message)=>Object.assign(new Error(message),{status});
const app=new Hono().basePath('/api');
const authCookie={httpOnly:true,secure:process.env.NODE_ENV==='production',sameSite:'Strict',path:'/'};
async function object(c){const len=Number(c.req.header('content-length')||0);if(len>100000)throw fail(413,'Requête trop volumineuse.');const raw=await c.req.text();if(raw.length>100000)throw fail(413,'Requête trop volumineuse.');let data;try{data=JSON.parse(raw)}catch{throw fail(400,'JSON invalide.')}if(!data||typeof data!=='object'||Array.isArray(data))throw fail(400,'Requête invalide.');return data}
async function signed(c,q,allowTemporary=false){const token=getCookie(c,cookie);if(!token||!/^[a-f0-9]{64}$/.test(token))throw fail(401,'Session expirée.');const row=(await q.query('SELECT afrilove_admin.identity(user_id) AS admin FROM afrilove_admin.sessions WHERE token_hash=$1 AND expires_at>now()',[hash(token)])).rows[0];if(!row?.admin)throw fail(401,'Session expirée.');if(row.admin.must_change_password&&!allowTemporary)throw fail(403,'Modifiez d’abord votre mot de passe temporaire.');await q.query("SELECT set_config('afrilove.staff_id',$1,true)",[row.admin.user_id]);return row.admin}
const signedTx=(c,fn,allowTemporary=false)=>{if(!/^[a-f0-9]{64}$/.test(getCookie(c,cookie)??''))throw fail(401,'Session expirée.');return tx(async q=>fn(q,await signed(c,q,allowTemporary)));};
app.use('*',async(c,next)=>{c.header('Cache-Control','no-store');c.header('X-Content-Type-Options','nosniff');if(!['GET','HEAD','OPTIONS'].includes(c.req.method)){const origin=c.req.header('origin');const allowed=process.env.ADMIN_ORIGIN??new URL(c.req.url).origin;if(origin!==allowed)throw fail(403,'Origine refusée.')}await next()});
app.get('/health',async c=>{const r=await db().query('SELECT current_setting(\'server_version_num\') AS version');return c.json({ok:true,postgres:r.rows[0].version,release:'dashboard-staff-v3',storageConfigured:!!process.env.NEON_S3_SECRET_ACCESS_KEY})});
app.post('/login',async c=>{
 const {email,password}=await object(c);if(typeof email!=='string'||typeof password!=='string'||email.length>254||password.length>256||password.length<6)throw fail(400,'Identifiants invalides.');
 const normalized=email.trim().toLowerCase();
 const key=hash('email:'+normalized);
 const ip=hash('ip:'+(c.req.header('x-real-ip')??c.req.header('x-forwarded-for')?.split(',')[0]??'local'));
 for(const k of [key,ip]){const r=await db().query("INSERT INTO afrilove_admin.attempts(key,count,window_start) VALUES($1,1,now()) ON CONFLICT(key) DO UPDATE SET count=CASE WHEN afrilove_admin.attempts.window_start<now()-interval '10 minutes' THEN 1 ELSE afrilove_admin.attempts.count+1 END,window_start=CASE WHEN afrilove_admin.attempts.window_start<now()-interval '10 minutes' THEN now() ELSE afrilove_admin.attempts.window_start END RETURNING count",[k]);if(r.rows[0].count>(k===key?8:40))throw fail(429,'Trop de tentatives. Réessayez dans dix minutes.')}
 const row=(await db().query('SELECT * FROM afrilove_admin.credential($1)',[normalized])).rows[0];
 if(!row?.password||!await verifyPassword({hash:row.password,password}).catch(()=>false))throw fail(401,'Identifiants de service invalides ou accès non autorisé. Contactez votre super administrateur.');
 const token=randomBytes(32).toString('hex');
 const admin=await tx(async q=>{const a=(await q.query('SELECT afrilove_admin.open_session($1,$2,$3) AS admin',[row.user_id,row.password,hash(token)])).rows[0].admin;if(!a)throw fail(401,'Accès refusé.');await q.query("DELETE FROM afrilove_admin.sessions WHERE expires_at<=now()");return a});
 setCookie(c,cookie,token,{...authCookie,maxAge:43200});return c.json({admin});
});
app.get('/session',async c=>c.json({admin:await signedTx(c,async(_q,a)=>a,true)}));
app.post('/logout',async c=>{const token=getCookie(c,cookie);if(token){await tx(async q=>{const r=await q.query('DELETE FROM afrilove_admin.sessions WHERE token_hash=$1 RETURNING user_id',[hash(token)]);if(r.rows[0])await q.query("SELECT afrilove_admin.audit_session($1,'logout')",[r.rows[0].user_id])});}deleteCookie(c,cookie,authCookie);return c.json({ok:true})});
const validPassword=p=>typeof p==='string'&&p.length>=12&&p.length<=128;
app.post('/staff/create',async c=>{
 const {email,displayName,role,password}=await object(c);
 if(typeof email!=='string'||email.length>254||!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email.trim())||typeof displayName!=='string'||displayName.length>120||!Object.hasOwn(levels,role)||!validPassword(password))throw fail(400,'E-mail, rôle ou mot de passe invalide (12 caractères minimum).');
 await signedTx(c,async(q,a)=>{if(levels[a.role]!==4)throw fail(403,'Accès refusé.');await q.query('SELECT afrilove_admin.create_staff($1,$2,$3::public.admin_role,$4)',[email.trim().toLowerCase(),displayName,role,await hashPassword(password)]);});return c.json({data:null});
});
app.post('/staff/reset-password',async c=>{
 const {id,password}=await object(c);if(typeof id!=='string'||!validPassword(password))throw fail(400,'Mot de passe temporaire invalide (12 caractères minimum).');
 await signedTx(c,async(q,a)=>{if(levels[a.role]!==4)throw fail(403,'Accès refusé.');await q.query('SELECT afrilove_admin.reset_staff_password($1::uuid,$2)',[id,await hashPassword(password)]);});return c.json({data:null});
});
app.post('/staff/change-password',async c=>{
 const {currentPassword,newPassword}=await object(c);
 if(typeof currentPassword!=='string'||currentPassword.length>256||!validPassword(newPassword)||currentPassword===newPassword)throw fail(400,'Choisissez un nouveau mot de passe distinct, de 12 caractères minimum.');
 await signedTx(c,async(q,a)=>{
  const row=(await q.query('SELECT * FROM afrilove_admin.credential($1)',[a.email])).rows[0];
  if(!row||row.user_id!==a.user_id||!await verifyPassword({hash:row.password,password:currentPassword}).catch(()=>false))throw fail(400,'Mot de passe actuel incorrect.');
  const r=await q.query('SELECT afrilove_admin.change_password($1,$2,$3) AS ok',[hash(getCookie(c,cookie)),row.password,await hashPassword(newPassword)]);
  if(!r.rows[0]?.ok)throw fail(409,'Mot de passe déjà modifié. Reconnectez-vous.');
 },true);deleteCookie(c,cookie,authCookie);return c.json({data:null});
});
app.post('/rpc/:name',async c=>{
 const args=await object(c),name=c.req.param('name');
 const data=await signedTx(c,async(q,a)=>{
  const op=compile(name,args,levels[a.role]??-1);
  if(name==='admin_cancel_subscription'&&args.p_refund===true)throw fail(409,'Le remboursement doit être confirmé par le prestataire de paiement.');
  if(name==='admin_send_notification'&&args.p_scheduled_for&&Date.parse(args.p_scheduled_for)>Date.now()&&!process.env.CRON_SECRET)throw fail(409,'Ordonnanceur non configuré. Utilisez un envoi immédiat.');
  if(name==='admin_delete_user'){await q.query('SELECT afrilove_admin.delete_member($1::uuid)',[args.p_user_id]);return null;}
  if(name==='admin_verify_email'){await q.query('SELECT afrilove_admin.verify_email($1::uuid)',[args.p_user_id]);return null;}
  const metric={admin_dashboard_stats:'dashboard',admin_dashboard_charts:'charts',admin_analytics:'analytics',admin_premium_stats:'premium'}[name];
  if(metric)return (await q.query('SELECT afrilove_admin.financial_stats($1,$2) AS data',[metric,args.p_days??30])).rows[0].data;
  const r=await q.query(op.sql,op.vals);return op.set?r.rows:r.rows[0]?.data??null;
 });return c.json({data});
});
app.get('/jobs/notifications',async c=>{const secret=process.env.CRON_SECRET; if(!secret||c.req.header('authorization')!=='Bearer '+secret)throw fail(401,'Accès refusé.');const r=await db().query('SELECT afrilove_admin.dispatch_due() AS count');return c.json({sent:r.rows[0].count});});
app.get('/plans',async c=>c.json({data:await signedTx(c,async(q,a)=>{if(levels[a.role]<3)throw fail(403,'Accès refusé.');return (await q.query('SELECT afrilove_admin.plans() AS data')).rows[0].data})}));
app.post('/reset-member-password',async c=>{const {email}=await object(c);await signedTx(c,async(_q,a)=>{if(levels[a.role]<3)throw fail(403,'Accès refusé.')});if(typeof email!=='string'||email.length>254)throw fail(400,'Adresse invalide.');const base=process.env.MOBILE_ORIGIN??'https://app.afriloveworld.com';const r=await fetch(base+'/api/auth/request-password-reset',{method:'POST',headers:{'content-type':'application/json',origin:base},body:JSON.stringify({email,redirectTo:base+'/reset-password'}),signal:AbortSignal.timeout(15000)});if(!r.ok)throw fail(502,'Service de récupération indisponible.');return c.json({data:null})});
async function media(c,kyc){const ref=c.req.param('ref');const m=await signedTx(c,async(q,a)=>{if(levels[a.role]<(kyc?2:1))throw fail(403,'Accès refusé.');return (await q.query('SELECT * FROM afrilove_admin.media($1,$2)',[ref,kyc])).rows[0]});if(!m)throw fail(404,'Image indisponible.');const stream=await readObject(m.blob_path);if(!stream)throw fail(404,'Image indisponible.');return new Response(stream,{headers:{'Content-Type':/^image\/(jpeg|png|webp|gif)$/.test(m.mime)?m.mime:'application/octet-stream','Cache-Control':'private, no-store','X-Content-Type-Options':'nosniff','Content-Security-Policy':"default-src 'none'"}})}
app.get('/media/:ref',c=>media(c,false));app.get('/kyc/:ref',c=>media(c,true));
app.onError((e,c)=>{const status=e.status??(e.code==='42501'?403:e.code==='P0002'?404:e.code?.startsWith('22')||e.code?.startsWith('23')?400:500);if(status>=500)console.error('Admin API error',e.code??e.name);return c.json({error:{message:status>=500?'Service momentanément indisponible.':e.status?e.message:'Action refusée ou données invalides.'}},status)});
app.notFound(c=>c.json({error:{message:'Route inconnue.'}},404));
export default app;
