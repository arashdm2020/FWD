export function createVoucherReview({request}) {
    const $=id=>document.getElementById(id);
    let epoch=0,pending=null,busy=false;
    function clear() {
        epoch++;pending=null;busy=false;$("voucher-review-section").hidden=true;
        $("voucher-review-form").reset();$("voucher-review-items").replaceChildren();$("voucher-review-status").textContent="";
        if ($("voucher-review-dialog").open) $("voucher-review-dialog").close();
    }
    async function open() {
        const current=epoch;
        try {
            const r=await request("/v1/admin/voucher-reviews");
            if (current!==epoch || !r.ok || !r.data?.classes?.length) return;
            $("voucher-review-section").hidden=false;
            $("voucher-review-class").replaceChildren(...r.data.classes.map(c=>new Option(c,c)));
            $("voucher-review-items").replaceChildren(...r.data.items.map(item=>{
                const card=document.createElement("article");card.className="transaction";
                card.textContent=[item.voucherId,item.class,item.blocked?"Blocked":"Released",item.reason,item.due].join(" · ");return card;
            }));
        } catch {if (current===epoch) $("voucher-review-status").textContent="Review queue unavailable.";}
    }
    $("voucher-review-form").onsubmit=e=>{
        e.preventDefault();if (pending || busy) return;
        const id=$("voucher-review-id").value.trim(),due=new Date($("voucher-review-due").value);
        const evidence=$("voucher-review-evidence").value.trim(),reason=$("voucher-review-reason").value.trim();
        if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(id) ||
            !/^[A-Za-z0-9._:-]{1,100}$/.test(evidence) || !reason || !Number.isFinite(due.getTime()) || due<=new Date()) return;
        const blocked=$("voucher-review-action").value==="block",cl=$("voucher-review-class").value;
        pending={id:crypto.randomUUID(),voucherId:id,blocked,class:cl,evidence,reason,due:due.toISOString()};
        $("voucher-review-summary").textContent=[blocked?"Block":"Release",id,cl,evidence,reason].join(" · ");
        $("voucher-review-cancel").hidden=false;$("voucher-review-dialog").showModal();
    };
    function cancel() {if (busy || pending?.submitted) return;pending=null;$("voucher-review-dialog").close();}
    $("voucher-review-cancel").onclick=cancel;
    $("voucher-review-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("voucher-review-confirm").onclick=async()=>{
        if (!pending || busy) return;
        const current=epoch;busy=true;const {submitted,...body}=pending;pending.submitted=true;$("voucher-review-cancel").hidden=true;
        try {
            const r=await request("/v1/admin/voucher-reviews",{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(body)});
            if (current!==epoch) return;
            if (r.ok || [400,401,403,404,409,422].includes(r.status)) {
                pending=null;$("voucher-review-dialog").close();$("voucher-review-status").textContent=r.ok?"Recorded.":"Action rejected.";
                if (r.ok) {$("voucher-review-form").reset();await open();}
            } else $("voucher-review-summary").textContent="Outcome unknown. Retry the same action.";
        } catch {if (current===epoch) $("voucher-review-summary").textContent="Outcome unknown. Retry the same action.";}
        finally {if (current===epoch) busy=false;}
    };
    return {clear,open};
}
