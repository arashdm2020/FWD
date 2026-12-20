export function createIRR({request}) {
    const $=id=>document.getElementById(id);
    let actor="",pending=null,order=null,busy=false,epoch=0;
    const storage=()=> "fwd.irr.pending."+actor;
    function clear() {
        epoch++;actor="";pending=null;order=null;busy=false;
        $("irr-section").hidden=true;$("irr-order").hidden=true;
        $("irr-form").reset();$("irr-receipt-form").reset();
        if ($("irr-dialog").open) $("irr-dialog").close();
    }
    function open(profile) {
        clear();actor=profile.id;$("irr-section").hidden=false;
        try {
            const saved=JSON.parse(sessionStorage.getItem(storage())||"null");
            if (saved && /^[1-9]\d{0,18}$/.test(saved.rial) && typeof saved.key==="string") {
                pending=saved;$("irr-amount").value=saved.rial;
                $("irr-summary").textContent="Recover the existing request · "+saved.rial+" IRR";
                $("irr-cancel").hidden=true;$("irr-dialog").showModal();
            }
        } catch { $("irr-status").textContent="Secure request recovery is unavailable."; }
    }
    $("irr-form").addEventListener("submit",e=>{
        e.preventDefault(); if (!actor || busy || pending) return;
        const rial=$("irr-amount").value.trim();
        if (!/^[1-9]\d{0,18}$/.test(rial)) return;
        pending={rial,key:crypto.randomUUID()};
        $("irr-summary").textContent="Create deposit request · "+rial+" IRR";
        $("irr-cancel").hidden=false;$("irr-dialog").showModal();
    });
    function cancel() {
        if (busy || pending?.submitted) return;
        pending=null;$("irr-dialog").close();
    }
    $("irr-cancel").addEventListener("click",cancel);
    $("irr-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("irr-confirm").addEventListener("click",async()=>{
        if (!pending || busy) return;
        const current=epoch;
        try { sessionStorage.setItem(storage(),JSON.stringify({rial:pending.rial,key:pending.key})); }
        catch { $("irr-summary").textContent="Secure request recovery is unavailable.";return; }
        pending.submitted=true;busy=true;$("irr-cancel").hidden=true;
        try {
            const response=await request("/v1/treasury/irr/orders",{method:"POST",
                headers:{"Content-Type":"application/json","Idempotency-Key":pending.key},body:JSON.stringify({rial:pending.rial})});
            if (current!==epoch) return;
            if (response.ok && response.data?.id && response.data?.destinationCard && response.data?.expiresAt) {
                order=response.data;pending=null;$("irr-dialog").close();
                $("irr-details").textContent=[order.rial+" IRR",order.usd+" USD","Card "+order.destinationCard,
                    "Expires "+new Date(order.expiresAt).toLocaleString()].join(" · ");
                if (Date.parse(order.expiresAt)<=Date.now()) {
                    try { sessionStorage.removeItem(storage()); } catch {}
                    order=null;$("irr-order").hidden=true;$("irr-status").textContent="Request expired. Create a new request.";
                } else {
                    $("irr-order").hidden=false;$("irr-status").textContent="Request created. Submit the bank receipt for review.";
                }
            } else if ([400,403,422].includes(response.status)) {
                sessionStorage.removeItem(storage());pending=null;$("irr-dialog").close();
                $("irr-status").textContent="Deposit request unavailable or rejected.";
            } else $("irr-summary").textContent="Outcome unknown. Retry the same request.";
        } catch { if (current===epoch) $("irr-summary").textContent="Outcome unknown. Retry the same request."; }
        finally { if (current===epoch) busy=false; }
    });
    $("irr-receipt-form").addEventListener("submit",async e=>{
        e.preventDefault();if (!order || busy) return;
        const file=$("irr-file").files[0],reference=$("irr-reference").value.trim(),current=epoch;
        if (!file || !["image/png","image/jpeg"].includes(file.type) || file.size<8 || file.size>524288 ||
            !/^[A-Z0-9._-]{1,100}$/.test(reference)) { $("irr-status").textContent="Check the receipt and reference.";return; }
        busy=true;
        try {
            const data=await new Promise((resolve,reject)=>{
                const reader=new FileReader();reader.onload=()=>resolve(String(reader.result).split(",")[1]);
                reader.onerror=reject;reader.readAsDataURL(file);
            });
            const response=await request("/v1/treasury/irr/orders/"+order.id+"/receipt",{method:"POST",
                headers:{"Content-Type":"application/json"},body:JSON.stringify({reference,media:file.type,body:data})});
            if (current!==epoch) return;
            if (response.ok) {
                $("irr-status").textContent="Receipt submitted for review.";
                try { sessionStorage.removeItem(storage()); } catch {}
                $("irr-receipt-form").reset();$("irr-order").hidden=true;order=null;
            } else $("irr-status").textContent="Receipt rejected or unavailable. Retry with the same receipt.";
        } catch { if (current===epoch) $("irr-status").textContent="Outcome unknown. Retry with the same receipt."; }
        finally { if (current===epoch) busy=false; }
    });
    return {open,clear};
}
