import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/confirmation_dialog"

const MODES = ["off", "suggest", "auto_limited", "autonomous"]
const STATES = ["eligible", "queue_planned", "context_planned", "policy_checked", "awaiting_approval",
  "generation_planned", "validation_pending", "validated"]
const REASONS = ["unapproved_commitment", "payment_or_refund", "missing_required_fact", "human_takeover", "permission_changed", "limit_exhausted"]
const id = (n, min = 1, max = Number.MAX_SAFE_INTEGER) => Number.isSafeInteger(n) && n >= min && n <= max
const ident = v => typeof v === "string" && /^[a-z][a-z0-9_]{0,39}$/.test(v)
const clock = n => String(Math.floor(n / 60)).padStart(2, "0") + ":" + String(n % 60).padStart(2, "0")
const offline = r => r?.origin === "offline" && r.runtime_status === "unavailable" &&
  r.actual_auto_send_authorized === false && r.actual_spend_authorized === false

export default class extends Controller {
  static targets = ["status", "facts", "runs", "review", "preview", "reviewed", "load", "stop", "takeover", "resume", "runTemplate"]
  static values = {url: String, copy: Object}

  connect() {
    this.outer = this.element.parentElement.closest("details")
    this.sheet = this.element.closest("dialog")
    this.invalidate = () => { if (!this.active()) this.clear() }
    this.reset = () => this.clear()
    this.changed = event => {
      if (event.target !== this.element && (this.snapshot || this.operation)) this.clear(this.copyValue.changed)
    }
    this.element.addEventListener("toggle", this.invalidate)
    this.outer?.addEventListener("toggle", this.invalidate)
    this.sheet?.addEventListener("close", this.reset)
    document.addEventListener("visibilitychange", this.invalidate)
    document.addEventListener("turbo:before-cache", this.reset)
    document.addEventListener("dialogue-policy:updated", this.changed)
    document.addEventListener("ai-room-context:updated", this.changed)
    this.observer = new MutationObserver(this.invalidate)
    if (this.sheet) this.observer.observe(this.sheet, {attributes: true, attributeFilter: ["open", "data-view"]})
    this.clear()
  }

  disconnect() {
    this.element.removeEventListener("toggle", this.invalidate)
    this.outer?.removeEventListener("toggle", this.invalidate)
    this.sheet?.removeEventListener("close", this.reset)
    document.removeEventListener("visibilitychange", this.invalidate)
    document.removeEventListener("turbo:before-cache", this.reset)
    document.removeEventListener("dialogue-policy:updated", this.changed)
    document.removeEventListener("ai-room-context:updated", this.changed)
    this.observer?.disconnect()
    this.operation?.abort()
    this.snapshot = null
    this.selected = null
  }

  active() {
    return this.element.isConnected && this.element.open && this.outer?.open && this.sheet?.open &&
      this.sheet.dataset.view === "room" && !document.hidden
  }

  clear(status = this.copyValue.initial) {
    this.operation?.abort()
    this.operation = null
    this.snapshot = null
    this.selected = null
    for (const target of [this.factsTarget, this.runsTarget, this.previewTarget]) target.replaceChildren()
    this.factsTarget.hidden = this.runsTarget.hidden = this.reviewTarget.hidden = true
    this.reviewTarget.open = false
    this.reviewedTarget.checked = false
    this.statusTarget.textContent = status
    this.element.removeAttribute("aria-busy")
    this.refresh()
  }

  refresh() {
    const busy = !!this.operation, s = this.snapshot
    this.loadTarget.disabled = busy
    this.stopTarget.hidden = !s?.stop_available
    this.stopTarget.disabled = busy || this.stopTarget.hidden
    this.takeoverTarget.hidden = !s?.takeover_candidates.length
    this.takeoverTarget.disabled = busy || this.takeoverTarget.hidden || !this.selected
    this.resumeTarget.hidden = !s?.resume_configuration
    this.resumeTarget.disabled = busy || this.resumeTarget.hidden || !this.reviewedTarget.checked
    this.reviewedTarget.disabled = busy || this.resumeTarget.hidden
    for (const button of this.runsTarget.querySelectorAll("button")) {
      button.disabled = busy
      button.setAttribute("aria-pressed", String(Number(button.dataset.runId) === this.selected?.id))
    }
  }

  start() {
    if (!this.active() || this.operation) return null
    const op = new AbortController()
    this.operation = op
    this.element.setAttribute("aria-busy", "true")
    this.refresh()
    return op
  }
  current(op) { return this.operation === op && !op.signal.aborted && this.active() }
  finish(op) {
    if (this.operation !== op) return
    this.operation = null
    this.element.removeAttribute("aria-busy")
    this.refresh()
  }

  async request(op, payload = null) {
    const url = new URL(this.urlValue, location.origin)
    if (url.origin !== location.origin) throw Error("request")
    const headers = {Accept: "application/json"}
    if (payload) {
      const token = document.querySelector('meta[name="csrf-token"]')?.content
      if (!token) throw Error("request")
      headers["X-CSRF-Token"] = token
      headers["Content-Type"] = "application/json"
    }
    const response = await fetch(url, {method: payload ? "POST" : "GET", headers,
      credentials: "same-origin", cache: "no-store", redirect: "error", signal: op.signal,
      ...(payload ? {body: JSON.stringify({automation: payload})} : {})})
    if (!response.ok) throw Error(response.status === 409 ? "stale" : "request")
    return response.json()
  }

  validResume(c, revision) {
    if (!c || c.expected_revision !== revision || !MODES.slice(1).includes(c.mode) ||
        ![c.goal_revision, c.max_turns, c.max_duration_seconds, c.max_spend_ticks].every(n => id(n)) ||
        typeof c.schedule?.timezone !== "string" || !Array.isArray(c.schedule.windows) ||
        c.schedule.windows.length < 1 || c.schedule.windows.length > 28 ||
        !c.schedule.windows.every(w => Array.isArray(w) && w.length === 3 &&
          id(w[0], 1, 7) && id(w[1], 0, 1439) && id(w[2], w[1] + 1, 1440)) ||
        !(c.instruction_revision === null || id(c.instruction_revision)) ||
        !(c.knowledge_receipt === null || (Array.isArray(c.knowledge_receipt?.ids) &&
          c.knowledge_receipt.ids.length >= 1 && c.knowledge_receipt.ids.length <= 16 &&
          c.knowledge_receipt.ids.every(n => id(n)) && /^[0-9a-f]{64}$/.test(c.knowledge_receipt.fingerprint)))) return false
    const s = c.script
    if (s?.version !== 1 || !ident(s.entry) || !Array.isArray(s.facts) || s.facts.length < 1 ||
        s.facts.length > 16 || !s.facts.every(ident) || !Array.isArray(s.steps) ||
        s.steps.length < 1 || s.steps.length > 16) return false
    return s.steps.every(step => {
      if (!ident(step?.id)) return false
      if (step.kind === "ask") return s.facts.includes(step.fact) && ident(step.next) && typeof step.question === "string"
      if (step.kind === "branch") return s.facts.includes(step.fact) && ident(step.if_true) && ident(step.if_false)
      if (step.kind === "complete") return step.requires && Object.entries(step.requires).length > 0 &&
        Object.entries(step.requires).every(([k,v]) => s.facts.includes(k) && typeof v === "boolean")
      return step.kind === "handoff" && REASONS.includes(step.reason)
    })
  }

  valid(r) {
    return offline(r) && MODES.includes(r.configured_mode) && id(r.revision, 0, 2147483646) &&
      ["not_required","pending","granted","revoked"].includes(r.peer_decision_at_revision) &&
      typeof r.historical_scope_available === "boolean" && typeof r.explicit_resume_required === "boolean" &&
      r.stop_available === (r.configured_mode !== "off") &&
      Array.isArray(r.takeover_candidates) && r.takeover_candidates.length <= 20 &&
      r.takeover_candidates.every(run => id(run.id) && id(run.sequence, 1, 8) && STATES.includes(run.state)) &&
      (!r.takeover_candidates.length || (r.stop_available && r.historical_scope_available)) &&
      (r.resume_configuration === null || (r.explicit_resume_required && r.historical_scope_available &&
        this.validResume(r.resume_configuration, r.revision)))
  }

  pair(dl, label, value) {
    const dt = document.createElement("dt"), dd = document.createElement("dd")
    dt.textContent = label
    dd.textContent = String(value)
    dl.append(dt, dd)
  }

  render(r) {
    this.snapshot = r
    const c = this.copyValue, o = c.owner
    this.pair(this.factsTarget, o.mode, c.modes[r.configured_mode])
    this.pair(this.factsTarget, o.revision, r.revision)
    this.pair(this.factsTarget, o.peer_decision, o["decision_" + r.peer_decision_at_revision])
    this.factsTarget.hidden = false
    for (const run of r.takeover_candidates) {
      const button = this.runTemplateTarget.content.firstElementChild.cloneNode(true)
      button.dataset.runId = String(run.id)
      button.querySelector("[data-run-label]").textContent = "#" + run.id + " · " +
        c.observation["state_" + run.state] + " · " + c.observation.sequence + " " + run.sequence
      this.runsTarget.append(button)
    }
    this.runsTarget.hidden = !r.takeover_candidates.length
    if (r.resume_configuration) this.renderResume(r.resume_configuration)
    this.statusTarget.textContent = r.stop_available ? (r.takeover_candidates.length ? c.choose_run : c.no_runs) :
      r.explicit_resume_required ? (r.resume_configuration ? c.resume_ready : c.resume_blocked) : c.not_configured
    this.refresh()
  }

  renderResume(config) {
    const c = this.copyValue, o = c.owner
    const dl = document.createElement("dl")
    dl.className = "sd-room-automation-summary__facts"
    this.pair(dl, o.mode, c.modes[config.mode])
    this.pair(dl, o.goal, config.goal_revision)
    this.pair(dl, o.turns, config.max_turns)
    this.pair(dl, o.duration, config.max_duration_seconds)
    this.pair(dl, o.budget, config.max_spend_ticks)
    this.pair(dl, o.schedule, config.schedule.timezone + "\n" + config.schedule.windows.map(w =>
      c.peer["day_" + w[0]] + " " + clock(w[1]) + "–" + clock(w[2])).join("\n"))
    this.pair(dl, o.instruction, config.instruction_revision ?? o.state_not_selected)
    this.pair(dl, o.knowledge, config.knowledge_receipt ? config.knowledge_receipt.ids.map(n => "K" + n).join(", ") : o.state_not_selected)
    this.pair(dl, o.entry_step, config.script.entry)
    this.pair(dl, o.fact_ids, config.script.facts.join(", "))
    this.previewTarget.append(dl)
    for (const step of config.script.steps) {
      const block = document.createElement("section"), heading = document.createElement("strong"), rows = document.createElement("dl")
      block.className = "sd-dialogue-observation__entry"
      rows.className = "sd-room-automation-summary__facts"
      heading.textContent = step.id + " · " + o["kind_" + step.kind]
      if (step.kind === "ask") {
        this.pair(rows, o.field_fact, step.fact)
        this.pair(rows, o.question, step.question)
        this.pair(rows, o.field_next, step.next)
      } else if (step.kind === "branch") {
        this.pair(rows, o.field_fact, step.fact)
        this.pair(rows, o.field_if_true, step.if_true)
        this.pair(rows, o.field_if_false, step.if_false)
      } else if (step.kind === "complete") {
        this.pair(rows, o.required_value, Object.entries(step.requires).map(([k,v]) =>
          k + " = " + o["value_" + v]).join("\n"))
      } else this.pair(rows, o.handoff_reason, c.peer["escalation_" + step.reason])
      block.append(heading, rows)
      this.previewTarget.append(block)
    }
    this.reviewTarget.hidden = false
  }

  async load() {
    if (!this.active() || this.operation) return
    this.clear(this.copyValue.loading)
    const op = this.start()
    if (!op) return
    try {
      const r = await this.request(op)
      if (!this.current(op)) return
      if (!this.valid(r)) throw Error("request")
      this.render(r)
    } catch (_) { if (this.current(op)) this.clear(this.copyValue.error) }
    finally { this.finish(op) }
  }

  chooseRun(event) {
    if (this.operation || !this.snapshot) return
    this.selected = this.snapshot.takeover_candidates.find(run => run.id === Number(event.currentTarget.dataset.runId)) || null
    this.refresh()
  }
  stop() { return this.execute("stop") }
  takeover() { return this.execute("takeover") }
  resume() { return this.execute("resume") }

  async execute(operation) {
    const s = this.snapshot, selected = this.selected
    if (!s || this.operation || (operation === "stop" && !s.stop_available) ||
        (operation === "takeover" && !selected) ||
        (operation === "resume" && (!s.resume_configuration || !this.reviewedTarget.checked))) return
    const op = this.start()
    if (!op) return
    const c = this.copyValue
    const payload = operation === "resume" ? {operation, configuration: {...s.resume_configuration, confirmed: true}} :
      {operation, confirmed: true, expected_revision: s.revision, ...(operation === "takeover" ?
        {run_id: selected.id, expected_sequence: selected.sequence} : {})}
    try {
      const accepted = await requestConfirmation({title: c.title,
        message: c["confirm_" + operation] + " · " + c.owner.revision + " " + s.revision +
          (operation === "takeover" ? " · #" + selected.id : ""),
        action: c[operation], danger: operation !== "resume", signal: op.signal})
      if (!accepted || !this.current(op) || this.snapshot !== s) return
      this.statusTarget.textContent = c.loading
      const r = await this.request(op, payload)
      if (!this.current(op)) return
      if (!offline(r) || r.revision !== s.revision + 1 ||
          (operation === "resume" ? r.configured_mode !== s.resume_configuration.mode ||
            r.peer_decision_at_revision !== "pending" || r.explicit_resume_required !== false :
            r.configured_mode !== "off" || r.explicit_resume_required !== true) ||
          (operation === "takeover" && (r.paused_run?.id !== selected.id ||
            r.paused_run.sequence !== selected.sequence + 1 || r.paused_run.state !== "paused" ||
            r.paused_run.stop_reason !== "human_takeover"))) throw Error("request")
      this.clear(c["done_" + operation] + " · " + c.owner.revision + " " + r.revision)
      this.element.dispatchEvent(new CustomEvent("dialogue-policy:updated", {bubbles: true}))
      this.loadTarget.focus()
    } catch (error) {
      if (this.current(op)) this.clear(error.message === "stale" ? c.changed : c.error)
    } finally { this.finish(op) }
  }
}
