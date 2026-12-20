export function createSettlementReview({request}) {
    const $=id=>document.getElementById(id);
    let epoch=0,pending=null,busy=false;
    function clear() {
        epoch++;pending=null;busy=false;$("merchant-settlement-review").hidden=true;
        $("settlement-items").replaceChildren();$("settlement-status").textContent="";
        if ($("settlement-dialog").open) $("settlement-dialog").close();
    }
    function confirm(path,body,summary) {
        if (pending || busy) return;
        pending={path,body,submitted:false};$("settlement-summary").textContent=summary;
        $("settlement-cancel").hidden=false;$("settlement-dialog").showModal();
    }
    async function refresh() {
        const current=epoch;
        try {
            const r=await request("/v1/treasury/merchant-settlements");
            if (current!==epoch || !r.ok || !Array.isArray(r.data?.items)) return;
            $("merchant-settlement-review").hidden=false;
            $("settlement-items").replaceChildren(...r.data.items.map(item=>{
                const card=document.createElement("article");card.className="transaction";
                const label=document.createElement("p");label.textContent=[item.id,item.currency,item.netUnits+" micro-units",
                    item.intent?"Awaiting independent evidence":"Held"].join(" · ");card.append(label);
                const base="/v1/treasury/merchant-settlements/"+item.serviceId+"/"+item.id;
                if (r.data.canBegin && !item.intent) {
                    const b=document.createElement("button");b.type="button";b.className="secondary";b.textContent="Record dispatch intent";
                    b.onclick=()=>confirm(base+"/begin",{},"Record intent for "+item.id+"? Send externally only after a fresh intent response.");
                    card.append(b);
                }
                if (item.canDecide) {
                    const proof=document.createElement("input");proof.placeholder="Verified bank evidence reference";proof.maxLength=100;
                    proof.setAttribute("aria-label","Verified bank evidence reference");card.append(proof);
                    for (const confirmed of [true,false]) {
                        const b=document.createElement("button");b.type="button";b.className="secondary";
                        b.textContent=confirmed?"Confirm paid":"Confirm final failure";
                        b.onclick=()=>{if (/^[A-Za-z0-9._:-]{1,100}$/.test(proof.value))
                            confirm(base+"/decide",{confirmed,evidence:proof.value},b.textContent+" · "+item.id+" · "+proof.value);};
                        card.append(b);
                    }
                }
                return card;
            }));
        } catch { if (current===epoch) $("settlement-status").textContent="Queue unavailable."; }
    }
    function cancel() {if (busy || pending?.submitted) return;pending=null;$("settlement-dialog").close();}
    $("settlement-refresh").onclick=refresh;$("settlement-cancel").onclick=cancel;
    $("settlement-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("settlement-confirm").onclick=async()=>{
        if (!pending || busy) return;
        const current=epoch;busy=true;pending.submitted=true;$("settlement-cancel").hidden=true;
        try {
            const r=await request(pending.path,{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(pending.body)});
            if (current!==epoch) return;
            if (r.ok) {
                pending=null;$("settlement-dialog").close();
                $("settlement-status").textContent=r.data.newIntent
                    ? "Fresh intent recorded. Verify destination "+r.data.destinationRef+" and send once through the bank."
                    : "Recorded. Never resend an existing intent. Status: "+(r.data.status||"unknown");
                await refresh();
            } else if ([400,401,403,404,409,422].includes(r.status)) {
                pending=null;$("settlement-dialog").close();$("settlement-status").textContent="Action rejected.";
            } else $("settlement-summary").textContent="Outcome unknown. Retry this same action.";
        } catch {if (current===epoch) $("settlement-summary").textContent="Outcome unknown. Retry this same action.";}
        finally {if (current===epoch) busy=false;}
    };
    return {clear,open:refresh};
}
