import { createFinancialPolicy } from "./financial-policy.js";
import { createIntakeRisk } from "./intake-risk.js";
import { createVoucherReview } from "./voucher-review.js";
import { createWalletPayoutReview } from "./wallet-payout-review.js";
import { createSettlementReview } from "./settlement-review.js";
import { createPayouts } from "./payouts.js";
import { createKYC } from "./kyc.js";
import { createCryptoReview } from "./crypto-review.js";
import { createCryptoDeposits } from "./crypto-deposits.js";
import { createMerchantCredentials } from "./merchant-credentials.js";
"use strict";

import { createWallet } from "./wallet.js";
import { createPasskeys } from "./passkeys.js";
import { createVouchers } from "./vouchers.js";
import { createAdmin } from "./admin.js";
import { createIRR } from "./irr.js";
import { createSupport } from "./support.js";
import { createNotifications } from "./notifications.js";

const $ = id => document.getElementById(id);
const telegram = window.Telegram?.WebApp;

const translations = {
    en: {
        heading: "Authentication",
        connecting: "Connecting...",
        registration: "Choose your permanent FWD username.",
        username: "Choose your username",
        hint: "Your username cannot be changed.",
        register: "Create account",
        authenticated: "Identity verified.",
        profile: "Your account",
        logout: "Sign out",
        retry: "Retry",
        financial: "Financial services",
        notice: "Review fees and recipient details before confirming.",
        openTelegram: "Open this application through @vchapp.",
        expired: "Close and reopen the Mini App to authenticate again.",
        unavailable: "Service temporarily unavailable.",
        usernameTaken: "This username is unavailable.",
        invalidUsername: "Invalid username.",
        signedOut: "You have signed out.",
        wrongEnvironment: "Production identity service is unavailable."
    },

    fa: {
        heading: "احراز هویت",
        connecting: "در حال اتصال...",
        registration: "نام کاربری دائمی FWD خود را انتخاب کنید.",
        username: "نام کاربری",
        hint: "نام کاربری پس از ثبت قابل تغییر نیست.",
        register: "ایجاد حساب",
        authenticated: "هویت شما تأیید شد.",
        profile: "حساب کاربری شما",
        logout: "خروج از حساب",
        retry: "تلاش مجدد",
        financial: "خدمات مالی",
        notice: "پیش از تأیید، کارمزد و مشخصات مقصد را بررسی کنید.",
        openTelegram: "برنامه را از طریق ربات @vchapp باز کنید.",
        expired: "برای ورود مجدد، برنامه را بسته و دوباره باز کنید.",
        unavailable: "سرویس موقتاً در دسترس نیست.",
        usernameTaken: "این نام کاربری در دسترس نیست.",
        invalidUsername: "نام کاربری نامعتبر است.",
        signedOut: "از حساب خارج شدید.",
        wrongEnvironment: "سرویس احراز هویت در دسترس نیست."
    }
};

let language = (() => {
    try { const saved = localStorage.getItem("fwd.ui.language"); if (saved === "fa" || saved === "en") return saved; } catch {}
    return navigator.language?.startsWith("fa") ? "fa" : "en";
})();

let busy = false;
let currentStatus = "connecting";
let authenticated = false;
let signedOut = false;

function text(key) {
    return translations[language][key] || key;
}

function status(key) {
    currentStatus = key;
    $("status").textContent = text(key);
}

function renderLanguage() {
    document.documentElement.lang = language;
    document.documentElement.dir =
        language === "fa" ? "rtl" : "ltr";

    $("language").textContent =
        language === "fa" ? "English" : "فارسی";

    $("heading").textContent =
        text(authenticated ? "profile" : "heading");

    $("username-label").textContent = text("username");
    $("username-hint").textContent = text("hint");
    $("register").textContent = text("register");
    $("logout").textContent = text("logout");
    $("retry").textContent = text("retry");
    $("balance-label").textContent = text("financial");
    $("financial-notice").textContent = text("notice");

    status(currentStatus);
    passkeys.render();
    wallet.render();
    vouchers.render();
    support.renderLanguage();
    notifications.renderLanguage();
}

function setBusy(value) {
    busy = value;
    $("register").disabled = value;
    $("retry").disabled = value;
    $("logout").disabled = value;
}

async function request(path, options = {}) {
    const response = await fetch(path, {
        credentials: "same-origin",
        cache: "no-store",
        redirect: "error",
        signal: AbortSignal.timeout(12000),
        ...options
    });

    let data = null;

    if (response.status !== 204) {
        data = await response.json().catch(() => null);
    }

    return {
        status: response.status,
        ok: response.ok,
        data
    };
}

function showProfile(profile) {
    authenticated = true;

    try {
        if (!localStorage.getItem("fwd.ui.language") && (profile.locale === "fa" || profile.locale === "en")) language = profile.locale;
    } catch { /* A preference is optional. */ }

    $("registration").hidden = true;
    $("retry").hidden = true;
    $("profile").hidden = false;

    $("display-name").textContent =
        profile.displayName || profile.username;

    $("profile-username").textContent =
        "@" + profile.username;

    status("authenticated");
    renderLanguage();
    passkeys.open();
    wallet.open(profile);
    vouchers.open(profile);
    admin.open(profile);
    financialPolicy.open();
    voucherReview.open();
    merchantCredentials.open();
    irr.open(profile);
    cryptoDeposits.open(profile);
    cryptoReview.open();
    intakeRisk.open();
    settlementReview.open();
    walletPayoutReview.open();
    kyc.open();
    payouts.open(profile);
    support.open(profile);
    notifications.open();
}

async function authenticate(username = "") {
    if (busy || signedOut) return;

    if (!telegram?.initData) {
        status("openTelegram");
        return;
    }

    setBusy(true);
    $("retry").hidden = true;

    try {
        const result = await request(
            "/v1/auth/telegram",
            {
                method: "POST",
                headers: {
                    "Content-Type": "application/json"
                },
                body: JSON.stringify({
                    initData: telegram.initData,
                    username
                })
            }
        );

        if (result.ok) {
            const profile = await request("/v1/me");

            if (!profile.ok || !profile.data) {
                status("unavailable");
                $("retry").hidden = false;
                return;
            }

            showProfile(profile.data);
            return;
        }

        const code = result.data?.error?.code;

        switch (code) {
            case "registration_required":
                $("registration").hidden = false;
                status("registration");
                break;

            case "username_unavailable":
                $("registration").hidden = false;
                status("usernameTaken");
                break;

            case "invalid_username":
                $("registration").hidden = false;
                status("invalidUsername");
                break;

            case "telegram_auth_consumed":
            case "invalid_telegram_identity":
                $("registration").hidden = true;
                status("expired");
                break;

            default:
                status("unavailable");
                $("retry").hidden = false;
        }
    } catch {
        status("unavailable");
        $("retry").hidden = false;
    } finally {
        setBusy(false);
    }
}

async function start() {
    if (busy || signedOut) return;

    status("connecting");

    try {
        const meta = await request("/v1/meta");

        if (!meta.ok ||
            meta.data?.environment !== "production") {

            status("wrongEnvironment");
            return;
        }

        const profile = await request("/v1/me");

        if (profile.ok && profile.data) {
            showProfile(profile.data);
            return;
        }

        if (profile.status !== 401) {
            status("unavailable");
            $("retry").hidden = false;
            return;
        }

        await authenticate();
    } catch {
        status("unavailable");
        $("retry").hidden = false;
    }
}

$("registration").addEventListener(
    "submit",
    event => {
        event.preventDefault();

        authenticate(
            $("username").value.trim()
        );
    }
);

$("language").addEventListener("click", () => {
    language = language === "fa" ? "en" : "fa";
    try { localStorage.setItem("fwd.ui.language", language); } catch { /* Continue without persistence. */ }
    renderLanguage();
});

$("retry").addEventListener("click", start);

$("logout").addEventListener("click", async () => {
    if (busy) return;

    setBusy(true);

    try {
        const result = await request(
            "/v1/session/logout",
            { method: "POST" }
        );

        if (!result.ok) {
            status("unavailable");
            return;
        }

        passkeys.clear();
        wallet.clear();
        vouchers.clear();
        admin.clear();
    financialPolicy.clear();
    voucherReview.clear();
    merchantCredentials.clear();
        irr.clear();
    cryptoDeposits.clear();
    cryptoReview.clear();
    intakeRisk.clear();
    settlementReview.clear();
    walletPayoutReview.clear();
    kyc.clear();
    payouts.clear();
        support.clear();
        notifications.clear();
        signedOut = true;
        authenticated = false;

        $("profile").hidden = true;
        $("registration").hidden = true;
        $("retry").hidden = true;

        $("display-name").textContent = "";
        $("profile-username").textContent = "";

        status("signedOut");
        renderLanguage();
    } catch {
        status("unavailable");
    } finally {
        setBusy(false);
    }
});

const passkeys = createPasskeys({request, language: () => language});
const wallet = createWallet({request, language: () => language, onExpired: () => {
    passkeys.clear();
    wallet.clear();
    vouchers.clear();
        admin.clear();
    financialPolicy.clear();
    voucherReview.clear();
    merchantCredentials.clear();
        irr.clear();
    cryptoDeposits.clear();
    cryptoReview.clear();
    intakeRisk.clear();
    settlementReview.clear();
    walletPayoutReview.clear();
    kyc.clear();
    payouts.clear();
        support.clear();
        notifications.clear();
    authenticated = false;
    $("profile").hidden = true;
    status("expired");
    renderLanguage();
}});

const admin = createAdmin({request});
const financialPolicy = createFinancialPolicy({request});
const merchantCredentials = createMerchantCredentials({request});
const irr = createIRR({request,language:()=>language});
const cryptoDeposits = createCryptoDeposits({request,language:()=>language});
const cryptoReview = createCryptoReview({request});
const intakeRisk = createIntakeRisk({request});
const voucherReview = createVoucherReview({request});
const settlementReview = createSettlementReview({request});
const walletPayoutReview = createWalletPayoutReview({request});
const kyc = createKYC({request,language:()=>language});
const payouts = createPayouts({request,verifyPayout:passkeys.verifyPayout,language:()=>language});
const support = createSupport({request, language: () => language});
const notifications = createNotifications({request, language: () => language});
const vouchers = createVouchers({request, language: () => language, onExpired: () => {
    wallet.clear();
    vouchers.clear();
        admin.clear();
    financialPolicy.clear();
    voucherReview.clear();
    merchantCredentials.clear();
        irr.clear();
    cryptoDeposits.clear();
    cryptoReview.clear();
    intakeRisk.clear();
    settlementReview.clear();
    walletPayoutReview.clear();
    kyc.clear();
    payouts.clear();
        support.clear();
        notifications.clear();
    authenticated = false;
    $("profile").hidden = true;
    status("expired");
    renderLanguage();
}});

function syncTheme() {
    const theme = telegram?.colorScheme;
    if (theme === "dark" || theme === "light") document.documentElement.dataset.theme = theme;
}
syncTheme();
telegram?.onEvent?.("themeChanged", syncTheme);
telegram?.ready();
telegram?.expand();

renderLanguage();
start();
