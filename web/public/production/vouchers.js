// Commands use a stable idempotency key until the outcome is known.
export function createVouchers({ request, language, onExpired }) {
    const $ = id => document.getElementById(id);
    let actor = "", pending = null, busy = false, epoch = 0;
    const labels = {
        en: { title: "Vouchers", refresh: "Refresh vouchers", empty: "No vouchers", review: "Review action",
            confirm: "Confirm action", retry: "Recover result", cancel: "Cancel", unknown: "Outcome unknown. Recover using the same request.",
            failed: "Action rejected or unavailable.", done: "Action completed", loading: "Loading…", choose: "Select voucher",
            reveal: "Reveal code", stepup: "Strong verification required to reveal the code.", send: "Transfer", recipient: "Recipient username", source: "Fee source", issue: "Issue", redeem: "Redeem", freeze: "Freeze", refund: "Expiry refund", split: "Split", claim: "Claim",
            cancelVoucher: "Cancel issuance", codeLost: "Issuance already completed. Code was shown once. Cancel and reissue if it was lost.", amount: "Amount", currency: "Currency", code: "Voucher code", weights: "Split weights (e.g. 1,1)" },
        fa: { title: "ووچرها", refresh: "به‌روزرسانی", empty: "ووچری موجود نیست", review: "بررسی عملیات",
            confirm: "تأیید عملیات", retry: "بازیابی نتیجه", cancel: "انصراف", unknown: "نتیجه نامشخص است. همین درخواست را بازیابی کنید.",
            failed: "عملیات رد شد یا در دسترس نیست.", done: "عملیات انجام شد", loading: "در حال دریافت…", choose: "انتخاب ووچر",
            reveal: "نمایش کد", stepup: "برای نمایش کد تأیید هویت قوی لازم است.", send: "انتقال", recipient: "نام کاربری گیرنده", source: "منبع کارمزد", issue: "صدور", redeem: "بازخرید", freeze: "انجماد", refund: "درخواست استرداد", split: "تقسیم", claim: "ادعا",
            cancelVoucher: "لغو صدور", codeLost: "صدور قبلاً انجام شده و کد فقط یک بار نمایش داده می‌شود. در صورت گم شدن، لغو و دوباره صادر کنید.", amount: "مبلغ", currency: "ارز", code: "کد ووچر", weights: "وزن‌ها (مثلاً 1,1)" }
    };
    const t = key => labels[language()][key];
    const actions = ["reveal", "issue", "redeem", "send", "split", "claim", "freeze", "refund", "cancel"];
    let inventory = [], stateFilter = "all";
    const filters=document.createElement("div");filters.className="voucher-filters";$("voucher-list").before(filters);
    function drawInventory() {
        const states=["all",...new Set(inventory.map(v=>v.state).filter(v=>typeof v==="string" && v))];
        if(!states.includes(stateFilter))stateFilter="all";
        const faStates={all:"همه",active:"فعال",issued:"صادرشده",redeemed:"بازخریدشده",expired:"منقضی",cancelled:"لغوشده",canceled:"لغوشده",frozen:"مسدود",claimed:"دریافت‌شده"};
        filters.replaceChildren(...states.map(state=>{const b=document.createElement("button");b.type="button";b.className="secondary";b.classList.toggle("selected",state===stateFilter);b.setAttribute("aria-pressed",String(state===stateFilter));b.textContent=language()==="fa"?(faStates[state.toLowerCase()]||state):(state==="all"?"All":state);b.onclick=()=>{stateFilter=state;drawInventory();};return b;}));
        const rows=inventory.filter(v=>stateFilter==="all"||v.state===stateFilter).map(v=>{
            const row=document.createElement("article");row.className="transaction voucher-card";
            const branding=document.createElement("small");branding.textContent="FWD";
            const amount=document.createElement("strong");amount.textContent=v.amount+" "+v.currency;amount.dir="ltr";
            const details=document.createElement("small");details.textContent=[v.masked,(language()==="fa"?(faStates[String(v.state).toLowerCase()]||v.state):v.state),v.expiresAt?new Date(v.expiresAt).toLocaleDateString(language()):""].filter(Boolean).join(" · ");details.dir="auto";
            const button=document.createElement("button");button.type="button";button.className="secondary";button.textContent=language()==="fa"?"جزئیات":"Details";
            button.onclick=()=>{$("voucher-select").value=v.id;document.dispatchEvent(new CustomEvent("fwd:voucher-details",{detail:{masked:v.masked,amount:v.amount,currency:v.currency,state:v.state,expiresAt:v.expiresAt}}));};
            row.append(branding,amount,details,button);return row;
        });
        if(!rows.length){const empty=document.createElement("p");empty.className="hint";empty.textContent=t("empty");rows.push(empty);}
        $("voucher-list").replaceChildren(...rows);
    }
    function fields() {
        const action = $("voucher-action").value;
        const show = (ids, visible) => ids.forEach(id => { $(id).hidden = !visible; });
        show(["voucher-select-label", "voucher-select"], !["issue", "claim"].includes(action));
        show(["voucher-amount-label", "voucher-amount", "voucher-currency-label", "voucher-currency"], action === "issue");
        show(["voucher-code-label", "voucher-code"], action === "claim");
        show(["voucher-recipient-label", "voucher-recipient", "voucher-source-label", "voucher-source"], action === "send");
        show(["voucher-weights-label", "voucher-weights"], action === "split");
    }
    function hideSecret() {
        $("voucher-secret").textContent = "";
        $("voucher-secret-panel").hidden = true;
    }
    function render() {
        for (const [id, key] of Object.entries({ "voucher-title": "title", "voucher-refresh": "refresh",
            "voucher-review": "review", "voucher-dismiss": "cancel", "voucher-amount-label": "amount",
            "voucher-currency-label": "currency", "voucher-code-label": "code", "voucher-weights-label": "weights",
            "voucher-select-label": "choose", "voucher-recipient-label": "recipient", "voucher-source-label": "source" })) $(id).textContent = t(key);
        const select = $("voucher-action"), selected = select.value;
        select.replaceChildren(...actions.map(a => {
            const option = document.createElement("option");
            option.value = a; option.textContent = t(a === "cancel" ? "cancelVoucher" : a); return option;
        }));
        if (actions.includes(selected)) select.value = selected;
        fields();
        if(actor)drawInventory();
        $("voucher-confirm").textContent = t(pending?.submitted ? "retry" : "confirm");
        $("voucher-dismiss").hidden = Boolean(pending?.submitted);
        for (const id of ["voucher-review", "voucher-confirm", "voucher-dismiss", "voucher-refresh"]) $(id).disabled = busy;
    }
    function clear() {
        hideSecret();
        epoch++; actor = ""; pending = null; busy = false; inventory = []; stateFilter = "all"; filters.replaceChildren();
        $("voucher-section").hidden = true; $("voucher-list").replaceChildren();
        $("voucher-select").replaceChildren(); $("voucher-form").reset();
        if ($("voucher-dialog").open) $("voucher-dialog").close();
    }
    async function refresh() {
        if (!actor || busy) return;
        const current = epoch;
        busy = true; $("voucher-status").textContent = t("loading"); render();
        try {
            const response = await request("/v1/vouchers");
            if (current !== epoch) return;
            if (response.status === 401) return onExpired();
            if (!response.ok || !Array.isArray(response.data)) throw new Error();
            inventory = response.data.filter(v => typeof v.id === "string" && typeof v.amount === "string");
            drawInventory();
            $("voucher-select").replaceChildren(...inventory.map(v => {
                const opt = document.createElement("option"); opt.value = v.id; opt.textContent = v.masked + " · " + v.amount; return opt;
            }));
            $("voucher-status").textContent = inventory.length ? "" : t("empty");
            $("voucher-section").hidden = false;
        } catch { if (current === epoch) $("voucher-status").textContent = t("failed"); }
        finally { if (current === epoch) { busy = false; render(); } }
    }
    async function open(profile) { clear(); actor = profile.id; render(); await refresh(); }
    $("voucher-refresh").addEventListener("click", refresh);
    $("voucher-action").addEventListener("change", fields);
    $("voucher-secret-close").addEventListener("click", hideSecret);
    document.addEventListener("visibilitychange", () => { if (document.hidden) hideSecret(); });
    $("voucher-form").addEventListener("submit", async event => {
        event.preventDefault();
        if (!actor || busy || pending) return;
        const action = $("voucher-action").value;
        const input = { action };
        if (action === "issue") {
            input.amount = $("voucher-amount").value.trim(); input.currency = $("voucher-currency").value; input.kind = "standard";
            if (!/^\d+(?:\.\d{1,6})?$/.test(input.amount)) return;
        } else if (action === "claim") {
            input.code = $("voucher-code").value.trim();
            if (!input.code) return;
        } else {
            input.voucherId = $("voucher-select").value;
            if (!inventory.some(v => v.id === input.voucherId)) return;
            if (action === "reveal") {
                hideSecret(); busy = true; render(); const current = epoch;
                try {
                    const response = await request("/v1/vouchers/reveal", {method:"POST",
                        headers:{"Content-Type":"application/json"}, body:JSON.stringify(input)});
                    if (current !== epoch) return;
                    if (response.status === 401) return onExpired();
                    if (response.ok && typeof response.data?.code === "string") {
                        $("voucher-secret").textContent = response.data.code;
                        $("voucher-secret-panel").hidden = false;
                    } else $("voucher-status").textContent = response.status === 403 ? t("stepup") : t("failed");
                } catch { if (current === epoch) $("voucher-status").textContent = t("failed"); }
                finally { if (current === epoch) { busy=false; render(); } }
                return;
            }
            if (action === "send") {
                const recipient = $("voucher-recipient").value.trim();
                if (!recipient) return;
                busy = true; render();
                const current = epoch;
                try {
                    const response = await request("/v1/vouchers/preview", {method:"POST",
                        headers:{"Content-Type":"application/json"},
                        body:JSON.stringify({voucherId:input.voucherId, recipient, source:$("voucher-source").value})});
                    if (current !== epoch) return;
                    if (response.status === 401) return onExpired();
                    if (!response.ok || !response.data?.id || !response.data?.recipient?.username) throw new Error();
                    const q = response.data;
                    pending = {input:{action:"send", relatedId:q.id},key:crypto.randomUUID(),submitted:false};
                    $("voucher-summary").textContent = [t("send"), q.recipient.username, q.value, q.currency,
                        t("source"), q.source, q.fee, q.net].filter(Boolean).join(" · ");
                    $("voucher-message").textContent = ""; $("voucher-dialog").showModal();
                } catch { if (current === epoch) $("voucher-status").textContent = t("failed"); }
                finally { if (current === epoch) { busy=false; render(); } }
                return;
            }
            if (action === "split") {
                const parts = $("voucher-weights").value.split(",").map(x => x.trim());
                if (parts.length < 2 || parts.length > 10 || parts.some(x => !/^[1-9]\d{0,5}$/.test(x))) return;
                input.weights = parts.map(Number);
            }
        }
        pending = { input, key: crypto.randomUUID(), submitted: false };
        $("voucher-summary").textContent = [t(action === "cancel" ? "cancelVoucher" : action),
            input.amount || "", input.currency || "", input.voucherId || "",
            input.weights?.join(" : ") || ""].filter(Boolean).join(" · ");
        $("voucher-message").textContent = ""; render(); $("voucher-dialog").showModal();
    });
    function dismiss() {
        if (busy || pending?.submitted) return;
        pending = null; $("voucher-dialog").close(); render();
    }
    $("voucher-dismiss").addEventListener("click", dismiss);
    $("voucher-dialog").addEventListener("cancel", e => { e.preventDefault(); dismiss(); });
    $("voucher-confirm").addEventListener("click", async () => {
        if (!pending || busy) return;
        const current = epoch;
        // Never persist bearer codes in browser storage.
        pending.submitted = true; busy = true; render();
        try {
            const result = await request("/v1/vouchers/command", {method:"POST",
                headers:{"Content-Type":"application/json","Idempotency-Key":pending.key}, body:JSON.stringify(pending.input)});
            if (current !== epoch) return;
            if (result.status === 401) return onExpired();
            if (result.ok && result.data?.reference) {
                pending = null; $("voucher-dialog").close(); $("voucher-form").reset();
                $("voucher-status").textContent = t("done"); busy = false; await refresh();
            } else if ([400,403,404,409,422,429].includes(result.status)) {
                pending = null; $("voucher-dialog").close(); $("voucher-status").textContent = t("failed");
            } else $("voucher-message").textContent = t("unknown");
        } catch { if (current === epoch) $("voucher-message").textContent = t("unknown"); }
        finally { if (current === epoch) { busy = false; render(); } }
    });
    return { open, clear, render };
}
