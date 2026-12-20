export function createIntakeRisk({request}) {
    const $=id=>document.getElementById(id);
    let epoch=0;
    function clear() { epoch++; $("intake-risk").hidden=true; $("intake-risk-status").textContent=""; }
    async function refresh() {
        const current=epoch;
        try {
            const response=await request("/v1/treasury/intake-risk");
            if (current!==epoch || !response.ok) return;
            const data=response.data;
            $("intake-risk").hidden=false;
            const usd=value=>{
                if (!/^[0-9]+$/.test(value ?? "")) return "—";
                const units=BigInt(value);
                return (units/1000000n).toString()+"."+(units%1000000n).toString().padStart(6,"0")+" USD";
            };
            $("intake-risk-status").textContent=data.enabled
                ? ["Version "+data.version,"Available "+usd(data.remainingUsdUnits),
                   "Reserved intake "+usd(data.reservedIntakeUsdUnits),"Valid until "+data.validUntil].join(" · ")
                : "Intake disabled. An approved current valuation is required.";
        } catch { if (current===epoch) $("intake-risk-status").textContent="Valuation unavailable."; }
    }
    $("intake-risk-refresh").onclick=refresh;
    return {open:refresh,clear};
}
