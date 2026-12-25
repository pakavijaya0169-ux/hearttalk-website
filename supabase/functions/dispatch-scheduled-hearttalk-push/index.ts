// Scheduled HeartTalk push dispatcher. Configure an external/Supabase Cron trigger to POST every minute.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
const json=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{"Content-Type":"application/json","Cache-Control":"no-store"}});
function constantTimeEqual(a:string,b:string){
 if(!a||a.length!==b.length)return false;
 let mismatch=0;
 for(let i=0;i<a.length;i++)mismatch|=a.charCodeAt(i)^b.charCodeAt(i);
 return mismatch===0;
}
Deno.serve(async(req)=>{
 if(req.method!=="POST")return json({error:"POST required"},405);
 const secret=Deno.env.get("SCHEDULED_PUSH_SECRET")||"";
 const auth=req.headers.get("Authorization")||"";
 if(!secret||!constantTimeEqual(auth,"Bearer "+secret))return json({error:"Unauthorized"},401);
 const url=Deno.env.get("SUPABASE_URL")!,service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
 const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
 const now=new Date().toISOString();
 const {data:due,error}=await admin.from("hearttalk_push_campaigns").select("id")
  .eq("status","scheduled").lte("scheduled_at",now).order("scheduled_at",{ascending:true}).limit(25);
 if(error)return json({error:"Could not load due campaigns"},500);
 const results=[];
 for(const campaign of (due||[])){
  try{
   const response=await fetch(url+"/functions/v1/send-hearttalk-push",{method:"POST",headers:{"Authorization":"Bearer "+secret,"Content-Type":"application/json"},body:JSON.stringify({campaign_id:campaign.id})});
   const payload=await response.json().catch(()=>({}));
   results.push({campaign_id:campaign.id,status:response.status,ok:response.ok,result:payload});
  }catch(e){results.push({campaign_id:campaign.id,ok:false,error:String(e)});}
 }
 return json({checked:(due||[]).length,results});
});