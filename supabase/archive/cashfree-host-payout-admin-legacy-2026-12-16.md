# Archived legacy Cashfree Host payout Admin handlers

These snippets are preserved for reference only. They are disabled in the active Admin dashboard and must not be restored or deployed. Host withdrawals use Manual UPI QR only.

```js
async function checkCashfreePayoutConnection(){
 const box=$("cashfreePayoutConnectionStatus");if(box)box.textContent="Checking Cashfree Payouts Sandbox credentials…";
 const {data,error}=await db.functions.invoke("check-cashfree-payout-config",{body:{}});
 if(error){if(box)box.textContent="Check failed: "+(error.message||"Edge Function error");toast(error.message||"Cashfree connection check failed.");return;}
 if(data?.credentials_accepted===true){if(box)box.textContent="✓ "+(data.message||"Sandbox credentials accepted.");toast("Cashfree Payouts Sandbox connection verified.");return;}
 if(data?.missing?.length){if(box)box.textContent="Missing secrets: "+data.missing.join(", ");toast("Cashfree Payouts Sandbox secrets are missing.");return;}
 if(data?.credentials_accepted===false){if(box)box.textContent="✕ "+(data.message||"Cashfree rejected the credentials.");toast("Cashfree Payouts Sandbox credentials were rejected.");return;}
 if(box)box.textContent=data?.message||"Cashfree status could not be confirmed.";
}
async function loadCashfreePayouts(){
 const status=$("cashfreePayoutStatus"),box=$("cashfreePayoutList");if(!status||!box)return;
 status.textContent="Loading Cashfree payout requests…";box.innerHTML='<div class="empty">Loading…</div>';
 const filter=$("cashfreePayoutFilter")?.value||"all";
 const {data,error}=await db.rpc("admin_list_cashfree_payout_requests",{p_status:filter});
 if(error){status.textContent="Unable to load Cashfree requests";box.innerHTML='<div class="notice">Cashfree payout database setup required: '+esc(error.message)+'</div>';return;}
 const rows=Array.isArray(data)?data:[];
 status.textContent=rows.length+" request(s)";
 if(!rows.length){box.innerHTML='<div class="empty">No Cashfree payout requests in this filter.</div>';return;}
 box.innerHTML=rows.map(r=>{
  const bank=String(r.bank_account_number||"");
  const destination=r.payout_method==="upi"
    ? "UPI: "+esc(r.upi_id||"—")
    : "Bank: ••••"+esc(bank.slice(-4))+" · IFSC: "+esc(r.bank_ifsc||"—");
  const statusText=String(r.status||"").toUpperCase();
  const transfer=r.cashfree_reference_id||r.cashfree_transfer_id||"Not initiated";
  const utr=r.cashfree_utr?'<div class="muted small">UTR: <b>'+esc(r.cashfree_utr)+'</b></div>':"";
  const cfStatus=r.cashfree_status?'<div class="muted small">Cashfree status: '+esc(r.cashfree_status)+(r.cashfree_status_code?' · '+esc(r.cashfree_status_code):"")+'</div>':"";
  const fail=r.failure_reason?'<div class="notice small" style="margin-top:8px">'+esc(r.failure_reason)+'</div>':"";
  const note=r.admin_note?'<div class="muted small">Admin note: '+esc(r.admin_note)+'</div>':"";
  let actions="";
  if(r.status==="pending"){
    actions='<div class="toolbar"><button class="btn primary" onclick="approveCashfreePayout(\''+esc(r.id)+'\')">Approve request</button><button class="btn danger" onclick="rejectCashfreePayout(\''+esc(r.id)+'\')">Reject & release balance</button></div>';
  }else if(r.status==="approved"){
    actions='<div class="toolbar"><button class="btn primary" onclick="initiateCashfreePayout(\''+esc(r.id)+'\')">Initiate Sandbox Transfer</button><button class="btn danger" onclick="rejectCashfreePayout(\''+esc(r.id)+'\')">Reject & release balance</button></div>';
  }else if(r.status==="processing"){
    actions='<div class="toolbar"><button class="btn" onclick="reconcileCashfreePayout(\''+esc(r.id)+'\')">Verify Sandbox Status</button><span class="muted small">Checks the existing transfer only. Never creates a retry.</span></div>';
  }
  return '<article class="card" style="margin:10px 0"><div style="display:flex;justify-content:space-between;gap:12px;flex-wrap:wrap"><div><b>'+esc(r.host_name||r.host_id)+'</b><div class="muted small">Host ID: '+esc(r.host_id)+'</div><div class="muted small">'+new Date(r.created_at).toLocaleString()+'</div></div><div><b>₹'+(Number(r.amount_paise||0)/100).toFixed(2)+'</b><div class="muted small">'+esc(statusText)+' · '+esc(r.payout_method||"")+'</div></div></div><div class="muted small" style="margin:8px 0">'+destination+' · Account holder: '+esc(r.account_holder_name||"—")+'</div><div class="muted small">Transfer ID: '+esc(transfer)+'</div>'+cfStatus+utr+fail+note+actions+'</article>';
 }).join("");
}
async function approveCashfreePayout(id){
 if(!confirm("Approve this Cashfree host payout request? This only approves the request; it does not initiate a transfer."))return;
 const {error}=await db.rpc("admin_approve_cashfree_payout_request",{p_request_id:id,p_admin_note:"Approved for Cashfree sandbox payout testing"});
 if(error){toast(error.message);return;}
 toast("Cashfree payout request approved. Review again, then initiate Sandbox transfer.");
 await loadCashfreePayouts();
}
async function rejectCashfreePayout(id){
 const note=prompt("Reason for rejecting this Cashfree payout request:");
 if(note===null||note.trim().length<3)return;
 const {error}=await db.rpc("admin_reject_cashfree_payout_request",{p_request_id:id,p_admin_note:note.trim()});
 if(error){toast(error.message);return;}
 toast("Cashfree payout request rejected; reserved balance released.");
 await loadCashfreePayouts();
}
async function initiateCashfreePayout(id){
 if(!confirm("Initiate this payout in CASHFREE SANDBOX only? This requires separate Cashfree Payouts Sandbox credentials. No production transfer is allowed."))return;
 const {data,error}=await db.functions.invoke("initiate-cashfree-host-payout",{body:{request_id:id}});
 if(error){toast(error.message||"Cashfree sandbox initiation failed. Check Edge Function secrets and logs.");await loadCashfreePayouts();return;}
 toast(data?.message||"Sandbox transfer submitted. Final status will arrive through the signed payout webhook.");
 await loadCashfreePayouts();
}
async function reconcileCashfreePayout(id){
 if(!confirm("Verify the existing Cashfree SANDBOX transfer only? This does not create another transfer. Reserved earnings are released only when Cashfree rejected the original request and confirms the same transfer ID was not created."))return;
 const {data,error}=await db.functions.invoke("reconcile-cashfree-host-payout",{body:{request_id:id}});
 if(error){toast(error.message||"Cashfree status verification failed. Reserved earnings remain unchanged.");await loadCashfreePayouts();return;}
 toast(data?.message||"Cashfree status verification completed. No new transfer was initiated.");
 await loadCashfreePayouts();
}
```
