function units(value) {
    if (!/^(?:0|[1-9]\d{0,12})(?:\.\d{1,6})?$/.test(value)) return null;
    const [a,b=""]=value.split(".");
    const n=BigInt(a)*1000000n+BigInt(b.padEnd(6,"0"));
    return n>0n?n.toString():null;
}
function display(value) {
    if (!/^\d+$/.test(value||"")) return "Unavailable";
    const n=BigInt(value);return (n/1000000n).toString()+"."+(n%1000000n).toString().padStart(6,"0");
}
export function createPayouts({request,verifyPayout,language=()=>"en"}) {
    const tr=(en,fa)=>language()==="fa"?fa:en;
    const $=id=>document.getElementById(id);
    const statusText=value=>{const names={preview:"پیش‌نمایش",reserved:"رزرو‌شده",pending:"در انتظار",completed:"تکمیل‌شده",rejected:"ردشده",cancelled:"لغوشده",canceled:"لغوشده",failed:"ناموفق",unknown:"نامشخص",uncertain:"نامشخص"};return language()==="fa"?(names[String(value).toLowerCase()]||value):value;};
    let epoch=0,actor="",pending=null,quote=null,busy=false;
    const storage=()=>"fwd.payout.pending."+actor;
    function clear() {
        epoch++;actor="";pending=null;quote=null;busy=false;
        $("payout-section").hidden=true;$("payout-details").hidden=true;$("payout-form").reset();updateRail();
        $("irr-withdrawals-list").replaceChildren();
        $("payout-summary").textContent="";$("payout-status").textContent="";
        if ($("payout-dialog").open) $("payout-dialog").close();
    }
    function dialog(action,body,summary) {
        if (pending || busy) return;
        pending={action,body,submitted:false};$("payout-dialog-summary").textContent=summary;
        $("payout-cancel").hidden=false;$("payout-dialog").showModal();
    }
    async function refreshBankRequests() {
        const current=epoch;
        try {
            const r=await request("/v1/wallet/irr-withdrawals");
            if (current!==epoch || !r.ok || !Array.isArray(r.data?.items)) return;
            $("irr-withdrawals-list").replaceChildren(...r.data.items.map(item=>{
                const card=document.createElement("article");card.className="transaction";
                const label=document.createElement("p");label.textContent=[item.id,statusText(item.status),display(item.grossUnits)+" USD",item.rial+" IRR"].join(" · ");card.append(label);
                if (item.canCancel) {
                    const b=document.createElement("button");b.type="button";b.className="secondary";b.textContent=tr('Cancel request','لغو درخواست');
                    b.onclick=()=>dialog("cancel",{id:item.id,rail:"bank"},tr('Cancel this IRR withdrawal?','این درخواست برداشت ریالی لغو شود؟'));card.append(b);
                }
                return card;
            }));
        } catch { if (current===epoch) $("payout-status").textContent=tr('Withdrawal history unavailable.','سوابق برداشت در دسترس نیست.'); }
    }
    $("irr-withdrawals-refresh").onclick=refreshBankRequests;
    function open(profile) {
        clear();actor=profile.id;$("payout-section").hidden=false;refreshBankRequests();
        try {
            const saved=JSON.parse(sessionStorage.getItem(storage())||"null");
            if (saved && saved.rail==="bank" && units(saved.amount) && /^[a-zA-Z0-9-]{36}$/.test(saved.key)) {
                $("payout-rail").value="bank";updateRail();$("payout-amount").value=saved.amount;
                $("payout-status").textContent=tr('Re-enter the beneficiary IBAN to recover the same request.','برای بازیابی همان درخواست، شماره شبای مقصد را دوباره وارد کنید.');
            } else if (saved && units(saved.amount) && typeof saved.destination==="string" && /^[a-zA-Z0-9-]{36}$/.test(saved.key)) {
                dialog("preview",saved,tr('Recover existing withdrawal quote','بازیابی پیشنهاد برداشت قبلی'));pending.submitted=true;$("payout-cancel").hidden=true;
            }
        } catch { $("payout-status").textContent=tr('Request recovery unavailable.','بازیابی درخواست در دسترس نیست.'); }
    }
    function updateRail() {
        const bank=$("payout-rail").value==="bank";
        $("payout-destination-label").textContent=bank?tr('Beneficiary IBAN','شماره شبای مقصد'):tr('TRON destination address','آدرس مقصد ترون');
        $("payout-destination").maxLength=bank?26:34;
    }
    $("payout-rail").onchange=()=>{$("payout-destination").value="";updateRail();};
    $("payout-form").onsubmit=e=>{
        e.preventDefault();if (!actor || quote) return;
        const amount=$("payout-amount").value.trim(),destination=$("payout-destination").value.trim();
        const rail=$("payout-rail").value;
        if (!units(amount) || !(rail==="bank"?/^IR[0-9]{24}$/.test(destination):/^T[1-9A-HJ-NP-Za-km-z]{33}$/.test(destination))) return;
        let key=crypto.randomUUID();
        try {
            const saved=JSON.parse(sessionStorage.getItem(storage())||"null");
            if (rail==="bank" && saved?.rail==="bank") {
                if (saved.amount!==amount) { $("payout-status").textContent=tr('Recover the previous bank request first.','ابتدا درخواست بانکی قبلی را بازیابی کنید.');return; }
                key=saved.key;
            }
        } catch { $("payout-status").textContent=tr('Request recovery unavailable.','بازیابی درخواست در دسترس نیست.');return; }
        dialog("preview",{amount,destination,rail,key},tr('Quote withdrawal · ','پیشنهاد برداشت · ')+amount+" USD · "+destination);
    };
    $("payout-accept").onclick=()=>quote && dialog("confirm",{id:quote.id},tr('Reserve ','رزرو ')+display(quote.grossUnits)+" USD");
    $("payout-release").onclick=()=>quote && dialog("cancel",{id:quote.id},tr('Cancel withdrawal request','لغو درخواست برداشت'));
    function cancel() {
        if (busy || pending?.submitted) return;
        pending=null;$("payout-dialog").close();
    }
    $("payout-cancel").onclick=cancel;$("payout-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("payout-confirm").onclick=async()=>{
        if (!pending || busy) return;
        const current=epoch;busy=true;pending.submitted=true;$("payout-cancel").hidden=true;
        const {action,body}=pending;
        try {
            let path,headers={"Content-Type":"application/json"},payload;
            if (action==="preview") {
                const bank=body.rail==="bank";
                sessionStorage.setItem(storage(),JSON.stringify(bank?{rail:"bank",amount:body.amount,key:body.key}:body));
                path=bank?"/v1/treasury/irr-withdrawals/preview":"/v1/treasury/payouts/preview";
                headers["Idempotency-Key"]=body.key;
                payload=bank?{amount:body.amount,iban:body.destination}:{amount:body.amount,destination:body.destination};
            } else {
                path=(body.rail==="bank" || quote?.rateSource?"/v1/treasury/irr-withdrawals/":"/v1/treasury/payouts/")+body.id+"/"+action;payload={};
            }
            if (action==="confirm" && !await verifyPayout(body.id)) {
                pending=null;$("payout-dialog").close();$("payout-status").textContent=tr('Passkey verification required.','تأیید با کلید عبور لازم است.');return;
            }
            const result=await request(path,{method:"POST",headers,body:JSON.stringify(payload)});
            if (current!==epoch) return;
            if (result.ok && result.data?.id) {
                pending=null;$("payout-dialog").close();
                if (action==="preview") {
                    quote=result.data;$("payout-details").hidden=false;
                    $("payout-summary").textContent=[tr('Total ','کل ')+display(quote.grossUnits)+" USD",tr('Fee ','کارمزد ')+display(quote.feeUnits)+" USD",
                        ...(quote.rateSource?[tr('Rate ','نرخ ')+quote.rate+tr(' IRR/USD (',' ریال/دلار (')+quote.rateSource+")",tr('Receive ','دریافتی ')+quote.rial+" IRR"]:
                        [tr('Network fee cap ','سقف کارمزد شبکه ')+display(quote.networkFeeUnits)+" USD"]),tr('Destination ','مقصد ')+quote.destination,
                        tr('Expires ','انقضا ')+new Date(quote.expiresAt).toLocaleString()].join(" · ");
                    $("payout-accept").hidden=quote.status!=="preview";
                    $("payout-release").hidden=!["preview","reserved"].includes(quote.status);
                    $("payout-status").textContent=tr('Status: ','وضعیت: ')+statusText(quote.status);
                } else {
                    $("payout-status").textContent=tr('Status: ','وضعیت: ')+statusText(result.data.status);
                    $("payout-accept").hidden=true;
                    if ((quote?.rateSource || body.rail==="bank")) {
                        if (action==="confirm" && result.data.status==="reserved") {
                            sessionStorage.removeItem(storage());quote=null;$("payout-details").hidden=true;
                            $("payout-form").reset();updateRail();
                        }
                        refreshBankRequests();
                    }
                    if (action==="cancel") {
                        quote=null;$("payout-details").hidden=true;sessionStorage.removeItem(storage());
                    }
                }
            } else if ([400,401,403,404,409,422,503].includes(result.status)) {
                // A failed confirm or cancel retains the quote for recovery.
                if (action==="preview" && result.status!==503) sessionStorage.removeItem(storage());
                pending=null;$("payout-dialog").close();$("payout-status").textContent=tr('Request rejected or route unavailable.','درخواست رد شده یا مسیر در دسترس نیست.');
            } else $("payout-dialog-summary").textContent=tr('Outcome unknown. Retry the same action.','نتیجه نامشخص است. همین عملیات را برای بازیابی تکرار کنید.');
        } catch { if (current===epoch) $("payout-dialog-summary").textContent=tr('Outcome unknown. Retry the same action.','نتیجه نامشخص است. همین عملیات را برای بازیابی تکرار کنید.'); }
        finally { if (current===epoch) busy=false; }
    };
    return {clear,open};
}
