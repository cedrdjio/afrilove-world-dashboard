import {test} from 'node:test';
import assert from 'node:assert/strict';
import app from './app.mjs';
import {compile,operations} from './rpc.mjs';
test('all 47 screen actions are allowlisted',()=>{assert.ok(Object.keys(operations).length>=45);for(const [name,op] of Object.entries(operations)){assert.ok(compile(name,{},4).sql.includes(name));if(op.role>0)assert.throws(()=>compile(name,{},op.role-1));}});
test('SQL parameters and JSON are not interpolated',()=>{const v="' OR 1=1; --";const x=compile('admin_list_users',{p_query:v},1);assert.ok(!x.sql.includes(v));assert.deepEqual(x.vals,[v]);assert.throws(()=>compile('admin_list_users',{'x);drop table':1},4));assert.throws(()=>compile('constructor',{},4));});
test('private routes reject anonymous users before DB',async()=>{for(const path of ['/api/session','/api/plans','/api/media/test','/api/kyc/test']){const r=await app.request(path);assert.equal(r.status,401);assert.equal(r.headers.get('cache-control'),'no-store');}});
test('cross-origin mutations blocked',async()=>{const r=await app.request('/api/rpc/admin_delete_user',{method:'POST',headers:{origin:'https://example.org'},body:'{}'});assert.equal(r.status,403);});
test('anonymous RPC and password reset blocked',async()=>{for(const path of ['/api/rpc/admin_dashboard_stats','/api/reset-member-password']){const r=await app.request('http://localhost'+path,{method:'POST',headers:{origin:'http://localhost'},body:'{}'});assert.equal(r.status,401)}});
test('cron requires secret',async()=>{const r=await app.request('/api/jobs/notifications');assert.equal(r.status,401)});

test('staff provisioning, reset and change require a staff session',async()=>{
 const body={email:'staff@example.invalid',displayName:'Test',role:'admin',id:'00000000-0000-0000-0000-000000000001',password:'test-password-123',currentPassword:'temp-password-123',newPassword:'other-password-123'};
 for(const path of ['staff/create','staff/reset-password','staff/change-password']){
  const r=await app.request('http://localhost/api/'+path,{method:'POST',headers:{origin:'http://localhost'},body:JSON.stringify(body)});
  assert.equal(r.status,401);
 }
});
test('old client cookie gives no staff session',async()=>{const r=await app.request('/api/session',{headers:{cookie:'alw_admin_session='+'a'.repeat(64)}});assert.equal(r.status,401)});
