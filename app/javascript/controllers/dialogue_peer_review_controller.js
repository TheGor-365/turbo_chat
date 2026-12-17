import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/confirmation_dialog"

// Synthetic peer decisions only. No provider, worker or message action.
const MODES = ["off", "suggest", "auto_limited", "autonomous"]
const DECISIONS = ["pending", "granted", "revoked"]
const ESCALATIONS = ["unapproved_commitment", "payment_or_refund", "missing_required_fact",
  "human_takeover", "permission_changed", "limit_exhausted"]
const positiveInteger = value => Number.isSafeInteger(value) && value > 0
const minutes = value => String(Math.floor(value / 60)).padStart(2, "0") + ":" +
  String(value % 60).padStart(2, "0")

export default class extends Controller {
  static targets = ["status", "facts", "reload", "grant", "revoke"]
  static values = { url: String, copy: Object }

  connect() {
    this.fold = this.element.closest("details")
    this.sheet = this.element.closest("dialog")
    this.invalidate = () => { if (!this.active()) this.clear() }
    this.cache = () => this.clear()
    this.fold?.addEventListener("toggle", this.invalidate)
    this.sheet?.addEventListener("close", this.cache)
    document.addEventListener("visibilitychange", this.invalidate)
    document.addEventListener("turbo:before-cache", this.cache)
    this.observer = new MutationObserver(this.invalidate)
    if (this.sheet) this.observer.observe(this.sheet, { attributes: true, attributeFilter: ["open", "data-view"] })
    this.clear()
    this.reloadTarget.disabled = false
  }

  disconnect() {
    this.fold?.removeEventListener("toggle", this.invalidate)
    this.sheet?.removeEventListener("close", this.cache)
    document.removeEventListener("visibilitychange", this.invalidate)
    document.removeEventListener("turbo:before-cache", this.cache)
    this.observer?.disconnect()
    this.clear()
  }

  active() {
    return this.element.isConnected && this.fold?.open && this.sheet?.open &&
      this.sheet.dataset.view === "room" && !document.hidden
  }

  clear(status = this.copyValue.initial) {
    this.operation?.abort()
    this.operation = null
    this.review = null
    this.factsTarget.replaceChildren()
    this.factsTarget.hidden = true
    this.statusTarget.textContent = status
    this.element.removeAttribute("aria-busy")
    this.refreshActions()
  }

  refreshActions() {
    const busy = !!this.operation
    this.reloadTarget.disabled = busy
    this.grantTarget.hidden = !this.review || this.review.peer_decision_at_revision === "granted"
    this.revokeTarget.hidden = !this.review || this.review.peer_decision_at_revision !== "granted"
    this.grantTarget.disabled = busy || this.grantTarget.hidden
    this.revokeTarget.disabled = busy || this.revokeTarget.hidden
  }

  start() {
    if (!this.active() || this.operation) return null
    const operation = new AbortController()
    this.operation = operation
    this.element.setAttribute("aria-busy", "true")
    this.refreshActions()
    return operation
  }

  current(operation) {
    return this.operation === operation && !operation.signal.aborted && this.active()
  }

  finish(operation) {
    if (this.operation !== operation) return
    this.operation = null
    this.element.removeAttribute("aria-busy")
    this.refreshActions()
  }

  async request(operation, method, payload) {
    const headers = { "Accept": "application/json" }
    if (method === "PATCH") {
      const token = document.querySelector('meta[name="csrf-token"]')?.content
      if (!token) throw new Error("request")
      headers["X-CSRF-Token"] = token
      headers["Content-Type"] = "application/json"
    }
    const response = await fetch(this.urlValue, { method, headers, credentials: "same-origin",
      cache: "no-store", redirect: "error", signal: operation.signal,
      ...(payload ? { body: JSON.stringify(payload) } : {}) })
    if (!response.ok) throw new Error(response.status === 409 ? "stale" : "request")
    return response.json()
  }

  async reload() {
    if (!this.active() || this.operation) return
    this.clear(this.copyValue.loading)
    const operation = this.start()
    if (!operation) return
    try {
      const result = await this.request(operation, "GET")
      if (this.current(operation)) this.render(result)
    } catch (_) {
      if (this.current(operation)) this.clear(this.copyValue.error)
    } finally { this.finish(operation) }
  }

  valid(result) {
    if (!result || result.origin !== "offline" || result.runtime_status !== "unavailable" ||
        result.actual_auto_send_authorized !== false || result.actual_spend_authorized !== false ||
        !MODES.includes(result.configured_mode)) return false
    if (result.configured_mode === "off") return result.review_available === false &&
      Number.isSafeInteger(result.revision) && result.revision >= 0 &&
      result.peer_decision_at_revision === "not_required"
    const schedule = result.schedule
    return result.review_available === true && positiveInteger(result.revision) &&
      DECISIONS.includes(result.peer_decision_at_revision) &&
      (result.peer_decision_at_revision === "pending" ? result.expected_event_id === null :
        positiveInteger(result.expected_event_id)) &&
      result.channel === "chat" && positiveInteger(result.max_spend_ticks) &&
      positiveInteger(result.max_turns) && positiveInteger(result.max_duration_seconds) &&
      typeof schedule?.timezone === "string" && schedule.timezone.length > 0 &&
      schedule.timezone.length <= 100 && Array.isArray(schedule.windows) &&
      schedule.windows.length > 0 && schedule.windows.length <= 28 &&
      schedule.windows.every(w => Array.isArray(w) && w.length === 3 &&
        w.every(Number.isSafeInteger) && w[0] >= 1 && w[0] <= 7 &&
        w[1] >= 0 && w[1] < w[2] && w[2] <= 1440) &&
      Array.isArray(result.mandatory_escalations) &&
      result.mandatory_escalations.length === ESCALATIONS.length &&
      ESCALATIONS.every((item, i) => result.mandatory_escalations[i] === item)
  }

  render(result) {
    if (!this.valid(result)) { this.clear(this.copyValue.error); return }
    this.factsTarget.replaceChildren()
    if (!result.review_available) {
      this.review = null
      this.factsTarget.hidden = true
      this.statusTarget.textContent = this.copyValue.empty
      this.refreshActions()
      return
    }
    const copy = this.copyValue
    const pair = (label, value) => {
      const dt = document.createElement("dt")
      const dd = document.createElement("dd")
      dt.textContent = label
      dd.textContent = String(value)
      this.factsTarget.append(dt, dd)
    }
    pair(copy.mode, copy["mode_" + result.configured_mode])
    pair(copy.revision, result.revision)
    pair(copy.decision, copy["decision_" + result.peer_decision_at_revision])
    pair(copy.channel, copy.channel_chat)
    pair(copy.schedule, result.schedule.timezone + "\n" + result.schedule.windows.map(w =>
      copy["day_" + w[0]] + " " + minutes(w[1]) + "–" + minutes(w[2])).join("\n"))
    pair(copy.turns, result.max_turns)
    pair(copy.duration, result.max_duration_seconds)
    pair(copy.spend, result.max_spend_ticks)
    pair(copy.escalations, result.mandatory_escalations.map(item => copy["escalation_" + item]).join("\n"))
    this.review = result
    this.factsTarget.hidden = false
    this.statusTarget.textContent = ""
    this.refreshActions()
  }

  grant() { return this.decide(true) }
  revoke() { return this.decide(false) }

  async decide(granted) {
    const viewed = this.review
    if (!viewed || granted === (viewed.peer_decision_at_revision === "granted")) return
    const operation = this.start()
    if (!operation) return
    const copy = this.copyValue
    try {
      const accepted = await requestConfirmation({
        title: copy.title, message: (granted ? copy.confirm_grant : copy.confirm_revoke) +
          " " + copy.revision + " " + viewed.revision + " · " + copy["mode_" + viewed.configured_mode],
        action: granted ? copy.grant_short : copy.revoke_short,
        danger: !granted, signal: operation.signal
      })
      if (!accepted || !this.current(operation) || this.review !== viewed) return
      this.statusTarget.textContent = copy.saving
      const result = await this.request(operation, "PATCH", { consent: {
        confirmed: true, granted, expected_revision: viewed.revision,
        expected_event_id: viewed.expected_event_id
      } })
      if (this.current(operation)) {
        if (result.revision !== viewed.revision ||
            result.peer_decision_at_revision !== (granted ? "granted" : "revoked")) {
          this.clear(copy.error)
        } else this.render(result)
      }
    } catch (error) {
      if (this.current(operation)) this.clear(error.message === "stale" ? copy.stale : copy.error)
    } finally { this.finish(operation) }
  }
}
