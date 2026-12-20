export function createFinancialPolicy({request}) {
    const $=id=>document.getElementById(id);
    let epoch=0, current=null, pending=null, busy=false;
    const valid=s=>/^(0|[1-9][0-9]{0,18})$/.test(s) && BigInt(s)<=9223372036854775807n;
    function clear() {
        epoch++;current=null;pending=null;busy=false;
        $("financial-policy").hidden=true;$("financial-policy-form").reset();
        $("financial-policy-proposals").replaceChildren();
        if ($("financial-policy-dialog").open) $("financial-policy-dialog").close();
    }
    function review(path,body,summary) {
        if (pending || busy) return;
        pending={path,body,submitted:false};
        $("financial-policy-summary").textContent=summary;
        $("financial-policy-cancel").hidden=false;
        $("financial-policy-confirm").textContent="Confirm";
        $("financial-policy-dialog").showModal();
    }
    async function refresh() {
        const generation=epoch;
        try {
            const response=await request("/v1/admin/financial-policy");
            if (generation!==epoch || !response.ok || !response.data?.financial) return;
            current=response.data;
            $("financial-policy").hidden=false;
            $("financial-policy-form").hidden=!current.canManage;
            const f=current.financial;
            $("financial-policy-current").textContent="Financial v"+f.version+" · Voucher v"+(current.voucher?.version ?? 0)+
                " · Transfer 1% / VIP 0.1% · Limits in USD micro-units";
            $("policy-issue").value=f.issuanceUnits;
            $("policy-withdraw").value=f.withdrawalUnits;
            $("policy-verified").value=f.verifiedWithdrawalUnits;
            const v=current.voucher;
            $("policy-num").value=v?.fxNumerator ?? "";
            $("policy-den").value=v?.fxDenominator ?? "";
            const date=v?.fxNumerator && v?.quote_until ? new Date(v.quote_until) : null;
            $("policy-until").value=date && Number.isFinite(date.getTime())
                ? new Date(date.getTime()-date.getTimezoneOffset()*60000).toISOString().slice(0,16) : "";
            $("financial-policy-proposals").replaceChildren(...current.proposals.map(p=>{
                const card=document.createElement("article");card.className="transaction";
                const label=document.createElement("p");
                label.textContent=[p.id,p.reason,"Issuance "+p.issuance,"Withdrawal "+p.withdrawal,
                    "Verified "+p.verified_withdrawal,p.decision?(p.decision.approved?"Approved":"Rejected"):"Pending"].join(" · ");
                card.append(label);
                if (current.canManage && !p.decision) for (const approved of [true,false]) {
                    const button=document.createElement("button");button.type="button";button.className="secondary";
                    button.textContent=approved?"Approve":"Reject";
                    button.onclick=()=>review("/v1/admin/financial-policy/"+p.id+"/decision",{approved},
                        button.textContent+" · "+label.textContent);
                    card.append(button);
                }
                return card;
            }));
        } catch { /* Existing state remains visible for retry. */ }
    }
    $("financial-policy-form").onsubmit=e=>{
        e.preventDefault();
        if (!current) return;
        const issuanceUnits=$("policy-issue").value, withdrawalUnits=$("policy-withdraw").value,
            verifiedWithdrawalUnits=$("policy-verified").value, fxNumerator=$("policy-num").value,
            fxDenominator=$("policy-den").value, until=$("policy-until").value, reason=$("policy-reason").value.trim();
        if (![issuanceUnits,withdrawalUnits,verifiedWithdrawalUnits].every(valid) || !reason ||
            ((fxNumerator || fxDenominator || until) && (!valid(fxNumerator) || !valid(fxDenominator) ||
              fxNumerator==="0" || fxDenominator==="0" || !until || !Number.isFinite(Date.parse(until))))) return;
        const body={id:crypto.randomUUID(),financialVersion:current.financial.version,
            voucherVersion:current.voucher?.version ?? 0,issuanceUnits,withdrawalUnits,verifiedWithdrawalUnits,reason};
        if (until) Object.assign(body,{fxNumerator,fxDenominator,fxUntil:new Date(until).toISOString()});
        review("/v1/admin/financial-policy",body,JSON.stringify(body));
    };
    function cancel() {
        if (busy || pending?.submitted) return;
        pending=null;$("financial-policy-dialog").close();
    }
    $("financial-policy-cancel").onclick=cancel;
    $("financial-policy-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("financial-policy-confirm").onclick=async()=>{
        if (!pending || busy) return;
        const generation=epoch;busy=true;pending.submitted=true;$("financial-policy-cancel").hidden=true;
        try {
            const response=await request(pending.path,{method:"POST",headers:{"Content-Type":"application/json"},
                body:JSON.stringify(pending.body)});
            if (generation!==epoch) return;
            if (response.ok || [400,401,403,404,409,422].includes(response.status)) {
                pending=null;$("financial-policy-dialog").close();
                $("financial-policy-current").textContent=response.ok?"Decision recorded.":"Policy action rejected.";
                await refresh();
            } else $("financial-policy-summary").textContent="Outcome unknown. Retry the same action.";
        } catch { if (generation===epoch) $("financial-policy-summary").textContent="Outcome unknown. Retry the same action."; }
        finally { if (generation===epoch) {busy=false;$("financial-policy-confirm").textContent=pending?.submitted?"Retry":"Confirm";} }
    };
    return {clear,open(){clear();return refresh();}};
}
