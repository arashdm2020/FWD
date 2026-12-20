export function createMerchantCredentials({request}) {
    const $=id=>document.getElementById(id);
    let epoch=0,pending=null,busy=false;
    function hideSecret() {
        $("credential-secret").textContent="";
        $("credential-secret-panel").hidden=true;
    }
    function clear() {
        epoch++;pending=null;busy=false;hideSecret();
        $("merchant-credentials").hidden=true;
        $("merchant-service").replaceChildren();$("merchant-credential-list").replaceChildren();
        $("merchant-credential-form").reset();$("credential-status").textContent="";
        if ($("credential-dialog").open) $("credential-dialog").close();
    }
    function endpoint(service) { return "/v1/merchant/services/"+service+"/credentials"; }
    async function refresh(current=epoch) {
        const service=$("merchant-service").value;
        if (!service) return;
        const result=await request(endpoint(service));
        if (current!==epoch || service!==$("merchant-service").value || !result.ok || !Array.isArray(result.data)) return;
        $("merchant-credential-list").replaceChildren(...result.data.map(item=>{
            const card=document.createElement("article");card.className="transaction";
            const label=document.createElement("p");
            label.textContent=[item.label,item.id,item.revoked_at?"Revoked":"Active",(item.permissions||[]).join(", ")].join(" · ");
            card.append(label);
            if (!item.revoked_at) for (const action of ["rotate","revoke"]) {
                const button=document.createElement("button");button.type="button";button.className="secondary";
                button.textContent=action==="rotate"?"Rotate":"Revoke";
                button.onclick=()=>review(service,{action,oldId:item.id,
                    ...(action==="rotate"?{label:item.label,permissions:item.permissions}:{})},button.textContent+" · "+item.label);
                card.append(button);
            }
            return card;
        }));
    }
    async function open() {
        clear();const current=epoch;
        try {
            const result=await request("/v1/account/merchant-services");
            if (current!==epoch || !result.ok || !Array.isArray(result.data) || !result.data.length) return;
            $("merchant-service").replaceChildren(...result.data.map(s=>new Option(s.name,s.id)));
            $("merchant-credentials").hidden=false;
            await refresh(current);
        } catch { if (current===epoch) $("credential-status").textContent="Service unavailable."; }
    }
    function review(service,body,summary) {
        if (pending || busy) return;
        hideSecret();
        pending={service,body:{...body,requestId:crypto.randomUUID()},submitted:false};
        $("credential-summary").textContent=summary;
        $("credential-confirm").textContent="Confirm";$("credential-cancel").hidden=false;
        $("credential-dialog").showModal();
    }
    $("merchant-service").onchange=()=>{
        hideSecret();refresh().catch(()=>{$("credential-status").textContent="Service unavailable.";});
    };
    $("merchant-credential-form").onsubmit=e=>{
        e.preventDefault();
        const label=$("credential-label").value.trim();
        const permissions=Array.from($("credential-permissions").selectedOptions,x=>x.value);
        if (!label || !permissions.length || !$("merchant-service").value) return;
        review($("merchant-service").value,{action:"create",label,permissions},"Create · "+label+" · "+permissions.join(", "));
    };
    function cancel() {
        if (busy || pending?.submitted) return;
        pending=null;$("credential-dialog").close();
    }
    $("credential-cancel").onclick=cancel;
    $("credential-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("credential-confirm").onclick=async()=>{
        if (!pending || busy) return;
        const current=epoch;busy=true;pending.submitted=true;$("credential-cancel").hidden=true;
        try {
            const result=await request(endpoint(pending.service),{method:"POST",
                headers:{"Content-Type":"application/json"},body:JSON.stringify(pending.body)});
            if (current!==epoch) return;
            if (result.ok || [400,401,403,404,409,422].includes(result.status)) {
                pending=null;$("credential-dialog").close();$("merchant-credential-form").reset();
                if (result.ok && result.data?.token) {
                    $("credential-secret").textContent=result.data.token;$("credential-secret-panel").hidden=false;
                }
                $("credential-status").textContent=!result.ok?"Action rejected.":result.data?.replayed?
                    "Action already recorded. Rotate the credential if its token was lost.":"Action recorded.";
                await refresh(current);
            } else $("credential-summary").textContent="Outcome unknown. Retry the same action.";
        } catch { if (current===epoch && pending) $("credential-summary").textContent="Outcome unknown. Retry the same action."; }
        finally { if (current===epoch) {busy=false;$("credential-confirm").textContent=pending?"Retry same action":"Confirm";} }
    };
    $("credential-hide").onclick=hideSecret;
    return {open,clear};
}
