export function createSupport({request, language}) {
    const $ = id => document.getElementById(id);
    const labels = {
        en: ["Support", "Message", "Send message", "New ticket", "Reply", "Open", "Closed", "Sending…", "Message sent.", "Request failed. Retry the same message.", "Service unavailable."],
        fa: ["پشتیبانی", "پیام", "ارسال پیام", "درخواست جدید", "پاسخ", "باز", "بسته", "در حال ارسال…", "پیام ارسال شد.", "ارسال ناموفق بود. همان پیام را دوباره بفرستید.", "سرویس در دسترس نیست."]
    };
    let active = false, selected = "", pending = null, busy = false, epoch = 0, tickets = [], staffTickets = [];
    const words = () => labels[language()] || labels.en;
    function renderLanguage() {
        const w = words();
        $("support-title").textContent = w[0]; $("support-label").textContent = w[1];
        $("support-send").textContent = w[2]; $("support-new").textContent = w[3];
    }
    function clear() {
        epoch++; active = false; selected = ""; pending = null; staffPending = null; busy = false; tickets = [];
        $("support-section").hidden = true; $("support-form").reset();
        $("support-tickets").replaceChildren(); $("support-staff-tickets").replaceChildren();
        $("support-staff").hidden = true; staffTickets = []; $("support-status").textContent = "";
    }
    function draw() {
        const root = $("support-tickets"); root.replaceChildren();
        for (const ticket of tickets) {
            const card = document.createElement("article"); card.className = "transaction";
            const heading = document.createElement("strong");
            heading.textContent = ticket.status === "open" ? words()[5] : words()[6];
            card.append(heading);
            for (const event of ticket.events || []) {
                if (!event.body) continue;
                const line = document.createElement("p"); line.textContent = event.body;
                card.append(line);
            }
            if (ticket.status === "open") {
                const reply = document.createElement("button"); reply.type = "button";
                reply.className = "secondary"; reply.textContent = words()[4];
                reply.onclick = () => {
                    if (pending || busy) return;
                    selected = ticket.id; $("support-status").textContent = words()[4] + " · " + ticket.id; $("support-body").focus();
                };
                card.append(reply);
            }
            root.append(card);
        }
    }
    async function refresh() {
        const current = epoch;
        try {
            const res = await request("/v1/support");
            if (current !== epoch) return;
            if (!res.ok || !Array.isArray(res.data)) throw new Error();
            tickets = res.data; draw();
        } catch { if (current === epoch) $("support-status").textContent = words()[10]; }
    }
    async function refreshStaff() {
        const current = epoch;
        try {
            const res = await request("/v1/admin/support");
            if (current !== epoch) return;
            $("support-staff").hidden = !res.ok || !Array.isArray(res.data);
            if ($("support-staff").hidden) return;
            staffTickets = res.data;
            const root = $("support-staff-tickets"); root.replaceChildren();
            for (const ticket of staffTickets) {
                const card = document.createElement("article"); card.className = "transaction";
                const title = document.createElement("strong"); title.textContent = ticket.id + " · " + ticket.status;
                card.append(title);
                for (const event of ticket.events || []) {
                    if (!event.body) continue;
                    const line = document.createElement("p"); line.textContent = event.body; card.append(line);
                }
                if (ticket.status === "open") {
                    const reply = document.createElement("button"); reply.type = "button";
                    reply.textContent = language() === "fa" ? "پاسخ پشتیبانی" : "Staff reply";
                    reply.onclick = () => {
                        const body = window.prompt(language() === "fa" ? "متن پاسخ" : "Reply text");
                        if (body && body.trim() && body.length <= 2000) staffWrite(ticket.id, "staff_reply", body.trim());
                    };
                    const close = document.createElement("button"); close.type = "button"; close.className = "secondary";
                    close.textContent = language() === "fa" ? "بستن درخواست" : "Close ticket";
                    close.onclick = () => {
                        if (window.confirm(close.textContent + "?")) staffWrite(ticket.id, "close", "");
                    };
                    card.append(reply, close);
                }
                root.append(card);
            }
        } catch { if (current === epoch) $("support-status").textContent = words()[10]; }
    }
    let staffPending = null;
    async function staffWrite(ticket, action, body) {
        if (busy) return;
        if (staffPending && (staffPending.ticket !== ticket || staffPending.action !== action || staffPending.body !== body)) {
            $("support-status").textContent = words()[9]; return;
        }
        staffPending ||= {id:crypto.randomUUID(), ticket, action, body};
        const current = epoch; busy = true;
        try {
            const res = await request("/v1/admin/support", {method:"POST",
                headers:{"Content-Type":"application/json"}, body:JSON.stringify(staffPending)});
            if (current !== epoch) return;
            if (res.ok) { staffPending = null; $("support-status").textContent = words()[8]; await refreshStaff(); }
            else { if ([400,401,403,404,409,422,429].includes(res.status)) staffPending = null; $("support-status").textContent = words()[9]; }
        } catch { if (current === epoch) $("support-status").textContent = words()[9]; }
        finally { if (current === epoch) busy = false; }
    }
    $("support-staff-refresh").onclick = refreshStaff;
    function open() { clear(); active = true; $("support-section").hidden = false; renderLanguage(); refresh(); refreshStaff(); }
    $("support-new").onclick = () => {
        if (pending || busy) return;
        selected = ""; $("support-status").textContent = words()[3]; $("support-body").focus();
    };
    $("support-form").onsubmit = async e => {
        e.preventDefault(); if (!active || busy) return;
        const body = $("support-body").value.trim();
        if (!body || body.length > 2000) return;
        if (pending && pending.body !== body) {
            $("support-status").textContent = words()[9]; return;
        }
        if (!pending) {
            const id = crypto.randomUUID();
            pending = {id, ticket: selected || id, action: selected ? "reply" : "create", body};
        }
        const current = epoch; busy = true; $("support-send").disabled = true;
        $("support-status").textContent = words()[7];
        try {
            const res = await request("/v1/support", {method:"POST",
                headers:{"Content-Type":"application/json"}, body:JSON.stringify(pending)});
            if (current !== epoch) return;
            if (res.ok) {
                pending = null; selected = ""; $("support-form").reset();
                $("support-status").textContent = words()[8]; await refresh();
            } else {
                if ([400,401,403,404,409,422,429].includes(res.status)) pending = null;
                $("support-status").textContent = words()[9];
            }
        } catch { if (current === epoch) $("support-status").textContent = words()[9]; }
        finally { if (current === epoch) {busy = false; $("support-send").disabled = false;} }
    };
    return {open, clear, renderLanguage};
}
