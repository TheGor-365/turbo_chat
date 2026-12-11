// Human-authored composer text only. No AI candidate, source, reply, attachment,
// credential or server write. Callers must supply a non-authenticating scope
// unique to the current authenticated session, never a cookie or session ID.
// Intended for sessionStorage in one tab; not durable cross-device storage.
const PREFIX = "turbo-chat:composer-draft:v1:"
const MAX_BYTES = 64 * 1024
const ID = /^[1-9]\d*$/
const SCOPE = /^[a-f0-9]{32}$/
const BINDING = /^[a-f0-9]{64}$/

function namespace(scope, actorId) {
  if (typeof scope !== "string" || !SCOPE.test(scope) || !ID.test(String(actorId))) return null
  return PREFIX + scope + ":" + actorId + ":"
}

function roomPrefix(scope, actorId, roomId) {
  const ns = namespace(scope, actorId)
  return ns && ID.test(String(roomId)) ? ns + roomId + ":" : null
}

function keyFor(scope, actorId, roomId, binding) {
  const prefix = roomPrefix(scope, actorId, roomId)
  return prefix && typeof binding === "string" && BINDING.test(binding) ? prefix + binding : null
}

// A replacement membership must not recover text from the previous grant.
export function activateComposerDraftRoom(storage, scope, actorId, roomId, binding) {
  const prefix = roomPrefix(scope, actorId, roomId)
  const key = keyFor(scope, actorId, roomId, binding)
  if (!key || !activateComposerDraftScope(storage, scope, actorId)) return false
  try {
    const stale = []
    for (let i = 0; i < storage.length; i++) {
      const item = storage.key(i)
      if (item && (item === prefix.slice(0, -1) || (item.startsWith(prefix) && item !== key))) stale.push(item)
    }
    stale.forEach(item => storage.removeItem(item))
    return true
  } catch (_) { return false }
}

function validText(text) {
  return typeof text === "string" && text.length > 0 &&
    text.length <= MAX_BYTES && new TextEncoder().encode(text).length <= MAX_BYTES
}

// Invoke on authenticated page activation BEFORE any restore, and with no
// scope on logout/anonymous activation. Other application caches are untouched.
export function activateComposerDraftScope(storage, scope, actorId) {
  if (!storage) return false
  const ns = namespace(scope, actorId)
  try {
    const keys = []
    for (let i = 0; i < storage.length; i++) {
      const key = storage.key(i)
      if (key?.startsWith(PREFIX) && (!ns || !key.startsWith(ns))) keys.push(key)
    }
    keys.forEach(key => storage.removeItem(key))
    return true
  } catch (_) { return false }
}

export function discardComposerDraft(storage, scope, actorId, roomId, binding) {
  const key = keyFor(scope, actorId, roomId, binding)
  if (!storage || !key) return false
  try {
    storage.removeItem(key)
    return true
  } catch (_) {
    // If removal is denied but replacement is allowed, overwrite the old
    // body with an explicit empty marker. Never report success if both fail.
    try {
      storage.setItem(key, JSON.stringify({v: 1, discarded: true}))
      return true
    } catch (_) { return false }
  }
}

export function saveComposerDraft(storage, scope, actorId, roomId, binding, text) {
  const key = keyFor(scope, actorId, roomId, binding)
  if (!storage || !key) return false
  if (text === "") return discardComposerDraft(storage, scope, actorId, roomId, binding)
  // Do not silently truncate or restore an older successful write after a
  // newer invalid/oversized write. The caller must keep the DOM and report failure.
  if (!validText(text)) {
    discardComposerDraft(storage, scope, actorId, roomId, binding)
    return false
  }
  try {
    storage.setItem(key, JSON.stringify({v: 1, text}))
    return true
  } catch (_) {
    discardComposerDraft(storage, scope, actorId, roomId, binding)
    return false
  }
}

// Distinguish an empty draft from a storage read failure. A transient denied
// read is not evidence of malformed data and must never delete a valid draft.
export function inspectComposerDraft(storage, scope, actorId, roomId, binding) {
  const key = keyFor(scope, actorId, roomId, binding)
  if (!storage || !key) return {status: "unavailable"}
  let raw
  try { raw = storage.getItem(key) }
  catch (_) { return {status: "unavailable"} }
  if (raw === null) return {status: "empty"}
  try {
    // Bound decoding even if a malformed value was injected into storage.
    if (typeof raw !== "string" || raw.length > MAX_BYTES * 6 + 32) throw new Error("Invalid composer draft")
    const value = JSON.parse(raw)
    if (value?.v === 1 && value.discarded === true && !Object.hasOwn(value, "text")) return {status: "empty"}
    if (value?.v !== 1 || value.discarded !== undefined || !validText(value.text)) throw new Error("Invalid composer draft")
    return {status: "available", text: value.text}
  } catch (_) {
    const discarded = discardComposerDraft(storage, scope, actorId, roomId, binding)
    return {status: discarded ? "invalid" : "unavailable"}
  }
}

// Compatibility for existing callers/tests that only need the text.
export function readComposerDraft(storage, scope, actorId, roomId, binding) {
  const result = inspectComposerDraft(storage, scope, actorId, roomId, binding)
  return result.status === "available" ? result.text : null
}
