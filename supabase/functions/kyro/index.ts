// Deploy: supabase functions deploy kyro --no-verify-jwt   (auth is done in code: Telegram initData / Supabase JWT + admin_roles row / postback secret)
// Secrets: BOT_TOKEN, APP_JWT_SECRET, APP_ORIGIN, ADMIN_ORIGIN, AD_POSTBACK_SECRET. SUPABASE_URL + SUPABASE_SERVICE_ROLE_KEY are injected.
import{createClient}from"https://esm.sh/@supabase/supabase-js@2.45.4";
import{create,getNumericDate}from"https://deno.land/x/djwt@v3.0.2/mod.ts";
const g=(k:string)=>(Deno.env.get(k)||"").trim();
const sb=createClient(g("SUPABASE_URL"),g("SB_SECRET_KEY")||g("SUPABASE_SERVICE_ROLE_KEY")); // server-side only. SB_SECRET_KEY (optional) = new sb_secret_… key, use it if legacy keys are disabled
const DEBUG=g("ADMIN_DEBUG")==="1"; // temporary: adds a "detail" field to error replies. Leave unset in production
const enc=new TextEncoder();
const norm=(o:string)=>o.trim().replace(/\/+$/,"").toLowerCase();
const ORIGINS=`${g("APP_ORIGIN")},${g("ADMIN_ORIGIN")}`.split(",").map(norm).filter(Boolean);
const NETS=["adsgram","monetag","richads"],UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const CODES=new Set(["E_AUTH","E_STATE","E_ENERGY","E_BALANCE","E_COOLDOWN","E_CAP","E_LIMIT","E_VERIFY","E_JOIN","E_LINK","E_AD","E_BANNED","E_ROLE","E_GENERIC"]);
const fail=(c:string,detail?:string)=>{const e:any=new Error(CODES.has(c)?c:"E_GENERIC");e.detail=detail;return e}; // only whitelisted codes ever reach clients
const hmk=(k:Uint8Array)=>crypto.subtle.importKey("raw",k,{name:"HMAC",hash:"SHA-256"},false,["sign"]);
const hm=async(k:Uint8Array,m:string)=>new Uint8Array(await crypto.subtle.sign("HMAC",await hmk(k),enc.encode(m)));
const hex=(b:Uint8Array)=>[...b].map(x=>x.toString(16).padStart(2,"0")).join("");
const eq=(a:string,b:string)=>{const x=enc.encode(a),y=enc.encode(b);let d=x.length^y.length;for(let i=0;i<Math.max(x.length,y.length);i++)d|=(x[i]||0)^(y[i]||0);return d===0};
async function tgUser(init:string){
 const p=new URLSearchParams(init||""),h=p.get("hash")||"";p.delete("hash");
 const dcs=[...p].map(([k,v])=>`${k}=${v}`).sort().join("\n");
 const calc=hex(await hm(await hm(enc.encode("WebAppData"),g("BOT_TOKEN")),dcs));
 if(!h||!eq(calc,h)||Date.now()/1000-+(p.get("auth_date")||0)>86400)throw fail("E_AUTH");
 let u:any={};try{u=JSON.parse(p.get("user")||"{}")}catch{}return{u,start:p.get("start_param")||""};
}
const rpc=async(n:string,a:object)=>{const{data,error}=await sb.rpc(n,a);
 if(error){console.error(n,error.message);throw fail(/E_[A-Z]+/.exec(error.message)?.[0]||(/check constraint/.test(error.message)?"E_BALANCE":"E_GENERIC"),n+": "+error.message)}return data};
const chk=async(q:any)=>{const{error}=await q;if(error){console.error(error.message);throw fail(/url|chat_id/.test(error.message)?"E_LINK":"E_GENERIC",error.message)}};
const pick=(o:any,ks:string[])=>Object.fromEntries(ks.filter(k=>o&&k in o).map(k=>[k,o[k]]));
const bearer=(req:Request)=>/^bearer\s+(.+)$/i.exec(req.headers.get("authorization")||"")?.[1]?.trim()||"";

/* Telegram join check: @handle, https://t.me/handle, or numeric/private chat id (tasks.chat_id). Only ok:true + member/administrator/creator passes. */
const chatOf=(k:any)=>{const c=String(k.chat_id||"").trim();if(/^-?\d+$/.test(c)||/^@[A-Za-z0-9_]{4,32}$/.test(c))return c;
 const u=String(k.url||"").trim();if(/^@[A-Za-z0-9_]{4,32}$/.test(u))return u;const m=/^https:\/\/t\.me\/([A-Za-z][A-Za-z0-9_]{3,31})\/?$/.exec(u);return m?"@"+m[1]:null};
async function isMember(chat:string,uid:number){try{const d=await(await fetch(`https://api.telegram.org/bot${g("BOT_TOKEN")}/getChatMember?chat_id=${encodeURIComponent(chat)}&user_id=${uid}`)).json();
 return d?.ok===true&&["member","administrator","creator"].includes(d?.result?.status)}catch{return false}}

async function user(b:any){
 const{u,start}=await tgUser(b.initData);const id=+u.id;if(!id)throw fail("E_AUTH");
 if(b.a==="auth"){
  await rpc("rpc_register",{p_tg:id,p_first:String(u.first_name||"").slice(0,64),p_user:u.username?String(u.username).slice(0,64):null,p_ref:+(/^ref_(\d+)$/.exec(start)?.[1]||0)||null});
  const{data:ub}=await sb.from("users").select("is_banned,ban_reason").eq("tg_id",id).maybeSingle();
  if(ub?.is_banned)return{error:"E_BANNED",reason:ub.ban_reason}; // banned users never get a token
  const jwt=await create({alg:"HS256",typ:"JWT"},{role:"authenticated",aud:"authenticated",sub:String(id),tg_id:id,exp:getNumericDate(3600)},await hmk(enc.encode(g("APP_JWT_SECRET"))));
  return{jwt,tg_id:id};}
 if(b.a==="ad_start")return await rpc("rpc_ad_start",{p_tg:id,p_net:String(b.network)});
 const ref=String(b.ref||"");if(ref.length<8||ref.length>64)throw fail("E_GENERIC");
 const sess=UUID.test(String(b.session||""))?b.session:null;
 switch(b.a){
  case"claim":return await rpc("rpc_claim",{p_tg:id,p_ref:ref});
  case"restart":return await rpc("rpc_restart_step",{p_tg:id,p_ref:ref,p_sess:sess});
  case"refill":return await rpc("rpc_refill",{p_tg:id,p_ref:ref});
  case"withdraw":return await rpc("rpc_request_withdrawal",{p_tg:id,p_method:String(b.method),p_addr:String(b.address).slice(0,200),p_amt:+b.amount,p_ref:ref});
  case"task":{
   const{data:k}=await sb.from("tasks").select("type,verify,url,chat_id").eq("id",+b.task).maybeSingle();let v=false;
   if(k&&k.type!=="ad"&&k.verify==="api"){const c=chatOf(k);if(!c)throw fail("E_VERIFY");v=await isMember(c,id);if(!v)throw fail("E_JOIN");}
   return await rpc("rpc_complete_task",{p_tg:id,p_task:+b.task,p_ref:ref,p_verified:v,p_sess:k?.type==="ad"?sess:null});}
 }
 throw fail("E_GENERIC");
}
function cleanNets(o:any){const r:any={};
 for(const n of NETS){const c=o?.[n]||{};r[n]={on:!!c.on,reward:Math.max(0,+c.reward||0),cooldown:Math.max(0,Math.floor(+c.cooldown)||0),daily_cap:Math.max(1,Math.floor(+c.daily_cap)||1),mode:c.mode==="timed"?"timed":"s2s"};
  for(const k of["block_id","zone_id","pub_id","widget_id"])if(k in c){if(!/^[\w-]{0,40}$/.test(String(c[k])))throw fail("E_GENERIC");r[n][k]=String(c[k])}}
 r.monetag.format=o?.monetag?.format==="popup"?"popup":"rewarded_interstitial";return r}
async function admin(req:Request,b:any){
 const tok=bearer(req);if(!tok)throw fail("E_AUTH");
 const{data:{user:au},error:ue}=await sb.auth.getUser(tok);if(ue||!au)throw fail("E_AUTH",ue?.message); // missing / invalid / expired token
 const{data:role,error:re}=await sb.from("admin_roles").select("role").eq("user_id",au.id).maybeSingle();
 if(re){console.error("admin_roles",re.message);throw fail("E_GENERIC","admin_roles: "+re.message)}
 // Email+password session. Order: token (E_AUTH 401) -> admin_roles row (E_ROLE 403) -> not banned (E_BANNED 403). Distinct codes only AFTER the token itself is verified, so they reveal nothing to anonymous callers.
 if(!role){console.warn("admin denied: no admin_roles row for",au.id);throw fail("E_ROLE")}
 if((au as any).banned_until&&new Date((au as any).banned_until)>new Date()){console.warn("admin denied: auth user is banned",au.id);throw fail("E_BANNED")} // Auth-level ban (banned_until)
 const log=(action:string,detail:unknown)=>sb.from("admin_logs").insert({admin_id:au.id,action,detail});
 switch(b.a){
  case"adm_get":{
   const[s,m,t,w,u,l]=await Promise.all([sb.from("app_settings").select("*").single(),sb.from("withdraw_methods").select("*"),sb.from("tasks").select("*").order("id"),
    sb.from("withdrawals").select("*").order("id",{ascending:false}).limit(100),
    sb.from("users").select("tg_id,first_name,username,kyro_balance,usdt_balance,diamond_balance,is_banned,referrer_tg_id,created_at").order("kyro_balance",{ascending:false}).limit(100),
    sb.from("admin_logs").select("*").order("id",{ascending:false}).limit(50)]);
   const bad=[s,m,t,w,u,l].find(x=>x.error);if(bad){console.error("adm_get",bad.error!.message);throw fail("E_GENERIC","adm_get: "+bad.error!.message)} // never return silent nulls
   return{settings:s.data,methods:m.data,tasks:t.data,withdrawals:w.data,users:u.data,logs:l.data};}
  case"adm_settings":{const p:any=pick(b.patch,["req_ads","cycle_sec","kyro_rate","usdt_rate","energy_drain","refill_cur","refill_amt","dia_per_invite","theme","theme_colors","ads","ad_networks"]);
   if(p.theme_colors){const ks=["pr","or","bg","card","tx","btn"];if(!ks.every(k=>/^#[0-9a-f]{6}$/i.test(String(p.theme_colors[k]||""))))throw fail("E_GENERIC");p.theme_colors=Object.fromEntries(ks.map(k=>[k,p.theme_colors[k]]))}
   if(p.ads)p.ads={primary:NETS.includes(p.ads.primary)?p.ads.primary:"monetag",fallback:NETS.includes(p.ads.fallback)?p.ads.fallback:"adsgram"};
   if(p.ad_networks)p.ad_networks=cleanNets(p.ad_networks);
   await chk(sb.from("app_settings").update(p).eq("id",1));await log("settings",p);return{ok:true};} // Realtime pushes this to every open Mini App
  case"adm_task":{const r=pick(b.row,["id","type","name","net","url","chat_id","verify","views","rwd","amt","active"]);await chk(sb.from("tasks").upsert(r));await log("task_upsert",r);return{ok:true};}
  case"adm_task_del":await chk(sb.from("tasks").delete().eq("id",+b.id));await log("task_delete",{id:b.id});return{ok:true};
  case"adm_method":{const r=pick(b.row,["id","name","active","min","max","icon_url","color"]);await chk(sb.from("withdraw_methods").upsert(r));await log("method_upsert",r);return{ok:true};}
  case"adm_adjust":{const ref=String(b.ref||"");if(ref.length<8||ref.length>64)throw fail("E_GENERIC"); // idempotency key from the admin form
   return await rpc("rpc_admin_adjust",{p_tg:+b.tg_id,p_cur:String(b.currency),p_amt:+b.amount,p_reason:String(b.reason||"").slice(0,300),p_admin:au.id,p_ref:ref});}
  case"adm_ban":return await rpc("rpc_admin_ban",{p_tg:+b.tg_id,p_ban:!!b.ban,p_reason:String(b.reason||"").slice(0,300),p_admin:au.id});
  case"adm_users":{const q=String(b.q||"").replace(/[^\p{L}\p{N}_ @.-]/gu,"").trim().slice(0,40);
   let s=sb.from("users").select("tg_id,first_name,username,kyro_balance,usdt_balance,diamond_balance,is_banned,ban_reason,created_at").order("kyro_balance",{ascending:false}).limit(50);
   if(/^\d{1,15}$/.test(q))s=s.eq("tg_id",+q);else if(q)s=s.or(`first_name.ilike.%${q}%,username.ilike.%${q.replace(/^@/,"")}%`);
   const{data}=await s;return{users:data||[]};}
  case"adm_ad_stats":return{stats:await rpc("rpc_admin_ad_stats",{})};
  case"adm_ad_toggle":return await rpc("rpc_admin_toggle_net",{p_net:String(b.network),p_on:!!b.on,p_admin:au.id});
  case"adm_decide":return await rpc("rpc_admin_decide",{p_id:+b.id,p_status:String(b.status),p_note:b.note?String(b.note).slice(0,500):null,p_admin:au.id});
 }
 throw fail("E_GENERIC");
}
/* S2S ad postback: GET ?a=postback&net=..&token=<uuid> (or uid=<tg id>)&event=<unique id>&secret=.. ; secret check + (network,event) dedupe table */
async function postback(req:Request){const q=new URL(req.url).searchParams,sec=q.get("secret")||req.headers.get("x-postback-secret")||"";
 if(!g("AD_POSTBACK_SECRET")||!eq(sec,g("AD_POSTBACK_SECRET")))return new Response("forbidden",{status:403});
 const net=q.get("net")||"",ev=(q.get("event")||"").slice(0,100),tok=q.get("token")||"",uid=q.get("uid")||"";
 if(!NETS.includes(net)||!ev||!(UUID.test(tok)||/^\d{1,15}$/.test(uid)))return new Response("bad request",{status:400});
 try{return new Response(String(await rpc("rpc_ad_postback",{p_net:net,p_event:ev,p_token:UUID.test(tok)?tok:null,p_uid:/^\d{1,15}$/.test(uid)?+uid:null})),{status:200})}
 catch{return new Response("error",{status:500})}}
const ROUTES:Record<string,string>={"/admin/points/adjust":"adm_adjust","/admin/users/ban":"adm_ban","/admin/users":"adm_users","/admin/ads/stats":"adm_ad_stats","/admin/ads/toggle":"adm_ad_toggle"}; // REST-style aliases for the same actions
Deno.serve(async req=>{
 const url=new URL(req.url),path=url.pathname.replace(/^\/(functions\/v1\/)?kyro/,"").replace(/\/+$/,"");
 if(req.method==="GET"&&(url.searchParams.get("a")==="postback"||path==="/ads/postback"))return postback(req);
 const oh=req.headers.get("origin")||"",okO=!oh||ORIGINS.includes(norm(oh));
 const H={"Access-Control-Allow-Origin":oh&&okO?oh:"null","Access-Control-Allow-Headers":"authorization,apikey,content-type","Access-Control-Allow-Methods":"GET,POST,OPTIONS","Vary":"Origin","Content-Type":"application/json"};
 if(req.method==="OPTIONS")return new Response(null,{status:204,headers:{...H,"Access-Control-Max-Age":"86400"}}); // CORS preflight
 if(path==="/health")return new Response(JSON.stringify({ok:true,origin:oh,allowed:okO,hint:okO?"":"set APP_ORIGIN / ADMIN_ORIGIN to exactly this origin"}),{headers:{...H,"Access-Control-Allow-Origin":oh||"*"}}); // diagnostics: readable from any origin, leaks nothing
 const out=(d:object,s=200)=>new Response(JSON.stringify({...d,now:Date.now()}),{status:s,headers:H});
 if(!okO)return out({error:"E_AUTH"},403);
 try{const b:any=req.method==="GET"?{}:await req.json();const a=String(b?.a??ROUTES[path]??"");b.a=a;
  return out(a.startsWith("adm_")?await admin(req,b):await user(b));}
 catch(e){const m=String((e as Error)?.message);if(!CODES.has(m))console.error(e);const st:Record<string,number>={E_AUTH:401,E_ROLE:403,E_BANNED:403};const dt=DEBUG?String((e as any)?.detail??(CODES.has(m)?"":m)).slice(0,300):"";return out({error:CODES.has(m)?m:"E_GENERIC",...(dt?{detail:dt}:{})},st[m]||400);} // real HTTP status for auth failures
});
