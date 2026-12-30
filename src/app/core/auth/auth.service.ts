import { Injectable, computed, inject, signal } from '@angular/core';
import { Router } from '@angular/router';
import { QueryClient } from '@tanstack/angular-query-experimental';
import { ROLE_LABEL, type AdminRole, type AdminUser } from '../../models/admin.model';
import { AdminApiService } from '../services/admin-api.service';
type Admin=AdminUser&{email:string;must_change_password:boolean};
@Injectable({providedIn:'root'})
export class AuthService {
 private readonly api=inject(AdminApiService);
 private readonly router=inject(Router);
 private readonly queries=inject(QueryClient);
 private readonly state=signal<Admin|null>(null);
 readonly admin=this.state.asReadonly();
 readonly session=computed(()=>{const a=this.state();return a?{user:{id:a.user_id,email:a.email}}:null});
 readonly mustChangePassword=computed(()=>this.state()?.must_change_password===true);
 readonly isAuthenticated=computed(()=>this.state()!==null);
 readonly role=computed<AdminRole|null>(()=>this.state()?.role??null);
 readonly roleLabel=computed(()=>this.role()?ROLE_LABEL[this.role()!]:'');
 readonly email=computed(()=>this.state()?.email??'');
 readonly displayName=computed(()=>this.state()?.display_name||this.email().split('@')[0]||'Admin');
 readonly initials=computed(()=>this.displayName().split(/[\s._-]+/).filter(Boolean).slice(0,2).map(v=>v[0].toUpperCase()).join(''));
 private locked=false;
 private readLock(){try{return localStorage.getItem('alw-admin-device-lock')==='1';}catch{return false;}}
 private writeLock(locked:boolean){try{if(locked)localStorage.setItem('alw-admin-device-lock','1');else localStorage.removeItem('alw-admin-device-lock');}catch{/* session memory remains locked */}}
 async init(){
  this.api.onUnauthorized=()=>{if(this.state())void this.clear()};
  if(this.readLock()){this.locked=true;void this.api.request('logout',{},true);return;}
  const r=await this.api.request<{admin:Admin}>('session',undefined,true);
  if(r.data?.admin&&!this.locked)this.state.set(r.data.admin);
 }
 async signIn(email:string,password:string){
  const r=await this.api.request<{admin:Admin}>('login',{email,password},true);
  if(r.error||!r.data?.admin)throw new Error(r.error?.message??'Accès refusé.');
  this.queries.clear();this.locked=false;this.writeLock(false);this.state.set(r.data.admin);return r.data.admin;
 }
 async changePassword(currentPassword:string,newPassword:string){
  const r=await this.api.request('staff/change-password',{currentPassword,newPassword},true);
  if(r.error)throw new Error(r.error.message);
  this.locked=true;this.writeLock(true);await this.clear();
 }
 async signOut(){
  this.locked=true;this.writeLock(true);
  await this.clear();
  const r=await this.api.request('logout',{},true);
  if(r.error){const retry=()=>{if(this.locked)void this.api.request('logout',{},true);};window.addEventListener('online',retry,{once:true});}
 }
 private async clear(){this.state.set(null);await this.queries.cancelQueries();this.queries.clear();await this.router.navigateByUrl('/login',{replaceUrl:true});}
}
