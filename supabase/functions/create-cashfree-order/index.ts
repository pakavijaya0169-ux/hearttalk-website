// HeartTalk: create or resume one idempotent Cashfree order for a recharge intent.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const cors = {"Access-Control-Allow-Origin":"*","Access-Control-Allow-Headers":"authorization, apikey, x-client-info, content-type","Access-Control-Allow-Methods":"POST, OPTIONS"};
const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json","Cache-Control":"no-store"}});
const UUID_RE=/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

Deno.serve(async(req)=>{
  if(req.method==="OPTIONS") return new Response("ok",{headers:cors});
  if(req.method!=="POST") return reply({error:"Method not allowed"},405);

  try {
    const jwt=(req.headers.get("Authorization")||"").replace(/^Bearer\s+/i,"");
    const url=Deno.env.get("SUPABASE_URL");
    const anon=Deno.env.get("SUPABASE_ANON_KEY");
    const service=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
    const clientId=Deno.env.get("CASHFREE_CLIENT_ID");
    const clientSecret=Deno.env.get("CASHFREE_CLIENT_SECRET");
    const env=(Deno.env.get("CASHFREE_ENV")||"sandbox").toLowerCase();

    if(!jwt) return reply({error:"Please sign in first."},401);
    if(!url||!anon||!service||!clientId||!clientSecret) return reply({error:"Cashfree credentials are not configured in Supabase Edge Function Secrets."},503);
    if(env!=="sandbox" && env!=="production") return reply({error:"CASHFREE_ENV must be sandbox or production."},503);

    const authClient=createClient(url,anon,{auth:{persistSession:false,autoRefreshToken:false}});
    const {data:auth,error:authError}=await authClient.auth.getUser(jwt);
    if(authError||!auth.user) return reply({error:"Your session expired. Please sign in again."},401);

    const body=await req.json().catch(()=>({}));
    const packageCode=typeof body.package_code==="string"?body.package_code.trim():"";
    const requestId=typeof body.request_id==="string"?body.request_id.trim():"";
    const phone=String(body.customer_phone||"").replace(/\D/g,"");
    if(!UUID_RE.test(requestId)) return reply({error:"Invalid recharge request. Please retry from Wallet."},400);
    if(!/^[6-9]\d{9}$/.test(phone)) return reply({error:"Enter a valid 10-digit Indian mobile number."},400);

    const admin=createClient(url,service,{auth:{persistSession:false,autoRefreshToken:false}});
    const {data:pkg,error:pkgError}=await admin.from("coin_packages")
      .select("package_code,title,coins,amount_paise")
      .eq("package_code",packageCode).eq("active",true).maybeSingle();
    if(pkgError||!pkg) return reply({error:"This coin package is unavailable."},404);

    // A unique (user, request) key reserves the local order before contacting Cashfree.
    // Retries reuse both the provider order ID and provider idempotency key.
    let {data:order,error:lookupError}=await admin.from("payment_orders")
      .select("id,user_id,package_code,coins,amount_paise,currency,status,provider_order_id,provider_idempotency_key,payment_session_id")
      .eq("user_id",auth.user.id).eq("provider","cashfree").eq("client_request_id",requestId).maybeSingle();
    if(lookupError) return reply({error:"Could not load the existing recharge request."},500);

    if(order){
      if(order.package_code!==pkg.package_code||Number(order.amount_paise)!==Number(pkg.amount_paise)||Number(order.coins)!==Number(pkg.coins))
        return reply({error:"This recharge request belongs to a different package. Start a new recharge."},409);
      if(order.status==="paid") return reply({error:"This recharge request is already paid. Check your wallet balance."},409);
      if(order.status!=="created") return reply({error:"This recharge order is no longer payable. Start a new recharge."},409);
      if(order.payment_session_id) return reply({order_id:order.provider_order_id,payment_session_id:order.payment_session_id,amount_paise:order.amount_paise,coins:order.coins,environment:env});
    } else {
      const orderId="ht_"+crypto.randomUUID().replace(/-/g,"");
      const providerKey=crypto.randomUUID();
      const {data:created,error:insertError}=await admin.from("payment_orders").insert({
        user_id:auth.user.id,package_code:pkg.package_code,coins:pkg.coins,amount_paise:pkg.amount_paise,
        currency:"INR",provider:"cashfree",provider_order_id:orderId,status:"created",
        client_request_id:requestId,provider_idempotency_key:providerKey
      }).select("id,user_id,package_code,coins,amount_paise,currency,status,provider_order_id,provider_idempotency_key,payment_session_id").single();
      if(insertError){
        // Another concurrent request may have won the unique-key race. Reuse its reservation.
        const retry=await admin.from("payment_orders")
          .select("id,user_id,package_code,coins,amount_paise,currency,status,provider_order_id,provider_idempotency_key,payment_session_id")
          .eq("user_id",auth.user.id).eq("provider","cashfree").eq("client_request_id",requestId).maybeSingle();
        if(retry.error||!retry.data) {
          console.error("Cashfree order reservation failed",insertError);
          return reply({error:"Could not reserve the recharge order securely. Please retry."},500);
        }
        order=retry.data;
      } else {
        order=created;
      }
    }

    if(!order) return reply({error:"Could not reserve the recharge order securely. Please retry."},500);
    if(order.package_code!==pkg.package_code||Number(order.amount_paise)!==Number(pkg.amount_paise)||Number(order.coins)!==Number(pkg.coins))
      return reply({error:"This recharge request belongs to a different package. Start a new recharge."},409);
    if(order.status==="paid") return reply({error:"This recharge request is already paid. Check your wallet balance."},409);
    if(order.status!=="created") return reply({error:"This recharge order is no longer payable. Start a new recharge."},409);
    if(!order.provider_idempotency_key) return reply({error:"Recharge reservation is incomplete. Please contact support before paying."},500);
    const amount=(Number(order.amount_paise)/100).toFixed(2);
    const api=(env==="production"?"https://api.cashfree.com/pg":"https://sandbox.cashfree.com/pg")+"/orders";
    const payload={
      order_id:order.provider_order_id,
      order_amount:Number(amount),
      order_currency:"INR",
      customer_details:{
        customer_id:auth.user.id.replace(/-/g,"").slice(0,50),
        customer_phone:phone,
        ...(auth.user.email?{customer_email:auth.user.email}:{})
      },
      order_meta:{
        return_url:"https://pakavijaya0169-ux.github.io/hearttalk-website/?cashfree_return=1&order_id={order_id}",
        notify_url:url+"/functions/v1/cashfree-webhook"
      },
      order_note:"HeartTalk "+pkg.title+" coin package"
    };

    const response=await fetch(api,{
      method:"POST",
      headers:{
        "Content-Type":"application/json","Accept":"application/json","x-api-version":"2025-01-01",
        "x-client-id":clientId,"x-client-secret":clientSecret,
        "x-idempotency-key":String(order.provider_idempotency_key)
      },
      body:JSON.stringify(payload)
    });
    const result=await response.json().catch(()=>({}));
    if(!response.ok||!result.payment_session_id||result.order_id!==order.provider_order_id){
      // Keep the reservation and same provider idempotency key. A timeout may have
      // happened after Cashfree created the order; a retry must not create another one.
      console.error("Cashfree order create/resume failed",response.status,result);
      return reply({error:"Cashfree could not confirm the payment session. Retry this same recharge; do not start another payment."},502);
    }

    const {error:sessionSaveError}=await admin.from("payment_orders")
      .update({payment_session_id:String(result.payment_session_id)})
      .eq("id",order.id).eq("status","created");
    if(sessionSaveError){
      console.error("Cashfree session persistence failed",sessionSaveError);
      return reply({error:"Cashfree order is reserved. Retry this same recharge; do not pay through a different order."},500);
    }

    return reply({order_id:order.provider_order_id,payment_session_id:result.payment_session_id,
      amount_paise:order.amount_paise,coins:order.coins,environment:env});
  } catch(error) {
    console.error("create-cashfree-order:",error);
    return reply({error:"Unable to start Cashfree payment."},500);
  }
});
