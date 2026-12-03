const SUPABASE_URL=(process.env.SUPABASE_URL||"").replace(/\/+$/,"");
const SUPABASE_ANON_KEY=process.env.SUPABASE_ANON_KEY||process.env.SUPABASE_PUBLISHABLE_KEY||"";
const SUPABASE_SERVICE_ROLE_KEY=process.env.SUPABASE_SERVICE_ROLE_KEY||"";
const PAYSTACK_SECRET_KEY=process.env.PAYSTACK_SECRET_KEY||"";

function json(res,status,payload){res.setHeader("Content-Type","application/json; charset=utf-8");res.setHeader("Cache-Control","no-store");return res.status(status).json(payload);}
function bearer(req){const h=req.headers.authorization||"";return h.startsWith("Bearer ")?h.slice(7):"";}
async function requireUser(req){
 const token=bearer(req);
 if(!token)throw Object.assign(new Error("Sign in is required."),{status:401});
 if(!SUPABASE_URL||!SUPABASE_ANON_KEY)throw Object.assign(new Error("Supabase server configuration is missing."),{status:503});
 const response=await fetch(SUPABASE_URL+"/auth/v1/user",{headers:{apikey:SUPABASE_ANON_KEY,Authorization:"Bearer "+token}});
 const user=await response.json().catch(()=>null);
 if(!response.ok||!user?.id)throw Object.assign(new Error("Your session is invalid. Sign in again."),{status:401});
 return user;
}
async function supabaseRest(path,options={}){
 if(!SUPABASE_URL||!SUPABASE_SERVICE_ROLE_KEY)throw Object.assign(new Error("Supabase server environment variables are missing."),{status:503});
 const response=await fetch(SUPABASE_URL+"/rest/v1/"+path,{method:options.method||"GET",headers:{
  apikey:SUPABASE_SERVICE_ROLE_KEY,Authorization:"Bearer "+SUPABASE_SERVICE_ROLE_KEY,
  "Content-Type":"application/json",Accept:"application/json",Prefer:options.prefer||"return=representation"
 },body:options.body===undefined?undefined:JSON.stringify(options.body)});
 const body=await response.json().catch(()=>null);
 if(!response.ok)throw Object.assign(new Error(body?.message||body?.hint||"Database request failed."),{status:502});
 return body||[];
}
async function paystack(path,options={}){
 if(!PAYSTACK_SECRET_KEY)throw Object.assign(new Error("Paystack is not connected yet. Add PAYSTACK_SECRET_KEY to Vercel server environment variables."),{status:503});
 let response;
 try{
  response=await fetch("https://api.paystack.co"+path,{method:options.method||"POST",headers:{Authorization:"Bearer "+PAYSTACK_SECRET_KEY,"Content-Type":"application/json"},body:options.body===undefined?undefined:JSON.stringify(options.body)});
 }catch(networkError){
  throw Object.assign(new Error("Paystack response was interrupted. The transfer state is uncertain; leave it processing and reconcile by webhook before retrying."),{status:503,uncertain:true});
 }
 const body=await response.json().catch(()=>null);
 if(!response.ok||!body?.status)throw Object.assign(new Error(body?.message||"Paystack request failed."),{status:502,provider:body});
 return body;
}
module.exports={json,requireUser,supabaseRest,paystack,SUPABASE_URL,SUPABASE_ANON_KEY,SUPABASE_SERVICE_ROLE_KEY,PAYSTACK_SECRET_KEY};