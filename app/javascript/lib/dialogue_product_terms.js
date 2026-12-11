// Product setup uses exact integer ticks (1e-10 USD), never float money.
export const PRESET = "clarify_and_handoff_v1"
export const LOCALES = ["en", "ru", "es", "hy"]
export const ESCALATIONS = ["unapproved_commitment", "payment_or_refund", "missing_required_fact",
  "human_takeover", "permission_changed", "limit_exhausted"]
export const safePositive = n => Number.isSafeInteger(n) && n > 0
export const bounded = n => safePositive(n) && n <= 2147483647
export const ticks = value => {
  const match = /^(\d{1,7})(?:[.,](\d{1,10}))?$/.exec(value)
  if (!match) return null
  const n = BigInt(match[1]) * 10000000000n + BigInt((match[2] || "").padEnd(10, "0"))
  return n > 0n && n <= BigInt(Number.MAX_SAFE_INTEGER) ? Number(n) : null
}
export const usd = n => {
  const v = BigInt(n)
  const fraction = String(v % 10000000000n).padStart(10, "0").replace(/0+$/, "")
  return String(v / 10000000000n) + (fraction ? "." + fraction : "")
}
export const minutes = (text, end = false) => {
  if (end && text === "24:00") return 1440
  const m = /^([01]\d|2[0-3]):([0-5]\d)$/.exec(text)
  return m ? Number(m[1]) * 60 + Number(m[2]) : null
}
export const clock = n => String(Math.floor(n / 60)).padStart(2, "0") + ":" + String(n % 60).padStart(2, "0")
export const validSchedule = s => s && typeof s.timezone === "string" && s.timezone.length > 0 &&
  s.timezone.length <= 100 && Array.isArray(s.windows) && s.windows.length >= 1 && s.windows.length <= 28 &&
  s.windows.every((w, i, a) => Array.isArray(w) && w.length === 3 && w.every(Number.isInteger) &&
    w[0] >= 1 && w[0] <= 7 && w[1] >= 0 && w[2] <= 1440 && w[1] < w[2] &&
    (!i || a[i - 1][0] < w[0] || a[i - 1][0] === w[0] && a[i - 1][2] <= w[1]))
export const validTerms = s => s && s.preset === PRESET && LOCALES.includes(s.locale) &&
  s.configured_mode === "suggest" && safePositive(s.max_spend_ticks) && bounded(s.max_turns) &&
  bounded(s.max_duration_seconds) && validSchedule(s.schedule) &&
  JSON.stringify(s.mandatory_escalations) === JSON.stringify(ESCALATIONS)
export const sameTerms = (s, request) => validTerms(s) &&
  ["preset", "locale", "max_spend_ticks", "max_turns", "max_duration_seconds"].every(k => s[k] === request[k]) &&
  s.schedule.timezone === request.schedule.timezone &&
  JSON.stringify(s.schedule.windows) === JSON.stringify(request.schedule.windows)
