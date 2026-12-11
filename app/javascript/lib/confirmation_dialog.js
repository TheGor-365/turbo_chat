// One shared, styled confirmation. Never fall back to a browser popup.
// The caller must still revalidate its own state, permissions and revision.
let active = false

export function requestConfirmation({title, message, action, kind = "general", danger = false, signal} = {}) {
  const dialog = document.getElementById("sd-confirm-dialog")
  const label = {general: "confirm", generate: "generate", delete: "delete", replace: "replace"}[kind]
  title ||= dialog?.dataset.confirmTitle
  action ||= label && dialog?.dataset[label + "Label"]
  if (active || signal?.aborted || document.hidden || !dialog?.isConnected ||
      dialog.open || typeof dialog.showModal !== "function" ||
      ![title, message, action].every(value => typeof value === "string" && value.trim())) return Promise.resolve(false)
  const heading = dialog.querySelector("#sd-confirm-title")
  const description = dialog.querySelector("#sd-confirm-message")
  const accept = dialog.querySelector("[data-confirm-accept]")
  const cancel = dialog.querySelector("[data-confirm-cancel]")
  if (!heading || !description || !accept || !cancel) return Promise.resolve(false)
  const previousFocus = document.activeElement
  active = true
  heading.textContent = title
  description.textContent = message
  accept.textContent = action
  accept.dataset.confirmDanger = String(danger)
  return new Promise(resolve => {
    let settled = false
    const finish = (accepted = false) => {
      if (settled) return
      settled = true
      active = false
      accept.removeEventListener("click", approved)
      cancel.removeEventListener("click", rejected)
      dialog.removeEventListener("pointerdown", containPointer)
      dialog.removeEventListener("keydown", containEscape)
      dialog.removeEventListener("cancel", escape)
      dialog.removeEventListener("close", closed)
      document.removeEventListener("turbo:before-cache", rejected)
      document.removeEventListener("visibilitychange", visibility)
      signal?.removeEventListener("abort", rejected)
      if (dialog.open) dialog.close()
      heading.textContent = ""
      description.textContent = ""
      accept.textContent = ""
      if (previousFocus?.isConnected && !previousFocus.disabled) previousFocus.focus({preventScroll: true})
      resolve(accepted === true && !signal?.aborted)
    }
    const approved = () => finish(true)
    const rejected = () => finish(false)
    // Native close events are queued. A previous request may already have
    // settled and this same dialog reopened by the time its close arrives.
    // Reject only if the current dialog is actually closed.
    const closed = () => { if (!dialog.open) rejected() }
    const escape = event => { event.preventDefault(); rejected() }
    // The underlying non-modal workspace listens for outside pointers and
    // Escape on document. Top-layer interaction must not close that workspace.
    const containPointer = event => event.stopPropagation()
    const containEscape = event => {
      if (event.key !== "Escape") return
      event.stopPropagation()
      escape(event)
    }
    const visibility = () => { if (document.hidden) rejected() }
    accept.addEventListener("click", approved)
    cancel.addEventListener("click", rejected)
    dialog.addEventListener("pointerdown", containPointer)
    dialog.addEventListener("keydown", containEscape)
    dialog.addEventListener("cancel", escape)
    dialog.addEventListener("close", closed)
    document.addEventListener("turbo:before-cache", rejected)
    document.addEventListener("visibilitychange", visibility)
    signal?.addEventListener("abort", rejected, {once: true})
    try {
      dialog.showModal()
      cancel.focus({preventScroll: true})
    } catch (_) { rejected() }
  })
}
