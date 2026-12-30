import registry from './rpc.json' with {type:'json'};
export const operations=Object.freeze(registry);
export function compile(name, args, role) {
 const op=Object.hasOwn(operations,name)?operations[name]:null;
 if(!op || role<op.role) throw Object.assign(new Error('Accès refusé.'),{status:403});
 if(!args || typeof args!=='object' || Array.isArray(args)) throw Object.assign(new Error('Arguments invalides.'),{status:400});
 const vals=[],params=[];
 for(const [key,value] of Object.entries(args)){
  if(!Object.hasOwn(op.args,key)) throw Object.assign(new Error('Argument inconnu.'),{status:400});
  const type=op.args[key];
  if(type==='jsonb') vals.push(JSON.stringify(value)); else vals.push(value);
  params.push(key+' => $'+vals.length+'::'+type);
 }
 const call='public.'+name+'('+params.join(',')+')';
 return {sql:op.set?'SELECT * FROM '+call:'SELECT '+call+' AS data',vals,set:op.set};
}
