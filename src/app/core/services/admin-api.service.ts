import { Injectable } from '@angular/core';
import type { Database } from '../../models/database.types';
type Functions=Database['public']['Functions'];
type Result<T>={data:T|null;error:{message:string;status:number}|null};
@Injectable({providedIn:'root'})
export class AdminApiService {
 readonly client=this;
 onUnauthorized?:()=>void;
 async request<T>(path:string,body?:unknown,sessionCheck=false):Promise<Result<T>>{
  try{
   const response=await fetch('/api/'+path,{method:body===undefined?'GET':'POST',credentials:'same-origin',headers:body===undefined?{}:{'Content-Type':'application/json'},body:body===undefined?undefined:JSON.stringify(body),cache:'no-store',signal:AbortSignal.timeout(20000)});
   const json=await response.json();
   if(!response.ok){if(response.status===401&&!sessionCheck)this.onUnauthorized?.();return {data:null,error:{message:json.error?.message??'Action impossible.',status:response.status}}}
   return {data:json.data===undefined?json:json.data,error:null}
  }catch{return {data:null,error:{message:'Impossible de joindre le serveur. Réessayez.',status:0}}}
 }
 rpc<K extends keyof Functions>(name:K,args?:Functions[K]['Args']):Promise<Result<Functions[K]['Returns']>>{return this.request('rpc/'+name,args??{})}
 plans(){return this.request<Database['public']['Tables']['premium_plans']['Row'][]>('plans')}
 resetPassword(email:string){return this.request<null>('reset-member-password',{email})}
}
