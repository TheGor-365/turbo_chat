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

export function composerDraftPageActivated() {
  if (document.documentElement.hasAttribute("data-turbo-preview")) return
  // Anonymous activation clears only composer caches, not other app data.
  // Authenticated non-room pages may have no namespace yet; room connect
  // performs the definitive server-bound scope activation before restoration.
  if (!document.body?.dataset.composerDraftActor) {
    activateComposerDraftScope(composerDraftStorage())
  }
}
