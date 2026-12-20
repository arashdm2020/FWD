export function createCryptoReview({request}) {
    const $=id=>document.getElementById(id);
    let epoch=0,pending=null,busy=false;
    function clear() {
        epoch++;pending=null;busy=false;
        $("crypto-review").hidden=true;$("crypto-attest-form").hidden=true;
        $("crypto-attest-form").reset();$("crypto-review-items").replaceChildren();
        $("crypto-review-status").textContent="";
        if ($("crypto-review-dialog").open) $("crypto-review-dialog").close();
    }
    function review(path,body,summary) {
        if (pending || busy) return;
        pending={path,body,submitted:false};
        $("crypto-review-summary").textContent=summary;
        $("crypto-review-cancel").hidden=false;$("crypto-review-confirm").textContent="Confirm";
        $("crypto-review-dialog").showModal();
    }
    async function refresh() {
        const current=epoch;
        try {
            const response=await request("/v1/treasury/review/crypto");
            if (current!==epoch || !response.ok || !response.data?.items) return;
            const data=response.data;
            $("crypto-review").hidden=false;$("crypto-attest-form").hidden=!data.canAttest;
            $("crypto-review-items").replaceChildren(...data.items.map(item=>{
                const card=document.createElement("article");card.className="transaction";
                const label=document.createElement("p");
                label.textContent=[item.id,item.txid,item.native_amount+" native units",item.destination,
                    item.journal_id?"Credited":item.reason?"Rejected":"Pending"].join(" · ");
                card.append(label);
                if (data.canReview && !item.reviewed_at) {
                    const index=document.createElement("input");index.type="number";index.min="0";index.placeholder="Event index";
                    index.setAttribute("aria-label","Verified event index");card.append(index);
                    const reason=document.createElement("input");reason.maxLength=300;reason.placeholder="Review reason";
                    reason.setAttribute("aria-label","Review reason");card.append(reason);
                    for (const approved of [true,false]) {
                        const button=document.createElement("button");button.type="button";button.className="secondary";
                        button.textContent=approved?"Credit deposit":"Reject";
                        button.onclick=()=>{
                            const n=Number(index.value);
                            if (!reason.value.trim() || (approved && (index.value==="" || !Number.isSafeInteger(n) || n<0))) return;
                            review("/v1/treasury/review/crypto/"+item.id+"/decision",
                                {approved,eventIndex:approved?n:null,reason:reason.value.trim()},
                                button.textContent+" · "+item.id+" · "+reason.value.trim());
                        };
                        card.append(button);
                    }
                }
                return card;
            }));
        } catch { if (current===epoch) $("crypto-review-status").textContent="Review queue unavailable."; }
    }
    $("crypto-attest-form").onsubmit=e=>{
        e.preventDefault();
        const body={txid:$("attest-tx").value,eventIndex:Number($("attest-index").value),
            contractHex:$("attest-contract").value,destinationHex:$("attest-destination").value,
            nativeAmount:$("attest-amount").value,blockTime:$("attest-time").value,proof:$("attest-proof").value};
        if (!/^[0-9a-f]{64}$/.test(body.txid) || !Number.isSafeInteger(body.eventIndex) || body.eventIndex<0 ||
            !/^41[0-9a-f]{40}$/.test(body.contractHex) || !/^41[0-9a-f]{40}$/.test(body.destinationHex) ||
            !/^[1-9][0-9]{0,29}$/.test(body.nativeAmount) || !/^[A-Za-z0-9._:-]{1,100}$/.test(body.proof) ||
            !/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:Z|[+-]\d\d:\d\d)$/.test(body.blockTime) ||
            !Number.isFinite(Date.parse(body.blockTime))) return;
        review("/v1/treasury/review/crypto/attest",body,"Attest finalized event · "+body.txid+" · "+body.nativeAmount+" · "+body.destinationHex);
    };
    function cancel() {
        if (busy || pending?.submitted) return;
        pending=null;$("crypto-review-dialog").close();
    }
    $("crypto-review-cancel").onclick=cancel;
    $("crypto-review-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("crypto-review-confirm").onclick=async()=>{
        if (!pending || busy) return;
        const current=epoch;busy=true;pending.submitted=true;$("crypto-review-cancel").hidden=true;
        try {
            const response=await request(pending.path,{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(pending.body)});
            if (current!==epoch) return;
            if (response.ok || [400,401,403,404,409,422].includes(response.status)) {
                pending=null;$("crypto-review-dialog").close();$("crypto-attest-form").reset();
                $("crypto-review-status").textContent=response.ok?"Action recorded.":"Action rejected.";
                await refresh();
            } else $("crypto-review-summary").textContent="Outcome unknown. Retry the same action.";
        } catch { if (current===epoch && pending) $("crypto-review-summary").textContent="Outcome unknown. Retry the same action."; }
        finally { if (current===epoch) {busy=false;$("crypto-review-confirm").textContent=pending?"Retry same action":"Confirm";} }
    };
    $("crypto-review-refresh").onclick=refresh;
    return {clear,open(){clear();return refresh();}};
}
