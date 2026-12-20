export function createWalletPayoutReview({request}) {
    const $=id=>document.getElementById(id);
    let epoch=0,pending=null,busy=false;
    function clear() {
        epoch++;pending=null;busy=false;$("wallet-payout-review").hidden=true;
        $("wallet-review-items").replaceChildren();$("wallet-review-status").textContent="";
        if ($("wallet-review-dialog").open) $("wallet-review-dialog").close();
    }
    function confirm(path,body,summary) {
        if (pending || busy) return;
        pending={path,body,submitted:false};$("wallet-review-summary").textContent=summary;
        $("wallet-review-cancel").hidden=false;$("wallet-review-dialog").showModal();
    }
    function field(card,placeholder,pattern) {
        const input=document.createElement("input");input.placeholder=placeholder;input.setAttribute("aria-label",placeholder);
        input.pattern=pattern;card.append(input);return input;
    }
    async function refresh() {
        const current=epoch;
        try {
            const [r,bank]=await Promise.all([request("/v1/treasury/wallet-payouts"),request("/v1/treasury/irr-withdrawals")]);
            if (current!==epoch) return;
            const tronItems=r.ok && Array.isArray(r.data?.items)?r.data.items:[];
            const bankItems=bank.ok && Array.isArray(bank.data?.items)?bank.data.items:[];
            if (!r.ok && !bank.ok) return;
            $("wallet-payout-review").hidden=false;
            const cards=tronItems.map(item=>{
                const card=document.createElement("article");card.className="transaction";
                const label=document.createElement("p");label.textContent=[item.id,item.status,item.contract,
                    item.nativeAmount+" native units",item.destination,"Source "+item.source,"Gas cap "+item.maxNativeFee].join(" · ");card.append(label);
                const base="/v1/treasury/wallet-payouts/"+item.id;
                if (item.canBegin) {
                    const b=document.createElement("button");b.type="button";b.className="secondary";b.textContent="Record dispatch intent";
                    b.onclick=()=>confirm(base+"/begin",{},"Record intent? Send externally only after a fresh response.");
                    card.append(b);
                }
                if (item.canDecide) {
                    const hash=field(card,"Verified transaction hash","[0-9a-f]{64}");
                    const fee=field(card,"Actual TRX fee in native units","[0-9]+");
                    const proof=field(card,"Independent evidence reference","[A-Za-z0-9._:-]{1,100}");
                    for (const confirmed of [true,false]) {
                        const b=document.createElement("button");b.type="button";b.className="secondary";
                        b.textContent=confirmed?"Confirm finalized transfer":"Confirm final failure";
                        b.onclick=()=>{
                            if ((confirmed && !/^[0-9a-f]{64}$/.test(hash.value)) ||
                                (hash.value && !/^[0-9a-f]{64}$/.test(hash.value)) ||
                                !/^(0|[1-9][0-9]{0,29})$/.test(fee.value) || !/^[A-Za-z0-9._:-]{1,100}$/.test(proof.value)) return;
                            confirm(base+"/decide",{confirmed,txHash:hash.value,nativeFee:fee.value,evidence:proof.value},
                                b.textContent+" · "+item.id+" · "+proof.value);
                        };card.append(b);
                    }
                }
                return card;
            });
            for (const item of bankItems) {
                const card=document.createElement("article");card.className="transaction";
                const label=document.createElement("p");
                label.textContent=["IRR withdrawal",item.id,item.status,item.rial+" IRR","IBAN "+item.destination].join(" · ");card.append(label);
                const base="/v1/treasury/irr-withdrawals/"+item.id;
                if (item.canReview) {
                    const evidence=field(card,"Beneficiary verification reference","[A-Za-z0-9._:-]{1,100}");
                    for (const confirmed of [true,false]) {
                        const b=document.createElement("button");b.type="button";b.className="secondary";
                        b.textContent=confirmed?"Approve verified beneficiary":"Reject request";
                        b.onclick=()=>{if (/^[A-Za-z0-9._:-]{1,100}$/.test(evidence.value))
                            confirm(base+"/review",{confirmed,evidence:evidence.value},b.textContent+" · "+item.id);};card.append(b);
                    }
                }
                if (item.canBegin) {
                    const b=document.createElement("button");b.type="button";b.className="secondary";b.textContent="Record bank dispatch intent";
                    b.onclick=()=>confirm(base+"/begin",{},"Record intent? Send the exact amount to the verified IBAN once outside FWD.");card.append(b);
                }
                if (item.canDecide) {
                    const reference=field(card,"Verified bank transaction reference","[A-Z0-9._:-]{1,100}");
                    const evidence=field(card,"Independent bank evidence reference","[A-Za-z0-9._:-]{1,100}");
                    for (const confirmed of [true,false]) {
                        const b=document.createElement("button");b.type="button";b.className="secondary";
                        b.textContent=confirmed?"Confirm verified payment":"Confirm definitive non-payment";
                        b.onclick=()=>{
                            if ((confirmed && !/^[A-Z0-9._:-]{1,100}$/.test(reference.value)) ||
                                !/^[A-Za-z0-9._:-]{1,100}$/.test(evidence.value)) return;
                            confirm(base+"/decide",{confirmed,bankReference:confirmed?reference.value:"",evidence:evidence.value},
                                b.textContent+" · "+item.id);
                        };card.append(b);
                    }
                }
                cards.push(card);
            }
            $("wallet-review-items").replaceChildren(...cards);
        } catch {if (current===epoch) $("wallet-review-status").textContent="Queue unavailable.";}
    }
    function cancel() {if (busy || pending?.submitted) return;pending=null;$("wallet-review-dialog").close();}
    $("wallet-review-refresh").onclick=refresh;$("wallet-review-cancel").onclick=cancel;
    $("wallet-review-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("wallet-review-confirm").onclick=async()=>{
        if (!pending || busy) return;
        const current=epoch;busy=true;pending.submitted=true;$("wallet-review-cancel").hidden=true;
        try {
            const r=await request(pending.path,{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(pending.body)});
            if (current!==epoch) return;
            if (r.ok) {
                pending=null;$("wallet-review-dialog").close();
                $("wallet-review-status").textContent=r.data.newIntent
                    ? "Fresh intent recorded. Verify the destination and send once externally."
                    : "Recorded. Never resend an existing intent. Status: "+(r.data.status||"unknown");
                await refresh();
            } else if ([400,401,403,404,409,422].includes(r.status)) {
                pending=null;$("wallet-review-dialog").close();$("wallet-review-status").textContent="Action rejected.";
            } else $("wallet-review-summary").textContent="Outcome unknown. Retry this same action.";
        } catch {if (current===epoch) $("wallet-review-summary").textContent="Outcome unknown. Retry this same action.";}
        finally {if (current===epoch) busy=false;}
    };
    return {clear,open:refresh};
}
