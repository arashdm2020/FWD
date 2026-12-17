import i18n from 'i18next'
import { initReactI18next } from 'react-i18next'

export const en = {
  home: 'Home', vouchers: 'Vouchers', activity: 'Activity', profile: 'Profile',
  sandbox: 'Sandbox', synthetic: 'Synthetic and read-only', language: 'Language',
  signIn: 'Sign in to Sandbox', signOut: 'Sign out', start: 'Explore your wallet',
  intro: 'View sample balances, vouchers and receipts with a synthetic account.',
  web: 'Continue on web', telegram: 'Simulate Telegram', simulated: 'Telegram simulation',
  hostBack: 'Back', loading: 'Loading…', retry: 'Try again',
  error: 'The service could not complete your request.', fixturesOff: 'Sandbox sign-in is disabled.',
  balances: 'Balances', show: 'Show balances', hide: 'Hide balances', masked: 'Hidden',
  available: 'Available', reserved: 'Reserved', actions: 'Quick actions',
  send: 'Send', receive: 'Receive', issue: 'Issue voucher', redeem: 'Redeem voucher',
  unavailable: 'Money movement is unavailable in this Sandbox.',
  recentVouchers: 'Recent vouchers', recentActivity: 'Recent activity', expiry: 'Expires',
  state: 'Status', ownership: 'Ownership', owned: 'Owned by you', active: 'Active', unlocked: 'Unlocked',
  reference: 'Reference', search: 'Search by reference', empty: 'No matching records.',
  receipt: 'Sample receipt', sampleIssue: 'Voucher issuance', sampleTransfer: 'Voucher transfer',
  completed: 'Sample completed', amount: 'Amount', fee: 'Fee', date: 'Date',
  displayName: 'Display name', username: 'Username', accountId: 'Account ID',
  environment: 'Environment', linked: 'Both Sandbox entry methods open this account.',
  unknownRoute: 'Page unavailable', returnHome: 'Return home', mainNav: 'Main navigation',
  usd: 'US dollar', eur: 'Euro', viewAll: 'View all',
}

const fa: Record<keyof typeof en, string> = {
  home: 'خانه', vouchers: 'ووچرها', activity: 'فعالیت‌ها', profile: 'پروفایل',
  sandbox: 'سندباکس', synthetic: 'داده‌های نمونه و فقط‌خواندنی', language: 'زبان',
  signIn: 'ورود به سندباکس', signOut: 'خروج', start: 'کیف پول را بررسی کنید',
  intro: 'موجودی‌ها، ووچرها و رسیدهای نمونه را با یک حساب آزمایشی ببینید.',
  web: 'ادامه در وب', telegram: 'شبیه‌سازی تلگرام', simulated: 'شبیه‌ساز تلگرام',
  hostBack: 'بازگشت', loading: 'در حال بارگذاری…', retry: 'تلاش دوباره',
  error: 'سرویس نتوانست درخواست شما را کامل کند.', fixturesOff: 'ورود به سندباکس غیرفعال است.',
  balances: 'موجودی‌ها', show: 'نمایش موجودی', hide: 'پنهان‌کردن موجودی', masked: 'پنهان',
  available: 'قابل استفاده', reserved: 'رزروشده', actions: 'دسترسی سریع',
  send: 'ارسال', receive: 'دریافت', issue: 'صدور ووچر', redeem: 'مصرف ووچر',
  unavailable: 'جابجایی پول در این سندباکس در دسترس نیست.',
  recentVouchers: 'ووچرهای اخیر', recentActivity: 'فعالیت‌های اخیر', expiry: 'انقضا',
  state: 'وضعیت', ownership: 'مالکیت', owned: 'متعلق به شما', active: 'فعال', unlocked: 'بدون قفل',
  reference: 'شناسهٔ پیگیری', search: 'جست‌وجو با شناسهٔ پیگیری', empty: 'رکوردی پیدا نشد.',
  receipt: 'رسید نمونه', sampleIssue: 'صدور ووچر', sampleTransfer: 'انتقال ووچر',
  completed: 'تکمیل‌شده (نمونه)', amount: 'مبلغ', fee: 'کارمزد', date: 'تاریخ',
  displayName: 'نام نمایشی', username: 'نام کاربری', accountId: 'شناسهٔ حساب',
  environment: 'محیط', linked: 'هر دو روش ورود آزمایشی به همین حساب متصل‌اند.',
  unknownRoute: 'صفحه در دسترس نیست', returnHome: 'بازگشت به خانه', mainNav: 'ناوبری اصلی',
  usd: 'دلار آمریکا', eur: 'یورو', viewAll: 'مشاهدهٔ همه',
}

export type Locale = 'en' | 'fa'
export const storedLocale = localStorage.getItem('fwd.locale')
const initial = storedLocale === 'fa' ? 'fa' : 'en'

function applyLocale(language: string) {
  const locale = language === 'fa' ? 'fa' : 'en'
  document.documentElement.lang = locale
  document.documentElement.dir = locale === 'fa' ? 'rtl' : 'ltr'
}

applyLocale(initial)

export const translationsReady = i18n.use(initReactI18next).init({
  resources: { en: { translation: en }, fa: { translation: fa } },
  lng: initial, fallbackLng: 'en',
  interpolation: { escapeValue: false },
})

i18n.on('languageChanged', applyLocale)

export function selectLocale(locale: Locale) {
  localStorage.setItem('fwd.locale', locale)
  return i18n.changeLanguage(locale)
}
