// Presentation-only shell. Existing modules continue to own financial state.
const $ = id => document.getElementById(id);
const profile = $("profile");
const labels = {
  en: {home:"Home",vouchers:"Vouchers",activity:"Activity",support:"Support",profile:"Profile",deposit:"Deposit",withdraw:"Withdraw",transfer:"Transfer",create:"Create voucher",redeem:"Redeem",back:"Back",welcome:"Welcome back",overview:"Your wallet",manual:"Bank deposit",crypto:"TRON / USDT",security:"Security and identity",admin:"Administration",notifications:"Notifications",manage:"Manage vouchers",recent:"Recent activity",viewAll:"View all",hide:"Hide",show:"Show",noVouchers:"No vouchers yet",noActivity:"No recent activity",next:"Continue",previous:"Previous",details:"Voucher details",expires:"Expires",status:"Status",activityDetails:"Transaction details",close:"Close",reference:"Reference",date:"Date",refresh:"Refresh",walletDetails:"Wallet details",usdUnavailable:"USD balance unavailable",language:"Language",viewWallet:"View details",myVouchers:"My vouchers"},
  fa: {home:"خانه",vouchers:"ووچرها",activity:"فعالیت‌ها",support:"پشتیبانی",profile:"پروفایل",deposit:"واریز",withdraw:"برداشت",transfer:"انتقال",create:"ساخت ووچر",redeem:"بازخرید",back:"بازگشت",welcome:"خوش آمدید",overview:"کیف پول شما",manual:"واریز بانکی",crypto:"تتر / ترون",security:"امنیت و احراز هویت",admin:"مدیریت",notifications:"اعلان‌ها",manage:"مدیریت ووچرها",recent:"فعالیت‌های اخیر",viewAll:"مشاهده همه",hide:"پنهان",show:"نمایش",noVouchers:"هنوز ووچری ندارید",noActivity:"فعالیت اخیری وجود ندارد",next:"ادامه",previous:"مرحله قبل",details:"جزئیات ووچر",expires:"انقضا",status:"وضعیت",activityDetails:"جزئیات تراکنش",close:"بستن",reference:"شناسه پیگیری",date:"تاریخ",refresh:"به‌روزرسانی",walletDetails:"جزئیات کیف پول",usdUnavailable:"موجودی دلاری در دسترس نیست",language:"زبان",viewWallet:"مشاهده جزئیات",myVouchers:"ووچرهای من"}
};
const icons = {
 home:'<path d="m3 10 9-7 9 7v9a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/><path d="M9 21v-7h6v7"/>',
 vouchers:'<path d="M3 6a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v4a2 2 0 0 0 0 4v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4a2 2 0 0 0 0-4z"/><path d="M12 7v2m0 3v2m0 3v.1"/>',
 activity:'<path d="M3 12h4l3-7 4 14 3-7h4"/>',support:'<path d="M21 11.5a8.5 8.5 0 0 1-8.5 8.5 9 9 0 0 1-4-.9L3 21l1.9-5.5A8.5 8.5 0 1 1 21 11.5Z"/>',profile:'<circle cx="12" cy="8" r="4"/><path d="M4 21a8 8 0 0 1 16 0"/>',deposit:'<path d="M12 3v12m-5-5 5 5 5-5M4 19v2h16v-2"/>',withdraw:'<path d="M12 17V5m-5 5 5-5 5 5M4 19v2h16v-2"/>',transfer:'<path d="M4 8h15m-4-4 4 4-4 4M20 16H5m4-4-4 4 4 4"/>',create:'<path d="M12 4v16M4 12h16"/>',redeem:'<path d="m5 12 4 4L19 6"/>',eye:'<path d="M2 12s3.5-6 10-6 10 6 10 6-3.5 6-10 6S2 12 2 12"/><circle cx="12" cy="12" r="3"/>',eyeoff:'<path d="M3 3l18 18M10.6 6.1A10.8 10.8 0 0 1 12 6c6.5 0 10 6 10 6a15.1 15.1 0 0 1-3 3.6M6.3 6.3A16.7 16.7 0 0 0 2 12s3.5 6 10 6c1.4 0 2.7-.3 3.8-.7"/>',refresh:'<path d="M20 7v5h-5M4 17v-5h5"/><path d="M5.6 8a7 7 0 0 1 11.5-2L20 12M4 12l2.9 6a7 7 0 0 0 11.5-2"/>',back:'<path d="m15 18-6-6 6-6"/>',notifications:'<path d="M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9M10 21h4"/>'
};
function icon(name){ return `<svg viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">${icons[name]||icons.home}</svg>`; }
const screens = {};
for (const name of ["home","vouchers","activity","support","profile","deposit","withdraw","transfer","create","redeem","manage","details","walletDetails","notifications","admin"]) {
 const el=document.createElement("section");el.className="app-screen";el.dataset.screen=name;el.hidden=name!=="home";profile.append(el);screens[name]=el;
}
function move(id,target){const el=$(id);if(el) screens[target].append(el);}
const welcome=document.createElement("div");welcome.className="welcome";welcome.innerHTML='<div class="avatar" aria-hidden="true"><span>F</span></div><div class="welcome-copy"><span data-copy="welcome"></span><div id="shell-name"></div><small id="shell-user" dir="ltr"></small></div><span class="header-brand" aria-label="FWD">FWD</span><button type="button" class="icon-button" data-go="notifications" data-label="notifications">'+icon("notifications")+'</button>';
screens.home.append(welcome);
const telegramPhoto=window.Telegram?.WebApp?.initDataUnsafe?.user?.photo_url;
if(typeof telegramPhoto==="string"){try{const photo=new URL(telegramPhoto,location.origin);if(photo.origin===location.origin){const image=document.createElement("img");image.src=photo.href;image.alt="";image.onerror=()=>image.remove();welcome.querySelector(".avatar").append(image);}}catch{}}
move("financial-notice","home");move("wallet","home");
const wallet=$("wallet");const activity=$("activity").parentElement;screens.activity.append(activity);
const transfer=$("transfer-form");screens.transfer.append(transfer);
const walletCard=document.createElement("div");walletCard.className="wallet-card";
const walletTools=document.createElement("div");walletTools.className="wallet-tools";
const visibility=document.createElement("button");visibility.type="button";visibility.className="wallet-icon";visibility.dataset.label="hide";visibility.setAttribute("aria-pressed","false");visibility.innerHTML=icon("eye");visibility.onclick=()=>{const masked=wallet.classList.toggle("balance-masked");visibility.dataset.label=masked?"show":"hide";visibility.setAttribute("aria-pressed",String(masked));document.body.classList.toggle("balances-hidden",masked);visibility.innerHTML=icon(masked?"eyeoff":"eye");translate();};
const refresh=document.createElement("button");refresh.type="button";refresh.className="wallet-icon";refresh.dataset.label="refresh";refresh.innerHTML=icon("refresh");refresh.onclick=()=>$("wallet-refresh").click();
const walletDetail=document.createElement("button");walletDetail.type="button";walletDetail.className="wallet-detail-link";walletDetail.dataset.go="walletDetails";walletDetail.innerHTML='<span data-copy="viewWallet"></span><span aria-hidden="true">↗</span>';
walletTools.append(visibility,refresh);walletCard.append(walletTools,$("balances"),walletDetail);wallet.prepend(walletCard);
const usdUnavailable=document.createElement("p");usdUnavailable.className="usd-unavailable";usdUnavailable.dataset.copy="usdUnavailable";walletCard.append(usdUnavailable);
const actions=document.createElement("div");actions.className="quick-actions";
for(const name of ["deposit","withdraw","transfer","create"]){const b=document.createElement("button");b.type="button";b.className="quick-action";b.dataset.go=name;b.innerHTML=`<span>${icon(name)}</span><small data-copy="${name}"></small>`;actions.append(b);}wallet.append(actions);
move("irr-section","deposit");move("crypto-section","deposit");
const choices=document.createElement("div");choices.className="method-choices";
for(const [id,key] of [["irr-section","manual"],["crypto-section","crypto"]]){const button=document.createElement("button");button.type="button";button.className="method-choice";button.dataset.method=id;button.innerHTML=icon("deposit")+`<span data-copy="${key}"></span>`;button.onclick=()=>selectMethod(id);choices.append(button);}
screens.deposit.prepend(choices);
function selectMethod(id){for(const section of ["irr-section","crypto-section"])$(section).classList.toggle("method-inactive",section!==id);for(const button of choices.children){const active=button.dataset.method===id;button.classList.toggle("selected",active);button.setAttribute("aria-pressed",String(active));}}
selectMethod("irr-section");move("payout-section","withdraw");
const payoutForm=$("payout-form"), payoutSubmit=payoutForm.querySelector('button[type="submit"]');
const payoutSteps=[["payout-rail"],["payout-amount"],["payout-destination"]].map(ids=>{
 const group=document.createElement("div");group.className="payout-step";
 for(const id of ids){const input=$(id),label=payoutForm.querySelector(`label[for="${id}"]`);group.append(label,input);}
 payoutForm.insertBefore(group,payoutSubmit);return group;
});
const payoutPrevious=document.createElement("button"),payoutNext=document.createElement("button");
payoutPrevious.type=payoutNext.type="button";payoutPrevious.className="secondary payout-previous";payoutPrevious.dataset.copy="previous";payoutNext.dataset.copy="next";
payoutForm.insertBefore(payoutPrevious,payoutSubmit);payoutForm.insertBefore(payoutNext,payoutSubmit);let payoutStep=0;
function renderPayoutStep(){payoutSteps.forEach((step,i)=>step.hidden=i!==payoutStep);payoutPrevious.hidden=payoutStep===0;payoutNext.hidden=payoutStep===payoutSteps.length-1;payoutSubmit.hidden=payoutStep!==payoutSteps.length-1;}
payoutNext.onclick=()=>{const input=payoutSteps[payoutStep].querySelector('input,select');if(input && !input.reportValidity())return;payoutStep=Math.min(payoutStep+1,payoutSteps.length-1);renderPayoutStep();payoutSteps[payoutStep].querySelector('input,select')?.focus();};
payoutPrevious.onclick=()=>{payoutStep=Math.max(0,payoutStep-1);renderPayoutStep();};renderPayoutStep();move("voucher-section","vouchers");move("support-section","support");move("notification-section","notifications");
for(const id of ["display-name","profile-username","passkey-section","kyc-section","kyc-status","kyc-dialog","logout"]) move(id,"profile");
const languageRow=document.createElement("div");languageRow.className="language-row";languageRow.innerHTML='<span data-copy="language"></span>';screens.profile.insertBefore(languageRow,$("passkey-section"));
const languageButton=$("language"),loginHeader=document.querySelector(".header");function moveLanguage(){document.body.classList.toggle("authenticated",!profile.hidden);if(profile.hidden)loginHeader.append(languageButton);else languageRow.append(languageButton);}new MutationObserver(moveLanguage).observe(profile,{attributes:true,attributeFilter:["hidden"]});moveLanguage();
const walletDetailBalances=document.createElement("div");walletDetailBalances.className="wallet-detail-balances";screens.walletDetails.append(walletDetailBalances);
function syncWallet(){walletDetailBalances.replaceChildren(...Array.from($("balances").children).map(node=>node.cloneNode(true)));usdUnavailable.hidden=Boolean($("balances").querySelector(".currency-usd"));}new MutationObserver(syncWallet).observe($("balances"),{childList:true,subtree:true,characterData:true});syncWallet();
for(const id of ["kyc-admin","wallet-payout-review","merchant-settlement-review","intake-risk","crypto-review","merchant-credentials","voucher-review-section","admin-section"])move(id,"admin");
const openAdmin=document.createElement("button");openAdmin.type="button";openAdmin.className="secondary admin-link";openAdmin.dataset.go="admin";openAdmin.dataset.copy="admin";screens.profile.append(openAdmin);
const adminSections=["kyc-admin","wallet-payout-review","merchant-settlement-review","intake-risk","crypto-review","merchant-credentials","voucher-review-section","admin-section"];
function updateAdminLink(){openAdmin.hidden=!adminSections.some(id=>!$(id).hidden);}
for(const id of adminSections)new MutationObserver(updateAdminLink).observe($(id),{attributes:true,attributeFilter:["hidden"]});updateAdminLink();
const voucherActions=document.createElement("div");voucherActions.className="voucher-actions";for(const name of ["create","redeem","manage"]){const b=document.createElement("button");b.type="button";b.dataset.go=name;b.className=name==="create"?"":"secondary";b.innerHTML=icon(name)+`<span data-copy="${name}"></span>`;voucherActions.append(b);}$("voucher-list").before(voucherActions);
const nav=document.createElement("nav");nav.className="bottom-nav";nav.setAttribute("aria-label","Main navigation");for(const name of ["home","vouchers","activity","support","profile"]){const b=document.createElement("button");b.type="button";b.dataset.go=name;b.innerHTML=icon(name)+`<span data-copy="${name}"></span>`;nav.append(b);}profile.append(nav);
screens.manage.append($("voucher-form"),$("voucher-status"),$("voucher-secret-panel"));
for(const dialog of profile.querySelectorAll("dialog"))profile.append(dialog);
const sub=new Set(["deposit","withdraw","transfer","create","redeem","manage","details","walletDetails","notifications","admin"]);
for(const name of sub){const bar=document.createElement("div");bar.className="screen-heading";bar.innerHTML=`<button type="button" class="secondary screen-back" data-back data-label="back">${icon("back")}</button><h2 data-copy="${name}"></h2>`;screens[name].prepend(bar);}
const detailBody=document.createElement("div");detailBody.className="voucher-detail";screens.details.append(detailBody);
const detailManage=document.createElement("button");detailManage.type="button";detailManage.dataset.go="manage";detailManage.dataset.copy="manage";screens.details.append(detailManage);
const activityDialog=document.createElement("dialog");activityDialog.className="activity-dialog";activityDialog.innerHTML='<h2 data-copy="activityDetails"></h2><dl></dl><button type="button" class="secondary" data-copy="close"></button>';profile.append(activityDialog);activityDialog.querySelector("button").onclick=()=>activityDialog.close();
document.addEventListener("fwd:activity-details",event=>{
 const r=event.detail,lang=document.documentElement.lang==="fa"?"fa":"en",l=labels[lang],root=activityDialog.querySelector("dl");root.replaceChildren();
 const rows=[[lang==="fa"?"مبلغ":"Amount",r.principal+" "+r.currency],[l.reference,r.reference],[l.date,new Date(r.occurredAt).toLocaleString(lang)],[l.status,r.status]];
 for(const [key,value] of rows){if(!value)continue;const dt=document.createElement("dt"),dd=document.createElement("dd");dt.textContent=key;dd.textContent=value;dd.dir="auto";root.append(dt,dd);}activityDialog.showModal();
});
const homeOverview=document.createElement("div");homeOverview.innerHTML='<div class="overview-header"><h2 data-copy="myVouchers"></h2><button type="button" class="text-link" data-go="vouchers" data-copy="viewAll"></button></div><div class="voucher-preview" id="home-vouchers" data-go="vouchers"></div><div class="home-voucher-actions"><button type="button" class="secondary" data-go="create"><span data-copy="create"></span></button><button type="button" class="secondary" data-go="redeem"><span data-copy="redeem"></span></button></div><div class="overview-header"><h2 data-copy="recent"></h2><button type="button" class="text-link" data-go="activity" data-copy="viewAll"></button></div><div class="overview-list" id="home-activity"></div>';screens.home.append(homeOverview);
function copyOverview(){for(const [source,target,key] of [["voucher-list","home-vouchers","noVouchers"],["activity","home-activity","noActivity"]]){const items=Array.from($(source).children).slice(0,2).map(el=>{const copy=el.cloneNode(true);for(const button of copy.querySelectorAll("button"))button.remove();return copy;});if(!items.length && (source!=="voucher-list" || !$('voucher-section').hidden)){const empty=document.createElement("p");empty.className="hint";empty.dataset.copy=key;empty.textContent=labels[document.documentElement.lang==="fa"?"fa":"en"][key];items.push(empty);}$(target).replaceChildren(...items);}}
const notificationButton=welcome.querySelector('[data-go="notifications"]');
function unread(){notificationButton.classList.toggle("has-unread",Boolean($("notification-list").querySelector("button")));}
new MutationObserver(unread).observe($("notification-list"),{childList:true,subtree:true});unread();
new MutationObserver(copyOverview).observe($("voucher-section"),{attributes:true,attributeFilter:["hidden"]});
for(const id of ["voucher-list","activity"])new MutationObserver(copyOverview).observe($(id),{childList:true,subtree:true,characterData:true});copyOverview();
let current="home";
function go(name){
 if(!screens[name])return;
 // The existing availability and permission checks remain authoritative.
 if((name==="create"||name==="redeem"||name==="manage")){
   const select=$("voucher-action");if(name!=="manage"){select.value=name==="create"?"issue":"redeem";select.dispatchEvent(new Event("change"));}
   // Keep the form and pending response owned by the existing voucher module.
   for(const id of ["voucher-form","voucher-status","voucher-secret-panel"])if($(id).parentElement!==screens[name])screens[name].append($(id));
 } else if(name==="vouchers") {
   for(const id of ["voucher-form","voucher-status","voucher-secret-panel"])if($(id).parentElement!==screens.manage)screens.manage.append($(id));
 }
 if(name==="transfer" && $("transfer-form").hidden) $("transfer-open").click();
 current=name;for(const [key,el] of Object.entries(screens))el.hidden=key!==name;
 for(const b of nav.querySelectorAll("button")){const active=b.dataset.go===name||(name==="create"||name==="redeem"||name==="manage"||name==="details")&&b.dataset.go==="vouchers";b.classList.toggle("active",active);if(active)b.setAttribute("aria-current","page");else b.removeAttribute("aria-current");}
 if(name!=="manage"&&name!=="create"&&name!=="redeem"&&!$("voucher-secret-panel").hidden)$("voucher-secret-close").click();
 const back=window.Telegram?.WebApp?.BackButton;if(sub.has(name))back?.show?.();else back?.hide?.();
 window.scrollTo({top:0,behavior:"instant"});window.Telegram?.WebApp?.HapticFeedback?.selectionChanged?.();
}
profile.addEventListener("click",e=>{const back=e.target.closest("[data-back]");if(back){go(["create","redeem","manage","details"].includes(current)?"vouchers":"home");return;}const b=e.target.closest("[data-go]");if(b)go(b.dataset.go);});
document.addEventListener("fwd:voucher-details",event=>{
 const v=event.detail,lang=document.documentElement.lang==="fa"?"fa":"en";detailBody.replaceChildren();
 const statusNames={active:"فعال",issued:"صادرشده",redeemed:"بازخریدشده",expired:"منقضی",cancelled:"لغوشده",canceled:"لغوشده",frozen:"مسدود",claimed:"دریافت‌شده"};
 const status=lang==="fa"?(statusNames[String(v.state).toLowerCase()]||v.state):v.state;
 for(const value of [v.masked,v.amount+" "+v.currency,labels[lang].status+": "+status,v.expiresAt?labels[lang].expires+": "+new Date(v.expiresAt).toLocaleDateString(lang):""]){if(!value)continue;const p=document.createElement("p");p.textContent=value;p.dir="auto";detailBody.append(p);}go("details");
});
window.Telegram?.WebApp?.BackButton?.onClick?.(()=>go(["create","redeem","manage","details"].includes(current)?"vouchers":"home"));
function translate(){const lang=document.documentElement.lang==="fa"?"fa":"en";for(const el of document.querySelectorAll("[data-copy]"))el.textContent=labels[lang][el.dataset.copy];for(const el of document.querySelectorAll("[data-label]"))el.setAttribute("aria-label",labels[lang][el.dataset.label]);$("shell-name").textContent=$("display-name").textContent;$("shell-user").textContent=$("profile-username").textContent;}
for(const [id,route] of [["confirmation","transfer"],["irr-dialog","deposit"],["crypto-dialog","deposit"],["payout-dialog","withdraw"],["voucher-dialog","manage"],["kyc-dialog","profile"],["admin-dialog","admin"],["voucher-review-dialog","admin"],["wallet-review-dialog","admin"],["settlement-dialog","admin"],["crypto-review-dialog","admin"],["credential-dialog","admin"],["financial-policy-dialog","admin"]]){const dialog=$(id);if(!dialog)continue;new MutationObserver(()=>{if(dialog.open && current!==route && !(id==="voucher-dialog" && ["create","redeem","manage","details"].includes(current))){if(id==="crypto-dialog")selectMethod("crypto-section");if(id==="irr-dialog")selectMethod("irr-section");go(route);}}).observe(dialog,{attributes:true,attributeFilter:["open"]});}
new MutationObserver(translate).observe(document.documentElement,{attributes:true,attributeFilter:["lang"]});new MutationObserver(translate).observe($("display-name"),{childList:true});new MutationObserver(translate).observe($("profile-username"),{childList:true});go("home");translate();
// Telegram provides additional insets in immersive mode; browser env() covers older clients.
const tg=window.Telegram?.WebApp;
function syncInsets(){
  const safe=tg?.safeAreaInset, content=tg?.contentSafeAreaInset;
  for(const edge of ['top','bottom']) {
    const value=Math.max(Number(safe?.[edge])||0,Number(content?.[edge])||0);
    document.documentElement.style.setProperty(`--fwd-safe-${edge}`,`${value}px`);
  }
}
for(const event of ['safeAreaChanged','contentSafeAreaChanged','viewportChanged'])tg?.onEvent?.(event,syncInsets);
syncInsets();
// Refresh only after a deliberate downward gesture from the top of the home screen.
let pullStart=null;
profile.addEventListener('touchstart',event=>{if(current==='home' && window.scrollY<=0 && event.touches.length===1)pullStart={x:event.touches[0].clientX,y:event.touches[0].clientY};},{passive:true});
profile.addEventListener('touchend',event=>{if(!pullStart||current!=='home')return;const touch=event.changedTouches[0];const dy=touch.clientY-pullStart.y,dx=Math.abs(touch.clientX-pullStart.x);pullStart=null;if(dy>85 && dy>dx*1.5){$('wallet-refresh').click();window.Telegram?.WebApp?.HapticFeedback?.impactOccurred?.('light');}},{passive:true});
