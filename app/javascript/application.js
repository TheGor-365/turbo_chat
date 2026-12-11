// Entry point for the build script in your package.json
import { Turbo } from "@hotwired/turbo-rails"
import { requestConfirmation } from "./lib/confirmation_dialog"
import { composerDraftPageActivated, composerDraftPageRendered, composerDraftVisitStarted, revalidateComposerDraftDocument } from "./lib/composer_draft_browser"

// All declarative Turbo confirmations use the same fail-closed UI.
Turbo.config.forms.confirm = message => requestConfirmation({message})
import "./controllers"
import * as bootstrap from "bootstrap"
import "./channels"

// Re-enter a browser back-forward snapshot through the normal ACL route.
document.addEventListener("turbo:visit", composerDraftVisitStarted)
document.addEventListener("turbo:render", composerDraftPageRendered)
document.addEventListener("turbo:load", composerDraftPageActivated)
window.addEventListener("pageshow", event => {
  if (event.persisted && document.querySelector("[data-message-composer-draft-context-value]")) {
    window.location.reload()
  } else {
    composerDraftPageActivated()
  }
})

// Revalidate on return to a live tab even if BroadcastChannel is unavailable.
window.addEventListener("focus", () => void revalidateComposerDraftDocument())
document.addEventListener("visibilitychange", () => {
  if (!document.hidden) void revalidateComposerDraftDocument()
})
