export function createAdmin({request}) {
    const $ = id => document.getElementById(id);
    let epoch=0, pending=null, busy=false;
    const uuid=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
    function clear() {
        epoch++; pending=null; busy=false;
        $("admin-section").hidden=true; $("admin-actions").replaceChildren();
        $("admin-form").reset(); $("admin-vip").hidden=true;
        $("admin-vip-form").reset();
        $("admin-merchant").hidden=true; $("admin-merchant-policy").hidden=true;
        $("merchant-application-form").reset(); $("merchant-policy-form").reset();
        $("merchant-applications").replaceChildren(); $("merchant-policies").replaceChildren(); $("admin-vip-actions").replaceChildren();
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
            await refreshMerchant(current,health.data.canManageRisk);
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
    async function refreshMerchant(current,canReview) {
        try {
            const [applications,policy]=await Promise.all([
                request("/v1/admin/merchant-applications"),request("/v1/admin/merchant-policy")]);
            if (current!==epoch) return;
            function cards(target,items,path,canDecide) {
                $(target).replaceChildren(...items.map(item=>{
                    const card=document.createElement("div");card.className="transaction";
                    const label=document.createElement("p");
                    label.textContent=[item.id,item.name,item.manager,item.daily_orders,item.daily_small_change,
                        item.reason,item.approved==null?"Pending":item.approved?"Approved":"Rejected"].filter(v=>v!=null).join(" · ");
                    card.append(label);
                    if (item.approved==null && canDecide) for (const approved of [true,false]) {
                        const button=document.createElement("button");button.type="button";button.className="secondary";
                        button.textContent=approved?"Approve":"Reject";
                        button.onclick=()=>review(path+"/"+item.id+"/decision",{approved},button.textContent+" · "+item.id);
                        card.append(button);
                    }
                    return card;
                }));
            }
            if (applications.ok && Array.isArray(applications.data)) {
                $("admin-merchant").hidden=false;
                // The policy endpoint permits finance officers to propose.
                $("merchant-application-form").hidden=!(policy.ok && policy.data.canManage);
                cards("merchant-applications",applications.data,"/v1/admin/merchant-applications",canReview);
            }
            if (policy.ok && policy.data) {
                $("admin-merchant-policy").hidden=false;
                $("merchant-policy-form").hidden=!policy.data.canManage;
                cards("merchant-policies",policy.data.proposals||[],"/v1/admin/merchant-policy",policy.data.canManage);
            }
        } catch { if (current===epoch) $("admin-status").textContent="Merchant operations unavailable."; }
    }
    $("merchant-application-form").onsubmit=e=>{
        e.preventDefault();
        const manager=$("merchant-manager").value.trim(),name=$("merchant-name").value.trim(),reason=$("merchant-reason").value.trim();
        if (!uuid.test(manager) || !name || !reason) return;
        review("/v1/admin/merchant-applications",{id:crypto.randomUUID(),manager,name,reason},[manager,name,reason].join(" · "));
    };
    $("merchant-policy-form").onsubmit=e=>{
        e.preventDefault();
        const dailyOrders=Number($("merchant-orders").value),dailySmallChange=Number($("merchant-small").value),
            reason=$("merchant-policy-reason").value.trim();
        if (!Number.isSafeInteger(dailyOrders) || !Number.isSafeInteger(dailySmallChange) ||
            dailyOrders<1 || dailyOrders>100000 || dailySmallChange<1 || dailySmallChange>dailyOrders || !reason) return;
        review("/v1/admin/merchant-policy",{id:crypto.randomUUID(),dailyOrders,dailySmallChange,reason},
            [dailyOrders,dailySmallChange,reason].join(" · "));
    };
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
