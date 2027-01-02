// HeartTalk scheduled push dispatcher.
// Called by Supabase pg_cron/pg_net once per minute with the project's public anon JWT.
// It only processes campaigns whose stored status is "scheduled" and whose schedule is due.
// The service-role key stays inside Edge Function environment variables and is only used
// for the internal call to the authenticated push sender.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const json=(body:unknown,status=200)=>new Response(JSON.stringify(body),{
  status,headers:{"Content-Type":"application/json","Cache-Control":"no-store"}
});
function constantTimeEqual(a:string,b:string){
  if(!a||a.length!==b.length)return false;
  let mismatch=0;
  for(let i=0;i<a.length;i++)mismatch|=a.charCodeAt(i)^b.charCodeAt(i);
  return mismatch===0;
}

Deno.serve(async(req)=>{
  if(req.method!=="POST")return json({error:"POST required"},405);

  // This is the project's PUBLIC legacy anon JWT (also distributed with the client),
  // not a secret or service-role credential. The gateway independently verifies the JWT.
  const schedulerAnonJwt="eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImRvZ25vam15bWhsYWV3cmpxc3d6Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTM3Nzg0OTksImV4cCI6MjEwOTM1NDQ5OX0.wTwXDQyOECtOf0S31OMOltx14cbqmsBUNht_TK_7QY0";
  const apikey=req.headers.get("apikey")||"";
  const authorization=req.headers.get("Authorization")||"";
  const bearer=authorization.startsWith("Bearer ")?authorization.slice(7):"";
  // Keep the existing cron path working, and allow the private shared secret path
  // once SCHEDULED_PUSH_SECRET is configured in Edge Function secrets and Vault.
  const schedulerSecret=Deno.env.get("SCHEDULED_PUSH_SECRET")||"";
  const hasLegacyJwt=constantTimeEqual(apikey,schedulerAnonJwt)&&constantTimeEqual(bearer,schedulerAnonJwt);
  const hasSharedSecret=!!schedulerSecret&&constantTimeEqual(bearer,schedulerSecret)&&(!apikey||constantTimeEqual(apikey,schedulerSecret));
  if(!hasLegacyJwt&&!hasSharedSecret){
    return json({error:"Scheduler request is not authorized"},401);
  }

  const url=Deno.env.get("SUPABASE_URL")||"";
  const service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")||"";
  if(!url||!service)return json({error:"Server configuration missing"},503);
  const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
  const senderUrl=url+"/functions/v1/send-hearttalk-push";
  const now=new Date().toISOString();
  const {data:campaigns,error}=await admin.from("hearttalk_push_campaigns")
    .select("id").eq("status","scheduled").lte("scheduled_at",now)
    .order("scheduled_at",{ascending:true}).limit(50);
  if(error)return json({error:"Could not load due campaigns"},500);

  let attempted=0,succeeded=0,failed=0;
  const results=[];
  for(const campaign of campaigns||[]){
    attempted++;
    try{
      const response=await fetch(senderUrl,{
        method:"POST",
        headers:{
          // New Supabase secret keys must be sent in apikey only.
          // Do not also send the legacy anon JWT or a Bearer secret header.
          "apikey":service,
          "Content-Type":"application/json"
        },
        body:JSON.stringify({campaign_id:campaign.id})
      });
      const result=await response.json().catch(()=>({}));
      if(response.ok&&result.ok)succeeded++;else failed++;
      results.push({campaign_id:campaign.id,http_status:response.status,ok:response.ok,
        status:result.status||result.error||"unknown",delivered:result.delivered||0,failed:result.failed||0});
    }catch(error){
      failed++;
      results.push({campaign_id:campaign.id,ok:false,error:error instanceof Error?error.message:"Dispatch failed"});
    }
  }
  return json({ok:true,checked:(campaigns||[]).length,attempted,succeeded,failed,checked_at:now,results});
});
