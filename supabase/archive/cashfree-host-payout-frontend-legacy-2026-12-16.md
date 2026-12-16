# Archived legacy Cashfree Host payout frontend handlers

These snippets are preserved for reference only. They are disabled in the active frontend and must not be restored or deployed. Host withdrawals use Manual UPI QR only.

## Main app handlers
```js
function toggleCashfreeHostPayoutMethod(){
 const method=document.getElementById("cashfreeHostPayoutMethod")?.value||"upi";
 const upi=document.getElementById("cashfreeHostUpiFields"),bank=document.getElementById("cashfreeHostBankFields");
 if(upi)upi.style.display=method==="upi"?"block":"none";
 if(bank)bank.style.display=method==="bank"?"block":"none";
}
async function requestCashfreeHostPayout(){
 const amount=Number(document.getElementById("cashfreeHostPayoutAmount")?.value||0);
 const method=document.getElementById("cashfreeHostPayoutMethod")?.value||"upi";
 const upi=document.getElementById("cashfreeHostUpi")?.value.trim()||"";
 const holder=document.getElementById("cashfreeHostHolder")?.value.trim()||"";
 const account=document.getElementById("cashfreeHostBankAccount")?.value.trim()||"";
 const ifsc=document.getElementById("cashfreeHostBankIfsc")?.value.trim().toUpperCase()||"";
 const status=document.getElementById("cashfreeHostPayoutStatus");
 const button=document.getElementById("cashfreeHostPayoutRequestBtn");
 if(!currentUser){notify("Please log in first.");return}
 if(!Number.isInteger(amount)||amount<500){notify("Minimum Cashfree withdrawal is ₹500.");return}
 if(!holder){notify("Enter account holder name.");return}
 if(method==="upi"&&!/^[a-z0-9._-]{2,256}@[a-z][a-z0-9]{1,20}$/i.test(upi)){notify("Enter a valid UPI ID.");return}
 if(method==="bank"&&(!/^[0-9]{6,34}$/.test(account)||!/^[A-Z]{4}0[A-Z0-9]{6}$/.test(ifsc))){notify("Enter valid bank account number and IFSC.");return}
 if(button)button.disabled=true;
 if(status)status.textContent="Submitting Cashfree Sandbox withdrawal request…";
 try{
  const {data,error}=await supabaseClient.rpc("hearttalk_request_cashfree_payout",{
   p_amount_paise:Math.round(amount*100),
   p_payout_method:method,
   p_upi_id:method==="upi"?upi:null,
   p_account_holder_name:holder,
   p_bank_account_number:method==="bank"?account:null,
   p_bank_ifsc:method==="bank"?ifsc:null,
   p_idempotency_key:crypto.randomUUID()
  });
  if(error)throw error;
  document.getElementById("cashfreeHostPayoutAmount").value="";
  document.getElementById("cashfreeHostUpi").value="";
  document.getElementById("cashfreeHostBankAccount").value="";
  document.getElementById("cashfreeHostBankIfsc").value="";
  document.getElementById("cashfreeHostHolder").value="";
  notify("Cashfree withdrawal request submitted. Admin approval is required before a Sandbox transfer can be initiated.");
  await loadCashfreeHostPayouts();
  await loadHostEarnings();
 }catch(e){
  if(status)status.textContent=e.message||"Cashfree withdrawal request failed.";
  notify(e.message||"Cashfree withdrawal request failed.");
  await loadCashfreeHostPayouts();
 }finally{
  if(button)button.disabled=false;
 }
}
async function loadCashfreeHostPayouts(){
 const box=document.getElementById("cashfreeHostPayoutRequests");
 const button=document.getElementById("cashfreeHostPayoutRequestBtn");
 const status=document.getElementById("cashfreeHostPayoutStatus");
 if(!box||!status)return;
 if(!currentUser){box.textContent="Log in to view Cashfree withdrawal requests.";if(button)button.disabled=true;return}
 status.textContent="Loading Cashfree withdrawal requests…";
 const {data,error}=await supabaseClient.rpc("hearttalk_get_cashfree_payouts");
 if(error){
  status.textContent="Cashfree payout setup unavailable: "+(error.message||"Please try again.");
  box.textContent="Cashfree withdrawal history could not be loaded.";
  if(button)button.disabled=true;
  return;
 }
 const available=Number(data?.available_amount_paise||0);
 const availableEl=document.getElementById("cashfreeHostAvailable");
 if(availableEl)availableEl.textContent="₹"+(available/100).toFixed(2);
 const rows=Array.isArray(data?.requests)?data.requests:[];
 const active=rows.some(x=>["pending","approved","processing"].includes(String(x.status||"").toLowerCase()));
 if(button)button.disabled=available<Number(data?.minimum_amount_paise||50000)||active;
 status.textContent=active
  ?"You have an open Cashfree payout request. Wait for admin review and verified provider status."
  :available>=Number(data?.minimum_amount_paise||50000)
   ?"Eligible Cashfree balance is available. Admin approval is required before payout."
   :"Minimum ₹500 eligible cash earnings required. Existing reservations reduce the available balance.";
 box.innerHTML=rows.length?'<b>Cashfree withdrawal history</b>'+rows.map(x=>{
  const state=String(x.status||"").toUpperCase();
  const method=String(x.payout_method||"").toUpperCase();
  const provider=x.cashfree_status?'<small class="muted" style="display:block">Cashfree: '+escapeHtml(x.cashfree_status)+'</small>':"";
  const utr=x.cashfree_utr?'<small class="muted" style="display:block">UTR: '+escapeHtml(x.cashfree_utr)+'</small>':"";
  const reason=x.failure_reason?'<small class="muted" style="display:block">'+escapeHtml(x.failure_reason)+'</small>':"";
  const note=x.admin_note?'<small class="muted" style="display:block">'+escapeHtml(x.admin_note)+'</small>':"";
  return '<div style="padding:12px 0;border-bottom:1px solid var(--line)"><b>₹'+(Number(x.amount_paise||0)/100).toFixed(2)+' · '+escapeHtml(state)+' · '+escapeHtml(method)+'</b><small class="muted" style="display:block">'+new Date(x.created_at).toLocaleString()+'</small>'+provider+utr+reason+note+'</div>';
 }).join(""):'No Cashfree withdrawal requests yet.';
}
```
