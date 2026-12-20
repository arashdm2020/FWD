export function nativeUnits(value) {
    if (!/^(?:0|[1-9]\d{0,23})(?:\.\d{1,6})?$/.test(value)) return null;
    const [whole,fraction=""]=value.split(".");
    const amount=BigInt(whole)*1000000n+BigInt(fraction.padEnd(6,"0"));
    return amount>0n && amount<10n**30n?amount.toString():null;
}
function formatNative(value) {
    if (!/^\d+$/.test(value)) return "Unavailable";
    const n=BigInt(value);
    return (n/1000000n).toString()+"."+(n%1000000n).toString().padStart(6,"0");
}
export function createCryptoDeposits({request,language=()=>"en"}) {
    const tr=(en,fa)=>language()==="fa"?fa:en;
    const $=id=>document.getElementById(id);
    let epoch=0,actor="",pending=null,order=null,busy=false;
    const storage=()=>"fwd.crypto.pending."+actor;
    function clear() {
        epoch++;actor="";pending=null;order=null;busy=false;
        $("crypto-section").hidden=true;$("crypto-order").hidden=true;
        $("crypto-form").reset();$("crypto-claim-form").reset();
        $("crypto-details").textContent="";$("crypto-status").textContent="";
        if ($("crypto-dialog").open) $("crypto-dialog").close();
    }
    function open(profile) {
        clear();actor=profile.id;$("crypto-section").hidden=false;
        try {
            const saved=JSON.parse(sessionStorage.getItem(storage())||"null");
            if (saved && /^[1-9]\d{0,29}$/.test(saved.native) && /^[a-zA-Z0-9-]{36}$/.test(saved.key)) {
                pending={...saved,submitted:true};$("crypto-summary").textContent=tr('Recover existing deposit quote','بازیابی پیشنهاد واریز قبلی');
                $("crypto-cancel").hidden=true;$("crypto-dialog").showModal();
            }
        } catch { $("crypto-status").textContent=tr('Request recovery unavailable.','بازیابی درخواست در دسترس نیست.'); }
    }
    $("crypto-form").onsubmit=e=>{
        e.preventDefault();if (!actor || pending || busy || order) return;
        const native=nativeUnits($("crypto-amount").value.trim());if (!native) return;
        pending={native,key:crypto.randomUUID()};
        $("crypto-summary").textContent=tr('Create TRON USDT deposit quote · ','ایجاد پیشنهاد واریز تتر ترون · ')+$("crypto-amount").value;
        $("crypto-cancel").hidden=false;$("crypto-dialog").showModal();
    };
    function cancel() {
        if (busy || pending?.submitted) return;
        pending=null;$("crypto-dialog").close();
    }
    $("crypto-cancel").onclick=cancel;
    $("crypto-dialog").addEventListener("cancel",e=>{e.preventDefault();cancel();});
    $("crypto-confirm").onclick=async()=>{
        if (!pending || busy) return;
        const current=epoch;
        try { sessionStorage.setItem(storage(),JSON.stringify({native:pending.native,key:pending.key})); }
        catch { $("crypto-summary").textContent=tr('Request recovery unavailable.','بازیابی درخواست در دسترس نیست.');return; }
        pending.submitted=true;busy=true;$("crypto-cancel").hidden=true;
        try {
            const response=await request("/v1/treasury/crypto/orders",{method:"POST",
                headers:{"Content-Type":"application/json","Idempotency-Key":pending.key},
                body:JSON.stringify({nativeAmount:pending.native})});
            if (current!==epoch) return;
            if (response.ok && response.data?.id) {
                order=response.data;pending=null;$("crypto-dialog").close();
                const expired=Date.parse(order.expiresAt)<=Date.now();
                $("crypto-details").textContent=[expired?tr('Quote expired. Do not send funds.','مهلت پیشنهاد تمام شده است. وجهی ارسال نکنید.'):tr('Send only TRON USDT to this address','فقط تتر شبکه ترون را به این آدرس ارسال کنید'),
                    formatNative(order.nativeAmount)+" USDT",order.destination,tr('Token contract ','قرارداد توکن ')+order.contract,tr('Expires ','انقضا ')+new Date(order.expiresAt).toLocaleString()].join(" · ");
                $("crypto-order").hidden=false;$("crypto-status").textContent=tr('Submit the transaction ID for verification.','شناسه تراکنش را برای بررسی وارد کنید.');
            } else if ([400,403,422,503].includes(response.status)) {
                sessionStorage.removeItem(storage());pending=null;$("crypto-dialog").close();
                $("crypto-status").textContent=tr('Deposit route unavailable or request rejected.','مسیر واریز در دسترس نیست یا درخواست رد شده است.');
            } else $("crypto-summary").textContent=tr('Outcome unknown. Retry the same quote.','نتیجه نامشخص است. همان پیشنهاد را برای بازیابی تکرار کنید.');
        } catch { if (current===epoch) $("crypto-summary").textContent=tr('Outcome unknown. Retry the same quote.','نتیجه نامشخص است. همان پیشنهاد را برای بازیابی تکرار کنید.'); }
        finally { if (current===epoch) busy=false; }
    };
    $("crypto-claim-form").onsubmit=async e=>{
        e.preventDefault();if (!order || busy) return;
        const txid=$("crypto-txid").value.trim();if (!/^[0-9a-f]{64}$/.test(txid)) return;
        const current=epoch;busy=true;
        try {
            const response=await request("/v1/treasury/crypto/orders/"+order.id+"/claim",{method:"POST",
                headers:{"Content-Type":"application/json"},body:JSON.stringify({txid})});
            if (current!==epoch) return;
            if (response.ok) {
                sessionStorage.removeItem(storage());order=null;$("crypto-order").hidden=true;$("crypto-claim-form").reset();
                $("crypto-status").textContent=tr('Claim recorded. Awaiting network verification.','درخواست ثبت شد و در انتظار تأیید شبکه است.');
            } else $("crypto-status").textContent=tr('Claim rejected or unavailable. Retry with the same transaction ID.','درخواست رد شد یا سرویس در دسترس نیست. همان شناسه تراکنش را دوباره ارسال کنید.');
        } catch { if (current===epoch) $("crypto-status").textContent=tr('Outcome unknown. Retry with the same transaction ID.','نتیجه نامشخص است. همان شناسه تراکنش را دوباره ارسال کنید.'); }
        finally { if (current===epoch) busy=false; }
    };
    return {open,clear};
}
