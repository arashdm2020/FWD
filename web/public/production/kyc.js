export function createKYC({request}) {
    const $=id=>document.getElementById(id);
    const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    let epoch=0,pending=null,busy=false;
    function clear() {
        epoch++;pending=null;busy=false;
        $("kyc-section").hidden=true;$("kyc-admin").hidden=true;$("kyc-revoke-form").hidden=true;
        $("kyc-history").replaceChildren();$("kyc-queue").replaceChildren();
        $("kyc-form").reset();$("kyc-revoke-form").reset();$("kyc-status").textContent="";
        if ($("kyc-dialog").open) $("kyc-dialog").close();
    }
    function review(path,body,summary) {
        if (pending || busy) return;
        pending={path,body,submitted:false};$("kyc-summary").textContent=summary;
        $("kyc-cancel").hidden=false;$("kyc-dialog").showModal();
    }
    async function refresh() {
        const current=epoch;
        try {
            const [mine,staff]=await Promise.all([request("/v1/identity/verification"),request("/v1/admin/identity/verification")]);
            if (current!==epoch) return;
            function draw(target,items,admin) {
                $(target).replaceChildren(...items.map(item=>{
                    const card=document.createElement("article");card.className="transaction";
                    const label=document.createElement("p");
                    label.textContent=[item.id,admin?item.user_id:null,item.country,item.document_type,item.decision||"Pending",
                        admin?item.evidence_ref:null,item.reason].filter(Boolean).join(" · ");card.append(label);
                    if (admin && !item.decision && item.evidence_ref) {
                        const reason=document.createElement("input");reason.maxLength=300;reason.placeholder="Review reason";
                        reason.setAttribute("aria-label","Review reason");card.append(reason);
                        const digest=document.createElement("input");digest.placeholder="Verified identity fingerprint";
                        digest.maxLength=64;digest.autocomplete="off";digest.setAttribute("aria-label","Verified identity fingerprint");card.append(digest);
                        for (const approved of [true,false]) {
                            const button=document.createElement("button");button.type="button";button.className="secondary";
                            button.textContent=approved?"Approve":"Reject";
                            button.onclick=()=>{
                                if (!reason.value.trim() || (approved && !/^[0-9a-f]{64}$/.test(digest.value))) return;
                                review("/v1/admin/identity/verification/"+item.id+"/decision",
                                    {approved,reason:reason.value.trim(),identityDigest:approved?digest.value:""},button.textContent+" · "+item.id+" · "+reason.value.trim());
                            };card.append(button);
                        }
                    }
                    return card;
                }));
            }
            if (mine.ok && Array.isArray(mine.data)) {
                $("kyc-section").hidden=false;draw("kyc-history",mine.data,false);
                $("kyc-form").hidden=mine.data.some(x=>!x.decision);
            }
            if (staff.ok && Array.isArray(staff.data)) {
                $("kyc-admin").hidden=false;draw("kyc-queue",staff.data,true);
                $("kyc-revoke-form").hidden=!staff.data.some(x=>x.evidence_ref);
            }
        } catch { if (current===epoch) $("kyc-status").textContent="Verification unavailable."; }
    }
    $("kyc-form").onsubmit=e=>{
        e.preventDefault();const evidence=$("kyc-evidence").value.trim();
        if (!/^[A-Za-z0-9._:-]{1,100}$/.test(evidence)) return;
        const country=$("kyc-country").value,documentType=$("kyc-document").value;
        review("/v1/identity/verification",{id:crypto.randomUUID(),country,document:documentType,evidence},
            "Submit verification · "+country+" · "+documentType);
    };
    $("kyc-revoke-form").onsubmit=e=>{
        e.preventDefault();const user=$("kyc-revoke-user").value.trim(),reason=$("kyc-revoke-reason").value.trim();
        if (!uuid.test(user) || !reason) return;
        review("/v1/admin/identity/verification/revoke",{id:crypto.randomUUID(),user,reason},"Revoke verification · "+user+" · "+reason);
    };
    function cancel() {
        if (busy || pending?.submitted) return;
        pending=null;$("kyc-dialog").close();
    }
    $("kyc-cancel").onclick=cancel;$("kyc-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("kyc-confirm").onclick=async()=>{
        if (!pending || busy) return;
        const current=epoch;busy=true;pending.submitted=true;$("kyc-cancel").hidden=true;
        try {
            const result=await request(pending.path,{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(pending.body)});
            if (current!==epoch) return;
            if (result.ok || [400,401,403,404,409,422].includes(result.status)) {
                pending=null;$("kyc-dialog").close();$("kyc-form").reset();$("kyc-revoke-form").reset();
                $("kyc-status").textContent=result.ok?"Action recorded.":"Action rejected.";await refresh();
            } else $("kyc-summary").textContent="Outcome unknown. Retry the same action.";
        } catch { if (current===epoch && pending) $("kyc-summary").textContent="Outcome unknown. Retry the same action."; }
        finally { if (current===epoch) busy=false; }
    };
    return {clear,open(){clear();return refresh();}};
}
