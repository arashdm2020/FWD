// Financial amounts are rendered as server-issued decimal strings.
const money = /^\d+(?:\.\d{1,6})?$/;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const displayAmount = value => {
    const [whole, fraction = ""] = value.split(".");
    if (!fraction || /^0*$/.test(fraction.slice(2))) return whole + "." + fraction.padEnd(2, "0").slice(0, 2);
    return value;
};
const currency = v => v === "USD" || v === "EUR";
const reference = /^TR-[0-9A-HJKMNP-TV-Z]{8}-[0-9A-HJKMNP-TV-Z]{3}-[0-9A-HJKMNP-TV-Z]{2}-[0-9A-HJKMNP-TV-Z]{5}$/;

export function validQuote(q) {
    return q && uuid.test(q.id) && uuid.test(q.recipient?.id) &&
        typeof q.recipient.username === "string" && currency(q.currency) &&
        ["principal", "fee", "total", "net"].every(k => typeof q[k] === "string" && money.test(q[k])) &&
        Number.isFinite(Date.parse(q.expiresAt));
}

export function createWallet({ request, language, onExpired }) {
    const $ = id => document.getElementById(id);
    const labels = {
        en: { transferOpen: "Transfer", walletRefresh: "Refresh", transferHeading: "Send money", recipientLabel: "Recipient username",
            currencyLabel: "Currency", amountLabel: "Amount", preview: "Review transfer", historyHeading: "Recent activity",
            confirmHeading: "Confirm transfer", confirm: "Confirm", dismiss: "Cancel", available: "Available", reserved: "Reserved",
            recipient: "Recipient", principal: "Amount", fee: "Fee", total: "Total debit", net: "Recipient receives", expiry: "Valid until",
            unavailable: "Financial service unavailable.", loading: "Loading…", empty: "No recent transactions.", invalid: "Check the recipient and amount.",
            changed: "Transfer could not be prepared. Review the details and try again.", expired: "Preview expired. Request a new preview.",
            unknown: "Transfer outcome is unknown. Retry this same confirmation to recover its result.", retry: "Recover result",
            sent: "Transfer completed", failed: "Transfer rejected.", historyUnavailable: "Activity unavailable.",
            storage: "Secure retry storage is unavailable. Transfer cannot be confirmed." },
        fa: { transferOpen: "انتقال", walletRefresh: "به‌روزرسانی", transferHeading: "انتقال وجه", recipientLabel: "نام کاربری گیرنده",
            currencyLabel: "ارز", amountLabel: "مبلغ", preview: "بررسی انتقال", historyHeading: "فعالیت اخیر",
            confirmHeading: "تأیید انتقال", confirm: "تأیید", dismiss: "انصراف", available: "موجودی قابل استفاده", reserved: "رزرو شده",
            recipient: "گیرنده", principal: "مبلغ", fee: "کارمزد", total: "مبلغ کسرشده", net: "دریافتی گیرنده", expiry: "مهلت تأیید",
            unavailable: "سرویس مالی در دسترس نیست.", loading: "در حال دریافت…", empty: "تراکنش اخیری وجود ندارد.", invalid: "گیرنده و مبلغ را بررسی کنید.",
            changed: "پیش‌نمایش ایجاد نشد. اطلاعات را بررسی کرده و دوباره تلاش کنید.", expired: "مهلت تأیید تمام شد. پیش‌نمایش جدید بگیرید.",
            unknown: "نتیجه انتقال نامشخص است. همین تأیید را برای بازیابی نتیجه تکرار کنید.", retry: "بازیابی نتیجه",
            sent: "انتقال انجام شد", failed: "انتقال رد شد.", historyUnavailable: "سوابق در دسترس نیست.",
            storage: "ذخیره امن برای بازیابی نتیجه در دسترس نیست. انتقال قابل تأیید نیست." }
    };
    const t = k => labels[language()][k];
    let actor = null, username = "", pending = null, version = 0, busy = false;
    let balances = [], activity = [], message = "", historyFailed = false, confirmMessage = "", lastReceipt = "";
    const storageKey = () => "fwd.transfer.pending." + actor;
    function element(tag, content, className) {
        const node = document.createElement(tag);
        node.textContent = content;
        if (className) node.className = className;
        return node;
    }
    function render() {
        for (const [id, key] of Object.entries({
            "transfer-open": "transferOpen", "wallet-refresh": "walletRefresh", "transfer-heading": "transferHeading",
            "recipient-label": "recipientLabel", "currency-label": "currencyLabel", "amount-label": "amountLabel",
            preview: "preview", "history-heading": "historyHeading", "confirm-heading": "confirmHeading"
        })) $(id).textContent = t(key);
        $("confirm").textContent = t(pending?.submitted ? "retry" : "confirm");
        $("dismiss").textContent = t("dismiss");
        $("dismiss").hidden = Boolean(pending?.submitted);
        $("wallet-status").textContent = message ? t(message) : lastReceipt ? t("sent") + " · " + lastReceipt : "";
        $("confirm-status").textContent = confirmMessage ? t(confirmMessage) : "";
        $("balances").replaceChildren(...balances.map(b => {
            const item = element("div", "", "balance-card currency-" + b.currency.toLowerCase());
            item.append(element("small", t("available") + " · " + b.currency),
                element("strong", displayAmount(b.available)), element("small", t("reserved") + " · " + displayAmount(b.reserved)));
            return item;
        }));
        let lastDate = "";
        $("activity").replaceChildren(...(activity.length ? activity.flatMap(r => {
            const item = element("div", "", "transaction");
            const outgoing = r.sender?.id === actor || (username && r.sender?.username === username);
            const incoming = r.recipient?.id === actor || (username && r.recipient?.username === username);
            const direction = outgoing ? "↗" : incoming ? "↙" : "↔";
            const amount = (outgoing ? "−" : incoming ? "+" : "") + displayAmount(r.principal) + " " + r.currency;
            const title = language() === "fa" ? "انتقال وجه" : "Transfer";
            item.append(element("span", direction, "transaction-direction"), element("strong", amount), element("small", title),
                element("small", "@" + (r.sender?.username || "—") + " → @" + (r.recipient?.username || "—")),
                element("small", r.reference), element("small", new Date(r.occurredAt).toLocaleString(language())));
            const details = element("button", language() === "fa" ? "جزئیات" : "Details", "secondary activity-details-button");
            details.type = "button";
            details.addEventListener("click", () => document.dispatchEvent(new CustomEvent("fwd:activity-details", {detail:r})));
            item.append(details);
            if (typeof r.status === "string" && r.status) {
                const faStatuses={pending:"در انتظار",completed:"تکمیل‌شده",rejected:"ردشده",uncertain:"نامشخص",failed:"ناموفق"};
                const status=language()==="fa"?(faStatuses[r.status.toLowerCase()]||r.status):r.status;
                item.append(element("small", status, "activity-status"));
            }
            const date = new Date(r.occurredAt).toLocaleDateString(language());
            const prefix = date !== lastDate ? [element("h3", date, "activity-date")] : [];
            lastDate = date;
            return [...prefix, item];
        }) : [element("p", t(historyFailed ? "historyUnavailable" : "empty"))]));
        if (pending) {
            const q = pending.quote;
            const values = { recipient: "@" + q.recipient.username, principal: q.principal + " " + q.currency,
                fee: q.fee + " " + q.currency, total: q.total + " " + q.currency,
                net: q.net + " " + q.currency, expiry: new Date(q.expiresAt).toLocaleString(language()) };
            $("quote").replaceChildren(...Object.entries(values).flatMap(([k, v]) => [element("dt", t(k)), element("dd", v)]));
        }
        for (const id of ["transfer-open", "wallet-refresh", "preview", "confirm", "dismiss", "logout"]) {
            $(id).disabled = busy;
        }
    }
    function clear() {
        version++;
        actor = null; username = ""; pending = null; balances = []; activity = []; busy = false; message = ""; confirmMessage = "";
        historyFailed = false; lastReceipt = "";
        $("wallet").hidden = true;
        $("transfer-form").hidden = true;
        $("transfer-form").reset();
        if ($("confirmation").open) $("confirmation").close();
        $("quote").replaceChildren();
        render();
    }
    async function refresh() {
        if (!actor || busy) return;
        const epoch = version;
        busy = true; message = "loading"; render();
        try {
            const result = await request("/v1/wallet");
            if (epoch !== version) return;
            if (result.status === 401) return onExpired();
            if (!result.ok || !Array.isArray(result.data) || !result.data.length ||
                !result.data.every(b => currency(b.currency) && [b.available, b.reserved].every(v => typeof v === "string" && money.test(v)))) {
                $("wallet").hidden = true;
                $("financial-notice").hidden = false;
                return;
            }
            balances = result.data;
            $("wallet").hidden = false;
            $("financial-notice").hidden = true;
            const history = await request("/v1/activity");
            if (epoch !== version) return;
            if (history.status === 401) return onExpired();
            historyFailed = !history.ok || !Array.isArray(history.data);
            activity = historyFailed ? [] : history.data.filter(r => reference.test(r.reference) && currency(r.currency) && money.test(r.principal));
        } catch {
            if (epoch !== version) return;
            $("wallet").hidden = true;
            $("financial-notice").hidden = false;
        } finally {
            if (epoch === version) { busy = false; message = ""; render(); }
        }
    }
    async function open(profile) {
        clear();
        if (!uuid.test(profile.id)) return;
        actor = profile.id; username = profile.username || "";
        try {
            const stored = JSON.parse(sessionStorage.getItem(storageKey()));
            if (stored?.submitted === true && uuid.test(stored.key) && validQuote(stored.quote)) pending = stored;
        } catch { /* No stored request to recover. */ }
        await refresh();
        if (pending && !$("wallet").hidden) {
            confirmMessage = "unknown"; render(); $("confirmation").showModal();
        }
    }
    const post = (path, data, key) => request(path, {
        method: "POST", headers: { "Content-Type": "application/json", ...(key ? {"Idempotency-Key": key} : {}) },
        body: JSON.stringify(data)
    });
    $("wallet-refresh").addEventListener("click", refresh);
    $("transfer-open").addEventListener("click", () => {
        if (!busy && !pending) $("transfer-form").hidden = !$("transfer-form").hidden;
    });
    $("transfer-form").addEventListener("submit", async event => {
        event.preventDefault();
        if (!actor || busy || pending) return;
        const amount = $("amount").value.trim(), c = $("currency").value;
        const recipient = $("recipient").value.trim();
        if (!money.test(amount) || !/[1-9]/.test(amount) || !currency(c) || !/^@?[A-Za-z][A-Za-z0-9_]{2,31}$/.test(recipient)) {
            message = "invalid"; render(); return;
        }
        busy = true; message = "loading"; lastReceipt = ""; render();
        try {
            const resolved = await request("/v1/recipients/resolve?recipient=" + encodeURIComponent(recipient));
            if (resolved.status === 401) return onExpired();
            if (!resolved.ok || !uuid.test(resolved.data?.id)) { message = "changed"; return; }
            const response = await post("/v1/transfers/preview", {recipientId: resolved.data.id, currency: c, amount});
            if (response.status === 401) return onExpired();
            if (!response.ok || !validQuote(response.data) || response.data.recipient.id !== resolved.data.id || response.data.currency !== c) {
                message = "changed"; return;
            }
            pending = {quote: response.data, key: crypto.randomUUID(), submitted: false};
            message = ""; confirmMessage = ""; render(); $("confirmation").showModal();
        } catch { message = "changed"; }
        finally { busy = false; render(); }
    });
    function dismiss() {
        if (busy || pending?.submitted) return;
        pending = null; $("confirmation").close(); render();
    }
    $("dismiss").addEventListener("click", dismiss);
    $("confirmation").addEventListener("cancel", event => { event.preventDefault(); dismiss(); });
    $("confirm").addEventListener("click", async () => {
        if (busy || !actor || !pending) return;
        if (!pending.submitted && Date.now() >= Date.parse(pending.quote.expiresAt)) {
            confirmMessage = "expired"; render(); return;
        }
        try {
            sessionStorage.setItem(storageKey(), JSON.stringify({...pending, submitted: true}));
        } catch { confirmMessage = "storage"; render(); return; }
        pending.submitted = true; busy = true; confirmMessage = "loading"; render();
        try {
            const result = await post("/v1/transfers/confirm", {previewId: pending.quote.id}, pending.key);
            if (result.status === 401) return onExpired();
            if (result.ok && reference.test(result.data?.reference)) {
                sessionStorage.removeItem(storageKey());
                lastReceipt = result.data.reference;
                pending = null; $("confirmation").close(); $("transfer-form").reset(); $("transfer-form").hidden = true;
                busy = false; await refresh();
                return;
            }
            // These explicit application errors are returned only after a rejected transaction.
            const code = result.data?.error?.code;
            if (result.status < 500 && ["stale_preview", "insufficient_funds", "invalid_transfer", "not_found"].includes(code)) {
                sessionStorage.removeItem(storageKey()); pending = null; $("confirmation").close(); message = "failed";
            } else { confirmMessage = "unknown"; }
        } catch { confirmMessage = "unknown"; }
        finally { busy = false; render(); }
    });
    return { open, clear, render };
}
