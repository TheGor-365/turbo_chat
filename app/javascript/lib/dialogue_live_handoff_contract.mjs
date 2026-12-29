// Browser projection of the bounded owner inbox. Never carry evidence IDs
// into rendered state. Transport authority is always false.
export const REASONS = Object.freeze([
  "human_takeover", "payment_or_refund", "unapproved_commitment",
  "permission_changed", "limit_exhausted", "missing_required_fact",
  "operator_requested", "unverified_source_claim", "approved_faq_required"
])
const STATUSES = ["pending", "acknowledged", "stale", "closed"]
const ITEM_KEYS = ["id", "status", "reason", "source_message_id", "policy_revision",
  "created_at", "acknowledged_at", "paid_authorized", "send_authorized"]
const exactKeys = (value, keys) => value && typeof value === "object" && !Array.isArray(value) &&
  Object.keys(value).sort().join("|") === keys.slice().sort().join("|")
const positive = value => Number.isSafeInteger(value) && value > 0
const timestamp = value => typeof value === "string" &&
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z$/.test(value) &&
  Number.isFinite(Date.parse(value))

export function projectItem(value) {
  const closed = value?.status === "closed"
  const keys = closed ? [...ITEM_KEYS, "closed_at"] : ITEM_KEYS
  if (!exactKeys(value, keys) || !positive(value.id) || !positive(value.source_message_id) ||
      !positive(value.policy_revision) || !STATUSES.includes(value.status) || !REASONS.includes(value.reason) ||
      !timestamp(value.created_at) || value.paid_authorized !== false || value.send_authorized !== false) {
    throw new Error("invalid handoff")
  }
  const awareness = value.acknowledged_at
  if (!(value.status === "pending" ? awareness === null :
        closed && awareness === null || timestamp(awareness) && awareness >= value.created_at) ||
      (closed && (!timestamp(value.closed_at) || value.closed_at < value.created_at ||
        (awareness !== null && value.closed_at < awareness)))) {
    throw new Error("invalid handoff chronology")
  }
  const item = {id: value.id, status: value.status, reason: value.reason,
    created_at: value.created_at, acknowledged_at: awareness}
  if (closed) item.closed_at = value.closed_at
  return Object.freeze(item)
}

export function projectList(result) {
  if (!exactKeys(result, ["items"]) || !Array.isArray(result.items) || result.items.length > 30) {
    throw new Error("invalid inbox")
  }
  const items = result.items.map(projectItem)
  if (new Set(items.map(item => item.id)).size !== items.length) throw new Error("duplicate handoff")
  return items
}

export function projectAcknowledgement(result, id) {
  if (!exactKeys(result, ["item"])) throw new Error("invalid acknowledgement")
  const item = projectItem(result.item)
  if (item.id !== id || item.status !== "acknowledged") throw new Error("unconfirmed acknowledgement")
  return item
}

// A Close response must preserve the exact selected handoff and original
// acknowledgement, including nil. A different or stale response is uncertain.
export function projectClosure(result, previous) {
  if (!exactKeys(result, ["item"]) || !previous ||
      !["pending", "acknowledged"].includes(previous.status)) throw new Error("invalid closure")
  const item = projectItem(result.item)
  if (item.status !== "closed" || item.id !== previous.id || item.reason !== previous.reason ||
      item.created_at !== previous.created_at || item.acknowledged_at !== previous.acknowledged_at) {
    throw new Error("unconfirmed closure")
  }
  return item
}
