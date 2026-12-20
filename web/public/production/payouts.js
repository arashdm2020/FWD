function units(value) {
    if (!/^(?:0|[1-9]\d{0,12})(?:\.\d{1,6})?$/.test(value)) return null;
    const [a,b=""]=value.split(".");
    const n=BigInt(a)*1000000n+BigInt(b.padEnd(6,"0"));
    return n>0n?n.toString():null;
}
function display(value) {
    if (!/^\d+$/.test(value||"")) return "Unavailable";
    const n=BigInt(value);return (n/1000000n).toString()+"."+(n%1000000n).toString().padStart(6,"0");
}
export function createPayouts({request,verifyPayout}) {
    const $=id=>document.getElementById(id);
    let epoch=0,actor="",pending=null,quote=null,busy=false;
    const storage=()=>"fwd.payout.pending."+actor;
    function clear() {
        epoch++;actor="";pending=null;quote=null;busy=false;
        $("payout-section").hidden=true;$("payout-details").hidden=true;$("payout-form").reset();
        $("payout-summary").textContent="";$("payout-status").textContent="";
        if ($("payout-dialog").open) $("payout-dialog").close();
    }
    function dialog(action,body,summary) {
        if (pending || busy) return;
        pending={action,body,submitted:false};$("payout-dialog-summary").textContent=summary;
        $("payout-cancel").hidden=false;$("payout-dialog").showModal();
    }
    function open(profile) {
        clear();actor=profile.id;$("payout-section").hidden=false;
        try {
            const saved=JSON.parse(sessionStorage.getItem(storage())||"null");
            if (saved && units(saved.amount) && typeof saved.destination==="string" && /^[a-zA-Z0-9-]{36}$/.test(saved.key)) {
                dialog("preview",saved,"Recover existing withdrawal quote");pending.submitted=true;$("payout-cancel").hidden=true;
            }
        } catch { $("payout-status").textContent="Request recovery unavailable."; }
    }
    $("payout-form").onsubmit=e=>{
        e.preventDefault();if (!actor || quote) return;
        const amount=$("payout-amount").value.trim(),destination=$("payout-destination").value.trim();
        if (!units(amount) || !/^T[1-9A-HJ-NP-Za-km-z]{33}$/.test(destination)) return;
        dialog("preview",{amount,destination,key:crypto.randomUUID()},"Quote withdrawal · "+amount+" USD · "+destination);
    };
    $("payout-accept").onclick=()=>quote && dialog("confirm",{id:quote.id},"Reserve "+display(quote.grossUnits)+" USD");
    $("payout-release").onclick=()=>quote && dialog("cancel",{id:quote.id},"Cancel withdrawal request");
    function cancel() {
        if (busy || pending?.submitted) return;
        pending=null;$("payout-dialog").close();
    }
    $("payout-cancel").onclick=cancel;$("payout-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("payout-confirm").onclick=async()=>{
        if (!pending || busy) return;
        const current=epoch;busy=true;pending.submitted=true;$("payout-cancel").hidden=true;
        const {action,body}=pending;
        try {
            let path,headers={"Content-Type":"application/json"},payload;
            if (action==="preview") {
                sessionStorage.setItem(storage(),JSON.stringify(body));
                path="/v1/treasury/payouts/preview";headers["Idempotency-Key"]=body.key;
                payload={amount:body.amount,destination:body.destination};
            } else { path="/v1/treasury/payouts/"+body.id+"/"+action;payload={}; }
            if (action==="confirm" && !await verifyPayout(body.id)) {
                pending=null;$("payout-dialog").close();$("payout-status").textContent="Passkey verification required.";return;
            }
            const result=await request(path,{method:"POST",headers,body:JSON.stringify(payload)});
            if (current!==epoch) return;
            if (result.ok && result.data?.id) {
                pending=null;$("payout-dialog").close();
                if (action==="preview") {
                    quote=result.data;$("payout-details").hidden=false;
                    $("payout-summary").textContent=["Total "+display(quote.grossUnits)+" USD","Fee "+display(quote.feeUnits)+" USD",
                        "Network fee cap "+display(quote.networkFeeUnits)+" USD","Destination "+quote.destination,
                        "Expires "+new Date(quote.expiresAt).toLocaleString()].join(" · ");
                    $("payout-accept").hidden=quote.status!=="preview";
                    $("payout-release").hidden=!["preview","reserved"].includes(quote.status);
                    $("payout-status").textContent="Status: "+quote.status;
                } else {
                    $("payout-status").textContent="Status: "+result.data.status;
                    $("payout-accept").hidden=true;
                    if (action==="cancel") {
                        quote=null;$("payout-details").hidden=true;sessionStorage.removeItem(storage());
                    }
                }
            } else if ([400,401,403,404,409,422,503].includes(result.status)) {
                // A failed confirm or cancel retains the quote for recovery.
                if (action==="preview" && result.status!==503) sessionStorage.removeItem(storage());
                pending=null;$("payout-dialog").close();$("payout-status").textContent="Request rejected or route unavailable.";
            } else $("payout-dialog-summary").textContent="Outcome unknown. Retry the same action.";
        } catch { if (current===epoch) $("payout-dialog-summary").textContent="Outcome unknown. Retry the same action."; }
        finally { if (current===epoch) busy=false; }
    };
    return {clear,open};
}
