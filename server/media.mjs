import {S3Client,GetObjectCommand} from '@aws-sdk/client-s3';
import {get} from '@vercel/blob';
let client;
export async function readObject(path) {
 if(path.startsWith('neon:')){
  const {NEON_S3_ENDPOINT:endpoint,NEON_S3_REGION:region,NEON_S3_ACCESS_KEY_ID:accessKeyId,NEON_S3_SECRET_ACCESS_KEY:secretAccessKey,NEON_S3_BUCKET:Bucket}=process.env;
  if(!endpoint||!region||!accessKeyId||!secretAccessKey||!Bucket) throw Object.assign(new Error('Stockage privé non configuré.'),{status:503});
  client??=new S3Client({endpoint,region,forcePathStyle:true,credentials:{accessKeyId,secretAccessKey},requestChecksumCalculation:'WHEN_REQUIRED',responseChecksumValidation:'WHEN_REQUIRED'});
  const r=await client.send(new GetObjectCommand({Bucket,Key:path.slice(5)}));return r.Body?.transformToWebStream();
 }
 if(!process.env.BLOB_READ_WRITE_TOKEN) throw Object.assign(new Error('Stockage historique non configuré.'),{status:503});
 const r=await get(path,{access:'private',useCache:false});return r?.stream;
}
