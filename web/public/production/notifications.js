export function createNotifications({request, language}) {
    const $ = id => document.getElementById(id);
    let epoch = 0, active = false, items = [], busy = false;
    const label = (en, fa) => language() === "fa" ? fa : en;
    function renderLanguage() {
        $("notification-title").textContent = label("Notifications", "اعلان‌ها");
        $("notification-refresh").textContent = label("Refresh", "تازه‌سازی");
        draw();
    }
    function clear() {
        epoch++; active = false; items = []; busy = false;
        $("telegram-notification-toggle").hidden=true; telegramBusy=false;
        $("notification-section").hidden = true; $("notification-list").replaceChildren();
        $("notification-status").textContent = "";
    }
    function draw() {
        const root = $("notification-list"); root.replaceChildren();
        for (const item of items) {
            const card = document.createElement("article"); card.className = "transaction";
            const title = document.createElement("strong");
            title.textContent = item.kind === "support" ? label("Support update", "به‌روزرسانی پشتیبانی") : label("Voucher update", "به‌روزرسانی ووچر");
            const date = document.createElement("small"); date.textContent = new Date(item.createdAt).toLocaleString();
            card.append(title, date);
            if (!item.read) {
                const button = document.createElement("button"); button.type = "button"; button.className = "secondary";
                button.textContent = label("Mark as read", "علامت‌گذاری به‌عنوان خوانده‌شده");
                button.onclick = () => mark(item.id); card.append(button);
            }
            root.append(card);
        }
    }
    async function refresh() {
        if (!active || busy) return;
        const current = epoch;
        try {
            const res = await request("/v1/notifications");
            if (current !== epoch) return;
            if (!res.ok || !Array.isArray(res.data)) throw new Error();
            items = res.data; draw(); $("notification-status").textContent = "";
        } catch { if (current === epoch) $("notification-status").textContent = label("Notifications unavailable.", "اعلان‌ها در دسترس نیستند."); }
    }
    async function mark(id) {
        if (!active || busy) return;
        const current = epoch; busy = true;
        try {
            const res = await request("/v1/notifications/" + encodeURIComponent(id) + "/read", {method:"POST"});
            if (current !== epoch) return;
            if (!res.ok) throw new Error();
            items = items.map(item => item.id === id ? {...item, read:true} : item); draw();
        } catch { if (current === epoch) $("notification-status").textContent = label("Update failed.", "به‌روزرسانی ناموفق بود."); }
        finally { if (current === epoch) busy = false; }
    }
    $("notification-refresh").onclick = refresh;
    let telegramEnabled=false,telegramBusy=false;
    async function telegramPreference(change) {
        const current=epoch,button=$("telegram-notification-toggle");
        if (telegramBusy) return;
        telegramBusy=true;button.disabled=true;
        try {
            const res=await request("/v1/notifications/telegram",change===undefined?{}:{method:"POST",
                headers:{"Content-Type":"application/json"},body:JSON.stringify({enabled:change})});
            if (current!==epoch || !res.ok) return;
            telegramEnabled=res.data.enabled;button.hidden=!res.data.available;
            button.textContent=telegramEnabled?label("Disable Telegram alerts","خاموش کردن اعلان تلگرام"):label("Enable Telegram alerts","فعال کردن اعلان تلگرام");
        } catch {if (current===epoch) $("notification-status").textContent=label("Preference unavailable.","تنظیمات در دسترس نیست.");}
        finally {if (current===epoch) {telegramBusy=false;button.disabled=false;}}
    }
    $("telegram-notification-toggle").onclick=()=>telegramPreference(!telegramEnabled);
    function open() { clear(); active = true; $("notification-section").hidden = false; renderLanguage(); refresh(); telegramPreference(); }
    return {open, clear, renderLanguage};
}
