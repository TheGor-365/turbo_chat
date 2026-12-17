// Presentation only: a short acknowledgement of an already accepted Apply.
// Never used to authorize a request or represent a durable permission.
const timers = new WeakMap()

export function clearApplyFeedback(button) {
  if (!button) return
  clearTimeout(timers.get(button))
  timers.delete(button)
  delete button.dataset.applyFeedback
}

export function flashApplyFeedback(button) {
  clearApplyFeedback(button)
  if (!button?.isConnected) return
  button.dataset.applyFeedback = "success"
  timers.set(button, setTimeout(() => clearApplyFeedback(button), 1600))
}
