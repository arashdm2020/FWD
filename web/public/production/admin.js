export function createAdmin({request}) {
    const $ = id => document.getElementById(id);
    let epoch=0, pending=null, busy=false;
    const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    function clear() {
        epoch++; pending=null; busy=false;
        $("admin-section").hidden=true; $("admin-actions").replaceChildren();
        $("admin-form").reset(); $("admin-vip").hidden=true;
        $("admin-vip-form").reset(); $("admin-vip-actions").replaceChildren();
        if ($("admin-dialog").open) $("admin-dialog").close();
    }
    async function refresh() {
        const current=epoch;
        try {
            const health=await request("/v1/admin/health");
            if (current!==epoch || !health.ok) return;
            $("admin-section").hidden=false;
            $("admin-form").hidden=!health.data.canManageRisk;
            $("admin-health").textContent="Pending restrictions · "+health.data.pendingRestrictions+
                " | Ledger discrepancies · "+health.data.ledgerDiscrepancies;
            await refreshVIP(current);
            if (current!==epoch) return;
            const response=await request("/v1/admin/restrictions");
            if (current!==epoch) return;
            if (!response.ok || !Array.isArray(response.data)) return;
            $("admin-actions").replaceChildren(...response.data.map(action=>{
                const card=document.createElement("div"); card.className="transaction";
                const label=document.createElement("p");
                label.textContent=[action.id,action.targetId,action.blocked?"Block":"Clear",action.reason,
                    action.evidence,action.approved===null?"Pending":action.approved?"Approved":"Rejected"].join(" · ");
                card.append(label);
                if (action.approved===null && health.data.canManageRisk) {
                    for (const approved of [true,false]) {
                        const button=document.createElement("button");button.type="button";button.className="secondary";
                        button.textContent=approved?"Approve":"Reject";
                        button.addEventListener("click",()=>review("/v1/admin/restrictions/"+action.id+"/decision",
                            {approved},button.textContent+" · "+action.id));
                        card.append(button);
                    }
                }
                return card;
            }));
        } catch { if (current===epoch) $("admin-status").textContent="Operations unavailable."; }
    }
    async function refreshVIP(current=epoch) {
        try {
            const response=await request("/v1/admin/vip");
            if (current!==epoch || !response.ok || !response.data) return;
            $("admin-vip").hidden=false;
            $("admin-vip-form").hidden=!response.data.canManage;
            $("admin-vip-actions").replaceChildren(...(response.data.actions||[]).map(action=>{
                const card=document.createElement("div");card.className="transaction";
                const label=document.createElement("p");
                label.textContent=[action.id,action.target,action.action,action.months,action.reason,
                    action.approved===null?"Pending":action.approved?"Approved":"Rejected"].filter(v=>v!==null).join(" · ");
                card.append(label);
                if (action.approved===null && response.data.canManage) {
                    for (const approved of [true,false]) {
                        const button=document.createElement("button");button.type="button";button.className="secondary";
                        button.textContent=approved?"Approve":"Reject";
                        button.onclick=()=>review("/v1/admin/vip/"+action.id+"/decision",{approved},button.textContent+" · "+action.id);
                        card.append(button);
                    }
                }
                return card;
            }));
        } catch { if (current===epoch) $("admin-status").textContent="VIP operations unavailable."; }
    }
    $("vip-action").onchange=()=>{
        const revoke=$("vip-action").value==="revoke";
        $("vip-grant").hidden=!revoke;$("vip-grant-label").hidden=!revoke;
        $("vip-months").hidden=revoke;$("vip-months-label").hidden=revoke;
    };
    $("admin-vip-form").onsubmit=e=>{
        e.preventDefault();
        const target=$("vip-target").value.trim(),action=$("vip-action").value,reason=$("vip-reason").value.trim();
        const grant=action==="revoke"?$("vip-grant").value.trim():null;
        const months=action==="grant"?Number($("vip-months").value):null;
        if (!uuid.test(target) || !reason || (grant && !uuid.test(grant)) || (action==="revoke" && !grant)) return;
        review("/v1/admin/vip",{id:crypto.randomUUID(),target,action,months,grant,reason},
            [target,action,months,grant,reason].filter(v=>v!==null).join(" · "));
    };
    function review(path,body,summary) {
        if (busy || pending) return;
        pending={path,body,submitted:false};
        $("admin-summary").textContent=summary; $("admin-status").textContent="";
        $("admin-confirm").textContent="Confirm"; $("admin-cancel").hidden=false;
        $("admin-dialog").showModal();
    }
    $("admin-form").addEventListener("submit",e=>{
        e.preventDefault();
        const target=$("admin-target").value.trim(),reason=$("admin-reason").value.trim(),
            evidence=$("admin-evidence").value.trim(),blocked=$("admin-block").value==="true";
        if (!uuid.test(target) || !reason || !/^[A-Za-z0-9._:-]{1,100}$/.test(evidence)) return;
        review("/v1/admin/restrictions",{id:crypto.randomUUID(),target,blocked,reason,evidence},
            [target,blocked?"Block":"Clear",reason,evidence].join(" · "));
    });
    function cancel() {
        if (busy || pending?.submitted) return;
        pending=null; $("admin-dialog").close();
    }
    $("admin-cancel").addEventListener("click",cancel);
    $("admin-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("admin-confirm").addEventListener("click",async()=>{
        if (!pending || busy) return;
        const current=epoch; pending.submitted=true;busy=true;$("admin-cancel").hidden=true;
        try {
            const result=await request(pending.path,{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(pending.body)});
            if (current!==epoch) return;
            if (result.ok || [400,401,403,404,409,422].includes(result.status)) {
                pending=null;$("admin-dialog").close();$("admin-form").reset();
                $("admin-status").textContent=result.ok?"Action recorded.":"Action rejected.";
                await refresh();
            } else $("admin-summary").textContent="Outcome unknown. Retry the same action.";
        } catch { if (current===epoch) $("admin-summary").textContent="Outcome unknown. Retry the same action."; }
        finally { if (current===epoch) {busy=false;$("admin-confirm").textContent=pending?.submitted?"Retry same action":"Confirm";} }
    });
    $("admin-refresh").addEventListener("click",refresh);
    return {clear,open(){clear();return refresh();}};
}
