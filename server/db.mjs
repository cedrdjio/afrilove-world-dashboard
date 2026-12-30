import pg from 'pg';
let pool;
export function db(){if(!process.env.DATABASE_URL) throw Object.assign(new Error('Base non configurée.'),{status:503});return pool??=new pg.Pool({connectionString:process.env.DATABASE_URL,max:5,connectionTimeoutMillis:5000,idleTimeoutMillis:10000,statement_timeout:10000});}
export async function tx(fn){const q=await db().connect();try{await q.query('BEGIN');const result=await fn(q);await q.query('COMMIT');return result;}catch(e){await q.query('ROLLBACK');throw e;}finally{q.release();}}
