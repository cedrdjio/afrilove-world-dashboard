import {db} from './db.mjs';
let busy=false;
async function run(){if(busy)return;busy=true;try{await db().query('SELECT afrilove_admin.dispatch_due()')}catch(e){console.error('Dispatch failed',e.code??e.name)}finally{busy=false}}
await run();setInterval(run,60_000);
