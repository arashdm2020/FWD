export function nativeUnits(value) {
    if (!/^(?:0|[1-9]\d{0,23})(?:\.\d{1,6})?$/.test(value)) return null;
    const [whole,fraction=""]=value.split(".");
    const amount=BigInt(whole)*1000000n+BigInt(fraction.padEnd(6,"0"));
    return amount>0n && amount<10n**30n?amount.toString():null;
}
function formatNative(value) {
    if (!/^\d+$/.test(value)) return "Unavailable";
    const n=BigInt(value);
    return (n/1000000n).toString()+"."+(n%1000000n).toString().padStart(6,"0");
}
export function createCryptoDeposits({request}) {
    const $=id=>document.getElementById(id);
    let epoch=0,actor="",pending=null,order=null,busy=false;
    const storage=()=>"fwd.crypto.pending."+actor;
    function clear() {
        epoch++;actor="";pending=null;order=null;busy=false;
        $("crypto-section").hidden=true;$("crypto-order").hidden=true;
        $("crypto-form").reset();$("crypto-claim-form").reset();
        $("crypto-details").textContent="";$("crypto-status").textContent="";
        if ($("crypto-dialog").open) $("crypto-dialog").close();
    }
    function open(profile) {
        clear();actor=profile.id;$("crypto-section").hidden=false;
        try {
            const saved=JSON.parse(sessionStorage.getItem(storage())||"null");
            if (saved && /^[1-9]\d{0,29}$/.test(saved.native) && /^[a-zA-Z0-9-]{36}$/.test(saved.key)) {
                pending={...saved,submitted:true};$("crypto-summary").textContent="Recover existing deposit quote";
                $("crypto-cancel").hidden=true;$("crypto-dialog").showModal();
            }
        } catch { $("crypto-status").textContent="Request recovery unavailable."; }
    }
    $("crypto-form").onsubmit=e=>{
        e.preventDefault();if (!actor || pending || busy || order) return;
        const native=nativeUnits($("crypto-amount").value.trim());if (!native) return;
        pending={native,key:crypto.randomUUID()};
        $("crypto-summary").textContent="Create TRON USDT deposit quote · "+$("crypto-amount").value;
        $("crypto-cancel").hidden=false;$("crypto-dialog").showModal();
    };
    function cancel() {
        if (busy || pending?.submitted) return;
        pending=null;$("crypto-dialog").close();
    }
    $("crypto-cancel").onclick=cancel;
    $("crypto-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("crypto-confirm").onclick=async()=>{
        if (!pending || busy) return;
        const current=epoch;
        try { sessionStorage.setItem(storage(),JSON.stringify({native:pending.native,key:pending.key})); }
        catch { $("crypto-summary").textContent="Request recovery unavailable.";return; }
        pending.submitted=true;busy=true;$("crypto-cancel").hidden=true;
        try {
            const response=await request("/v1/treasury/crypto/orders",{method:"POST",
                headers:{"Content-Type":"application/json","Idempotency-Key":pending.key},
                body:JSON.stringify({nativeAmount:pending.native})});
            if (current!==epoch) return;
            if (response.ok && response.data?.id) {
                order=response.data;pending=null;$("crypto-dialog").close();
                const expired=Date.parse(order.expiresAt)<=Date.now();
                $("crypto-details").textContent=[expired?"Quote expired. Do not send funds.":"Send only TRON USDT to this address",
                    formatNative(order.nativeAmount)+" USDT",order.destination,"Token contract "+order.contract,"Expires "+new Date(order.expiresAt).toLocaleString()].join(" · ");
                $("crypto-order").hidden=false;$("crypto-status").textContent="Submit the transaction ID for verification.";
            } else if ([400,403,422,503].includes(response.status)) {
                sessionStorage.removeItem(storage());pending=null;$("crypto-dialog").close();
                $("crypto-status").textContent="Deposit route unavailable or request rejected.";
            } else $("crypto-summary").textContent="Outcome unknown. Retry the same quote.";
        } catch { if (current===epoch) $("crypto-summary").textContent="Outcome unknown. Retry the same quote."; }
        finally { if (current===epoch) busy=false; }
    };
    $("crypto-claim-form").onsubmit=async e=>{
        e.preventDefault();if (!order || busy) return;
        const txid=$("crypto-txid").value.trim();if (!/^[0-9a-f]{64}$/.test(txid)) return;
        const current=epoch;busy=true;
        try {
            const response=await request("/v1/treasury/crypto/orders/"+order.id+"/claim",{method:"POST",
                headers:{"Content-Type":"application/json"},body:JSON.stringify({txid})});
            if (current!==epoch) return;
            if (response.ok) {
                sessionStorage.removeItem(storage());order=null;$("crypto-order").hidden=true;$("crypto-claim-form").reset();
                $("crypto-status").textContent="Claim recorded. Awaiting network verification.";
            } else $("crypto-status").textContent="Claim rejected or unavailable. Retry with the same transaction ID.";
        } catch { if (current===epoch) $("crypto-status").textContent="Outcome unknown. Retry with the same transaction ID."; }
        finally { if (current===epoch) busy=false; }
    };
    return {open,clear};
}
