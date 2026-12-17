import { activateComposerDraftScope, discardComposerDraft } from "./composer_draft_session_cache.mjs"

// Storage access may itself throw (browser privacy settings).
export function composerDraftStorage() {
  try { return window.sessionStorage } catch (_) { return null }
}

let pendingDiscard = null

// The switcher has already obtained explicit confirmation and rechecked ACL.
// Commit the discard only after an actual authorized destination is rendered.
export function armComposerDraftDiscard(context, destinationRoomId, destinationUrl) {
  const pending = {context, destinationRoomId, destinationUrl}
  pendingDiscard = pending
  return () => { if (pendingDiscard === pending) pendingDiscard = null }
}

export function composerDraftVisitStarted(event) {
  composerDraftNavigationStarted()
  if (pendingDiscard && event.detail?.url !== pendingDiscard.destinationUrl) pendingDiscard = null
}

export function composerDraftPageRendered() {
  if (document.documentElement.hasAttribute("data-turbo-preview")) return
  const pending = pendingDiscard
  pendingDiscard = null
  if (!pending) return
  const form = document.querySelector("[data-message-composer-draft-context-value]")
  let destination
  try { destination = JSON.parse(form?.dataset.messageComposerDraftContextValue || "null") }
  catch (_) { return }
  const source = pending.context
  if (!source || !destination || destination.room_id !== pending.destinationRoomId ||
      destination.scope !== source.scope || destination.actor_id !== source.actor_id) return
  if (!discardComposerDraft(composerDraftStorage(), source.scope, source.actor_id,
      source.room_id, source.room_binding)) {
    form.dataset.composerDraftDiscardFailed = "true"
  }
}

// A same-origin signal is only a hint. Never trust it as authorization or
// send the actor, namespace, room ID, draft body, or session ID to other tabs.
let authChannel
let announcedAnonymous = false
let checkingForm = null
let queuedCheck = null
let navigationEpoch = 0
let navigating = false
let reentryBody = null

export function composerDraftNavigationStarted() {
  navigating = true
  navigationEpoch++
  queuedCheck = null
}

export function composerDraftNavigationFailed() {
  navigating = false
  void revalidateComposerDraftDocument()
}

// A hidden stale tab can clear its own editor, but must not start an HTML
// navigation that competes with a different tab's logout/login response.
function reloadInvalidatedDocument() {
  if (!reentryBody || reentryBody !== document.body || navigating ||
      document.hidden || !document.hasFocus()) return
  reentryBody = null
  window.location.reload()
}
try { authChannel = new BroadcastChannel("turbo-chat:composer-auth-change:v1") }
catch (_) { /* focus/visibility revalidation remains available */ }

function currentDraftDocument() {
  if (document.documentElement.hasAttribute("data-turbo-preview")) return null
  const form = document.querySelector("[data-message-composer-draft-context-value]")
  if (!form) return null
  try {
    const context = JSON.parse(form.dataset.messageComposerDraftContextValue)
    if (!context || !Number.isSafeInteger(context.room_id) || context.room_id < 1 ||
        !Number.isSafeInteger(context.actor_id) || context.actor_id < 1 ||
        typeof context.scope !== "string" || !/^[a-f0-9]{32}$/.test(context.scope) ||
        typeof context.room_binding !== "string" || !/^[a-f0-9]{64}$/.test(context.room_binding)) return null
    return {form, context}
  } catch (_) { return null }
}

export async function revalidateComposerDraftDocument(allowReload = true) {
  if (navigating) return
  if (reentryBody === document.body) {
    if (allowReload) reloadInvalidatedDocument()
    return
  }
  const snapshot = currentDraftDocument()
  if (!snapshot) return
  if (checkingForm?.form === snapshot.form && checkingForm.epoch === navigationEpoch) {
    // Do not drop a logout hint or tab return while an older check is pending.
    queuedCheck = {form: snapshot.form, epoch: navigationEpoch,
      allowReload: allowReload || queuedCheck?.allowReload === true}
    return
  }
  const {form, context} = snapshot
  const check = {form, epoch: navigationEpoch}
  checkingForm = check
  try {
    const response = await fetch("/rooms/" + context.room_id + "/composer_draft_context", {
      credentials: "same-origin", cache: "no-store", redirect: "error",
      headers: {Accept: "application/json"}
    })
    let fresh = null
    if (response.ok && response.headers.get("Content-Type")?.includes("application/json")) {
      fresh = await response.json()
      if (!fresh || !Number.isSafeInteger(fresh.actor_id) || fresh.room_id !== context.room_id ||
          typeof fresh.scope !== "string" || !/^[a-f0-9]{32}$/.test(fresh.scope) ||
          typeof fresh.room_binding !== "string" || !/^[a-f0-9]{64}$/.test(fresh.room_binding)) return
      if (fresh.scope === context.scope && fresh.actor_id === context.actor_id &&
          fresh.room_binding === context.room_binding) return
    } else if (![401, 403, 409].includes(response.status)) {
      // Offline/5xx/invalid response is not evidence of revoked access.
      return
    }
    // A late response cannot clear a newer document or its editor.
    if (navigating || check.epoch !== navigationEpoch ||
        currentDraftDocument()?.form !== form) return
    const storage = composerDraftStorage()
    if (response.status === 401) activateComposerDraftScope(storage)
    else if (fresh) activateComposerDraftScope(storage, fresh.scope, fresh.actor_id)
    discardComposerDraft(storage, context.scope, context.actor_id, context.room_id, context.room_binding)
    pendingDiscard = null
    const room = form.closest("#single_room")
    if (room) {
      room.inert = true
      room.replaceChildren()
    } else {
      form.remove()
    }
    reentryBody = document.body
    if (allowReload || queuedCheck?.allowReload === true) reloadInvalidatedDocument()
  } catch (_) {
    // Retain live text when no authoritative response is available. Server
    // authorization still controls all writes; never infer access from cache.
  } finally {
    if (checkingForm === check) {
      checkingForm = null
      const queued = queuedCheck
      queuedCheck = null
      if (!navigating && queued?.epoch === navigationEpoch &&
          (reentryBody === document.body || currentDraftDocument()?.form === queued.form)) {
        void revalidateComposerDraftDocument(queued.allowReload)
      }
    }
  }
}

authChannel?.addEventListener("message", event => {
  if (event.data === "revalidate") void revalidateComposerDraftDocument(false)
})

export function composerDraftPageActivated() {
  if (document.documentElement.hasAttribute("data-turbo-preview")) return
  navigating = false
  if (reentryBody !== document.body) reentryBody = null
  // Anonymous activation clears only composer caches, not other app data.
  // Authenticated non-room pages may have no namespace yet; room connect
  // performs the definitive server-bound scope activation before restoration.
  if (!document.body?.dataset.composerDraftActor) {
    activateComposerDraftScope(composerDraftStorage())
    if (!announcedAnonymous) {
      announcedAnonymous = true
      try { authChannel?.postMessage("revalidate") } catch (_) { /* nonessential hint */ }
    }
  } else {
    announcedAnonymous = false
  }
}
