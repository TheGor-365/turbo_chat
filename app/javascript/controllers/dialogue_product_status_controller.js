import { Controller } from "@hotwired/stimulus"

// Product preview reads only. Do not reuse the synthetic editor's API or
// expose its identifiers, inputs, grant/dispatch controls or history.
const STATES = ["not_configured", "off", "configured", "review_required"]
const MODES = ["off", "suggest", "auto_limited", "autonomous"]
const DECISIONS = ["pending", "granted", "revoked", "unavailable"]
const revision = n => Number.isSafeInteger(n) && n >= 0
const locked = data => data && data.runtime_status === "unavailable" &&
  data.activation_available === false && data.paid_authorized === false && data.send_authorized === false
const snapshot = data => locked(data) && STATES.includes(data.status) && revision(data.revision) &&
  (data.status !== "configured" || (data.revision > 0 && MODES.includes(data.configured_mode) &&
    data.configured_mode !== "off" && DECISIONS.includes(data.peer_decision))) &&
  (data.status !== "off" || data.configured_mode === "off")
const EVENTS = ["ai-room-context:updated", "room-ai-instructions:saved", "room-membership:changed", "dialogue-policy:updated"]

export default class extends Controller {
  static targets = ["mode", "facts", "status", "actions", "retry", "goal"]
  static values = { url: String, peerUrl: String, copy: Object, modes: Object }

  connect() {
    this.fold = this.element.closest("details")
    this.sheet = this.element.closest("dialog")
    this.cached = false
    this.loaded = false
    this.sync = () => {
      if (!this.active()) this.clear()
      else if (!this.loaded && !this.operation) this.load()
    }
    this.changed = () => {
      this.clear()
      this.sync()
    }
    this.close = () => this.clear()
    this.cache = () => { this.cached = true; this.clear() }
    this.fold?.addEventListener("toggle", this.sync)
    this.sheet?.addEventListener("close", this.close)
    document.addEventListener("visibilitychange", this.sync)
    document.addEventListener("turbo:before-cache", this.cache)
    EVENTS.forEach(event => document.addEventListener(event, this.changed))
    this.observer = new MutationObserver(this.sync)
    if (this.sheet) this.observer.observe(this.sheet, { attributes: true, attributeFilter: ["open", "data-view"] })
    this.clear()
    this.sync()
  }

  disconnect() {
    this.fold?.removeEventListener("toggle", this.sync)
    this.sheet?.removeEventListener("close", this.close)
    document.removeEventListener("visibilitychange", this.sync)
    document.removeEventListener("turbo:before-cache", this.cache)
    EVENTS.forEach(event => document.removeEventListener(event, this.changed))
    this.observer?.disconnect()
    this.clear()
  }

  active() {
    return !this.cached && this.element.isConnected && this.fold?.open &&
      this.sheet?.open && this.sheet.dataset.view === "room" && !document.hidden
  }

  actions(retry = false, goal = false) {
    this.actionsTarget.hidden = !(retry || goal)
    this.retryTarget.hidden = !retry
    this.retryTarget.disabled = !retry
    this.goalTarget.hidden = !goal
    this.goalTarget.disabled = !goal
  }

  clear() {
    this.operation?.abort()
    this.operation = null
    this.loaded = false
    this.modeTarget.dataset.automationMode = "unavailable"
    this.modeTarget.textContent = this.modesValue.unavailable
    this.factsTarget.replaceChildren()
    this.factsTarget.hidden = true
    this.statusTarget.textContent = ""
    this.element.removeAttribute("aria-busy")
    this.actions()
  }

  current(operation) {
    return this.operation === operation && !operation.signal.aborted && this.active()
  }

  async read(url, operation) {
    const response = await fetch(url, { method: "GET", headers: { Accept: "application/json" },
      credentials: "same-origin", cache: "no-store", redirect: "error", signal: operation.signal })
    if (!response.ok) {
      if (response.status === 429) {
        const header = response.headers.get("Retry-After")
        const seconds = header && /^\d+$/.test(header) ? Number(header) : 60
        this.retryAfter = Date.now() + Math.max(1, seconds) * 1000
      }
      throw new Error(response.status === 429 ? "rate" : response.status === 403 ? "permission" : "unavailable")
    }
    return response.json()
  }

  async load() {
    if (!this.active() || this.operation) return
    if (Date.now() < (this.retryAfter || 0)) {
      this.loaded = true
      this.statusTarget.textContent = this.copyValue.rate
      this.actions(true)
      return
    }
    this.clear()
    const operation = new AbortController()
    this.operation = operation
    this.element.setAttribute("aria-busy", "true")
    this.statusTarget.textContent = this.copyValue.loading
    try {
      const [owner, peer] = await Promise.all([this.read(this.urlValue, operation), this.read(this.peerUrlValue, operation)])
      if (!this.current(operation)) return
      this.render(owner, peer)
    } catch (error) {
      if (!this.current(operation)) return
      this.clear()
      this.loaded = true
      const kind = ["rate", "permission", "stale"].includes(error.message) ? error.message : "unavailable"
      this.statusTarget.textContent = this.copyValue[kind]
      this.actions(kind !== "permission")
    } finally {
      if (this.operation === operation) {
        this.operation = null
        this.element.removeAttribute("aria-busy")
      }
    }
  }

  retry() { return this.load() }

  openGoal() {
    if (!this.active() || this.goalTarget.disabled) return
    const fold = this.sheet.querySelector(".sd-room-ai-instructions__fold")
    const summary = fold?.querySelector("summary")
    if (!summary) return
    fold.open = true
    summary.focus()
  }

  render(owner, peer) {
    const setup = owner?.setup
    const goal = owner?.goal_prerequisite
    const ready = owner?.readiness
    const copy = this.copyValue
    if (!snapshot(setup) || !snapshot(peer) || !locked(ready) ||
        !Object.hasOwn(copy.blockers, ready.blocker) ||
        goal?.source !== "room_instructions" ||
        !(goal.status === "configured" && revision(goal.revision) && goal.revision > 0 ||
          goal.status === "required" && goal.revision === null)) throw new Error("unavailable")
    // Separately observed server snapshots must not mix different revisions.
    if ((ready.revision != null && ready.revision !== setup.revision) ||
        (setup.status === "configured" && setup.goal_source === "room_instructions" &&
          (goal.status !== "configured" || setup.goal_revision !== goal.revision))) throw new Error("stale")
    const facts = this.factsTarget
    const pair = (label, value) => {
      const dt = document.createElement("dt")
      const dd = document.createElement("dd")
      dt.textContent = label
      dd.textContent = String(value)
      facts.append(dt, dd)
    }
    if (["configured", "off"].includes(setup.status)) {
      this.modeTarget.dataset.automationMode = setup.configured_mode
      this.modeTarget.textContent = this.modesValue[setup.configured_mode]
    }
    pair(copy.setup, copy.states[setup.status])
    pair(copy.goal, goal.status === "configured" ? copy.goal_current : copy.goal_required)
    if (goal.status === "configured") pair(copy.goal_revision, goal.revision)
    if (setup.status === "configured") {
      if (setup.preset === "clarify_and_handoff_v1") pair(copy.preset, copy.preset_clarify)
      if (["room_instructions", "personal_goal"].includes(setup.goal_source)) {
        pair(copy.saved_goal, copy[setup.goal_source])
      }
      pair(copy.owner_decision, copy.decisions[setup.peer_decision])
    }
    pair(copy.readiness, copy.blockers[ready.blocker])
    if (peer.status !== "not_configured") {
      pair(copy.peer_setup, copy.states[peer.status])
      if (DECISIONS.includes(peer.peer_decision)) pair(copy.peer_decision, copy.decisions[peer.peer_decision])
    }
    facts.hidden = false
    this.statusTarget.textContent = ""
    this.loaded = true
    this.actions(false, goal.status === "required" && !!this.sheet.querySelector(".sd-room-ai-instructions__fold"))
  }
}
