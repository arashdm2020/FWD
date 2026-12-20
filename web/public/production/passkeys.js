// WebAuthn options and responses use base64url on the wire.
export function createPasskeys({ request, language }) {
    const $ = id => document.getElementById(id);
    const labels = {
        en: ["Security key", "Register passkey", "Verify with passkey", "Verification completed.", "Passkey unavailable or verification denied."],
        fa: ["کلید امنیتی", "ثبت گذرکلید", "تأیید با گذرکلید", "تأیید انجام شد.", "گذرکلید در دسترس نیست یا تأیید رد شد."]
    };
    let epoch = 0, busy = false;
    function render() {
        const l = labels[language()];
        ["passkey-title","passkey-register","passkey-verify"].forEach((id,i) => { $(id).textContent = l[i]; });
    }
    function clear() {
        epoch++; busy = false; $("passkey-section").hidden = true; $("passkey-status").textContent = "";
    }
    async function open() {
        clear(); const current = epoch; render();
        try {
            const r = await request("/v1/passkeys/status");
            if (current !== epoch || !r.ok || !window.PublicKeyCredential || !navigator.credentials) return;
            $("passkey-register").hidden = !r.data.enrollable;
            $("passkey-verify").hidden = !r.data.registered;
            $("passkey-section").hidden = !(r.data.enrollable || r.data.registered);
        } catch { /* Optional verifier remains unavailable. */ }
    }
    const decode = s => Uint8Array.from(atob(s.replace(/-/g,"+").replace(/_/g,"/")), c => c.charCodeAt(0));
    const encode = b => btoa(Array.from(new Uint8Array(b), c => String.fromCharCode(c)).join(""))
        .replace(/\+/g,"-").replace(/\//g,"_").replace(/=+$/,"");
    function options(raw, register) {
        const pk = raw.publicKey;
        pk.challenge = decode(pk.challenge);
        if (register) pk.user.id = decode(pk.user.id);
        for (const list of [pk.allowCredentials, pk.excludeCredentials])
            for (const item of list || []) item.id = decode(item.id);
        return pk;
    }
    function serialize(c) {
        if (typeof c.toJSON === "function") return c.toJSON();
        const r = c.response, response = { clientDataJSON: encode(r.clientDataJSON) };
        if (r.attestationObject) response.attestationObject = encode(r.attestationObject);
        if (r.authenticatorData) response.authenticatorData = encode(r.authenticatorData);
        if (r.signature) response.signature = encode(r.signature);
        if (r.userHandle) response.userHandle = encode(r.userHandle);
        return { id:c.id, rawId:encode(c.rawId), type:c.type, response };
    }
    async function run(kind) {
        if (busy) return;
        busy = true; const current = epoch;
        const buttons = [$("passkey-register"),$("passkey-verify")];
        buttons.forEach(b => { b.disabled = true; });
        try {
            const start = await request("/v1/passkeys/"+kind+"/begin", {method:"POST"});
            if (!start.ok || current !== epoch) throw new Error();
            const publicKey = options(start.data.options, kind === "register");
            const credential = kind === "register"
                ? await navigator.credentials.create({publicKey})
                : await navigator.credentials.get({publicKey});
            if (!credential || current !== epoch) throw new Error();
            const finish = await request("/v1/passkeys/"+kind+"/finish", {method:"POST",
                headers:{"Content-Type":"application/json","X-Passkey-Ceremony":start.data.id},
                body:JSON.stringify(serialize(credential))});
            if (!finish.ok) throw new Error();
            if (kind === "register") await open();
            $("passkey-status").textContent = labels[language()][3];
        } catch { if (current === epoch) $("passkey-status").textContent = labels[language()][4]; }
        finally { busy = false; buttons.forEach(b => { b.disabled = false; }); }
    }
    $("passkey-register").addEventListener("click", () => run("register"));
    $("passkey-verify").addEventListener("click", () => run("verify"));
    async function verifyPayout(id) {
        if (!window.PublicKeyCredential || !navigator.credentials) return false;
        try {
            const base="/v1/passkeys/payout/"+encodeURIComponent(id);
            const start=await request(base+"/begin",{method:"POST"});
            if (!start.ok) return false;
            const credential=await navigator.credentials.get({publicKey:options(start.data.options,false)});
            if (!credential) return false;
            const finish=await request(base+"/finish",{method:"POST",headers:{"Content-Type":"application/json","X-Passkey-Ceremony":start.data.id},body:JSON.stringify(serialize(credential))});
            return finish.ok;
        } catch { return false; }
    }
    return {open, clear, render, verifyPayout};
}
