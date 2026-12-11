import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/confirmation_dialog"

const id = (n, min = 1) => Number.isSafeInteger(n) && n >= min
const MODES = ["off", "suggest", "auto_limited", "autonomous"]
const STATES = ["eligible", "queue_planned", "context_planned", "policy_checked", "awaiting_approval",
  "generation_planned", "validation_pending", "validated", "simulation_completed", "paused", "escalated", "failed"]
const REASONS = ["unapproved_commitment", "payment_or_refund", "missing_required_fact", "human_takeover",
  "permission_changed", "limit_exhausted", "goal_not_met"]
const RECEIPTS = ["not_recorded", "pending", "acknowledged"]
const TRANSPORT = ["ready", "simulated_in_flight", "simulated_pre_dispatch_failed", "simulated_accepted",
  "simulated_rejected", "simulated_uncertain"]
const identifier = value => typeof value === "string" && /^[a-z][a-z0-9_]{0,39}$/.test(value)
const date = value => typeof value === "string" && value.length <= 40 && Number.isFinite(Date.parse(value))
const offline = result => result?.origin === "offline" && result.runtime_status === "unavailable" &&
  result.actual_auto_send_authorized === false && result.actual_spend_authorized === false

export default class extends Controller {
  static targets = ["historyRows", "historyStatus", "historyLoad", "historyMore", "simulationStatus",
    "inputs", "version", "sources", "facts", "result", "simulationLoad", "run", "sourceTemplate", "factTemplate"]
  static values = {historyUrl: String, simulationUrl: String, copy: Object}

  connect() {
    this.outer = this.element.parentElement.closest("details")
    this.sheet = this.element.closest("dialog")
    this.invalidate = () => { if (!this.active()) this.clear() }
    this.reset = () => this.clear()
    this.changedContext = () => {
      if (this.inputsSnapshot || this.page || this.operation) this.clear(this.copyValue.changed)
    }
    this.element.addEventListener("toggle", this.invalidate)
    this.outer?.addEventListener("toggle", this.invalidate)
    this.sheet?.addEventListener("close", this.reset)
    document.addEventListener("visibilitychange", this.invalidate)
    document.addEventListener("turbo:before-cache", this.reset)
    document.addEventListener("ai-room-context:updated", this.changedContext)
    document.addEventListener("dialogue-policy:updated", this.changedContext)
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
    document.removeEventListener("ai-room-context:updated", this.changedContext)
    document.removeEventListener("dialogue-policy:updated", this.changedContext)
    this.observer?.disconnect()
    this.operation?.abort()
    this.inputsSnapshot = null
    this.page = null
  }

  active() {
    return this.element.isConnected && this.element.open && this.outer?.open && this.sheet?.open &&
      this.sheet.dataset.view === "room" && !document.hidden
  }

  clear(status = "") {
    this.operation?.abort()
    this.operation = null
    this.page = null
    this.historyRowsTarget.replaceChildren()
    this.historyRowsTarget.hidden = true
    this.historyStatusTarget.textContent = status
    this.clearInputs(status)
    this.element.removeAttribute("aria-busy")
    this.refresh()
  }

  clearInputs(status = "") {
    this.inputsSnapshot = null
    this.source = null
    this.selectedFacts = new Map()
    this.inputsTarget.hidden = true
    this.versionTarget.textContent = ""
    this.sourcesTarget.replaceChildren()
    this.factsTarget.replaceChildren()
    this.clearResult()
    this.simulationStatusTarget.textContent = status
  }

  clearResult() {
    this.resultTarget.replaceChildren()
    this.resultTarget.hidden = true
  }

  refresh() {
    const busy = !!this.operation
    this.historyLoadTarget.disabled = busy
    this.historyMoreTarget.hidden = !this.page?.more
    this.historyMoreTarget.disabled = busy || !this.page?.more
    this.simulationLoadTarget.disabled = busy
    this.runTarget.disabled = busy || !this.inputsSnapshot || !this.source
    for (const input of this.sourcesTarget.querySelectorAll("input")) {
      input.disabled = busy
      input.checked = Number(input.dataset.sourceId) === this.source?.id
    }
    for (const button of this.factsTarget.querySelectorAll("button")) {
      button.disabled = busy
      const fact = button.closest("[data-fact-id]").dataset.factId
      const value = this.selectedFacts.has(fact) ? String(this.selectedFacts.get(fact)) : "unknown"
      button.setAttribute("aria-pressed", String(button.dataset.factValue === value))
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

  async request(op, endpoint, method = "GET", payload = null, query = {}) {
    const url = new URL(endpoint, location.origin)
    if (url.origin !== location.origin) throw Error("request")
    for (const [key, value] of Object.entries(query)) url.searchParams.set(key, String(value))
    const headers = {Accept: "application/json"}
    if (method === "POST") {
      const token = document.querySelector('meta[name="csrf-token"]')?.content
      if (!token) throw Error("request")
      headers["X-CSRF-Token"] = token
      headers["Content-Type"] = "application/json"
    }
    const response = await fetch(url, {method, headers, signal: op.signal, credentials: "same-origin",
      cache: "no-store", redirect: "error", ...(payload ? {body: JSON.stringify(payload)} : {})})
    if (!response.ok) {
      // Only the exact test-preview endpoint and allowlisted server error
      // may produce the expiry notice; never infer expiry from client time.
      if (method === "POST" && endpoint === this.simulationUrlValue &&
          response.status === 422 && response.headers.get("Content-Type")?.includes("application/json")) {
        const detail = await response.json().catch(() => null)
        if (detail?.error === "event_expired") throw Error("event_expired")
      }
      throw Error(response.status === 409 ? "stale" : "request")
    }
    return response.json()
  }

  pair(dl, label, value) {
    const dt = document.createElement("dt"), dd = document.createElement("dd")
    dt.textContent = label
    dd.textContent = String(value)
    dl.append(dt, dd)
  }
  reason(value) {
    return value === "goal_not_met" ? this.copyValue.goal_not_met : this.copyValue.reasons["escalation_" + value]
  }

  loadHistory() { return this.history({after_revision: 0, after_event_id: 0, after_run_id: 0}) }
  moreHistory() { if (this.page?.more) return this.history(this.page.cursors) }
  async history(cursors) {
    const op = this.start()
    if (!op) return
    this.historyStatusTarget.textContent = this.copyValue.loading
    try {
      const result = await this.request(op, this.historyUrlValue, "GET", null, cursors)
      if (!this.current(op)) return
      const streams = [result?.mode_changes, result?.simulation_events, result?.simulations]
      if (!offline(result) || result.actual_delivery_authorized !== false ||
          streams.some(rows => !Array.isArray(rows) || rows.length > 10) ||
          !["more_revisions", "more_events", "more_runs"].every(k => typeof result[k] === "boolean") ||
          !["next_revision", "next_event_id", "next_run_id"].every(k => id(result[k], 0))) throw Error("request")
      const next = {after_revision: result.next_revision, after_event_id: result.next_event_id, after_run_id: result.next_run_id}
      if (Object.keys(cursors).some(k => next[k] < cursors[k]) ||
          (result.more_revisions && next.after_revision <= cursors.after_revision) ||
          (result.more_events && next.after_event_id <= cursors.after_event_id) ||
          (result.more_runs && next.after_run_id <= cursors.after_run_id)) throw Error("request")
      const content = document.createDocumentFragment(), c = this.copyValue
      const card = (title) => {
        const section = document.createElement("section"), heading = document.createElement("strong"), dl = document.createElement("dl")
        section.className = "sd-dialogue-observation__entry"
        heading.textContent = title
        dl.className = "sd-room-automation-summary__facts"
        section.append(heading, dl)
        content.append(section)
        return dl
      }
      for (const [rows, kind] of [[result.mode_changes, "mode_change"], [result.simulation_events, "stop"]]) {
        for (const row of rows) {
          const receipt = row?.receipt, event = receipt?.event
          if (!event || event.origin !== "offline" || event.status !== "recorded" || !id(event.policy_revision) ||
              !RECEIPTS.includes(receipt.receipt_status) || receipt.delivery_status !== "not_attempted" ||
              row.delivery_status !== "not_attempted" ||
              (row.transport && (!TRANSPORT.includes(row.transport.simulation_state) ||
                row.transport.delivery_status !== "not_attempted"))) throw Error("request")
          if (kind === "mode_change" ? event.kind !== kind || !MODES.includes(event.old_mode) || !MODES.includes(event.new_mode) :
              !["simulation_escalation", "simulation_failure"].includes(event.kind) || !REASONS.includes(event.reason)) throw Error("request")
          const dl = card(c["kind_" + event.kind])
          this.pair(dl, c.revision, event.policy_revision)
          if (kind === "mode_change") {
            this.pair(dl, c.mode, c.modes[event.old_mode] + " → " + c.modes[event.new_mode])
          } else this.pair(dl, c.reason, this.reason(event.reason))
          this.pair(dl, c.receipt, c["receipt_" + receipt.receipt_status])
          if (row.transport) this.pair(dl, c.transport, c["transport_" + row.transport.simulation_state])
          this.pair(dl, c.delivery, c.not_attempted)
        }
      }
      for (const run of result.simulations) {
        if (!id(run.id) || !id(run.policy_revision) || !id(run.sequence) || !STATES.includes(run.state) ||
            !(run.stop_reason === null || REASONS.includes(run.stop_reason))) throw Error("request")
        const dl = card(c.run_record + " #" + run.id)
        this.pair(dl, c.revision, run.policy_revision)
        this.pair(dl, c.state, c["state_" + run.state])
        this.pair(dl, c.sequence, run.sequence)
        if (run.stop_reason) this.pair(dl, c.reason, this.reason(run.stop_reason))
      }
      this.historyRowsTarget.replaceChildren(content)
      this.historyRowsTarget.hidden = !this.historyRowsTarget.children.length
      this.page = {cursors: next, more: result.more_revisions || result.more_events || result.more_runs}
      this.historyStatusTarget.textContent = this.historyRowsTarget.hidden ? c.empty_history : ""
    } catch (_) {
      if (this.current(op)) {
        this.page = null
        this.historyRowsTarget.replaceChildren()
        this.historyRowsTarget.hidden = true
        this.historyStatusTarget.textContent = this.copyValue.error
      }
    } finally { this.finish(op) }
  }

  async loadSimulation() {
    const op = this.start()
    if (!op) return
    this.clearInputs(this.copyValue.loading)
    try {
      const result = await this.request(op, this.simulationUrlValue)
      if (!this.current(op)) return
      if (!offline(result) || !id(result.revision, 0) || !MODES.includes(result.configured_mode) ||
          typeof result.review_available !== "boolean") throw Error("request")
      if (!result.review_available) {
        this.simulationStatusTarget.textContent = this.copyValue.unavailable
        return
      }
      if (!id(result.revision) || !id(result.consent_event_id) || !/^[0-9a-f]{64}$/.test(result.script_sha256) ||
          !Array.isArray(result.facts) || result.facts.length < 1 || result.facts.length > 16 ||
          !result.facts.every(identifier) || new Set(result.facts).size !== result.facts.length ||
          !Array.isArray(result.source_candidates) || result.source_candidates.length > 20 ||
          result.source_candidates.some(s => !id(s.id) || !date(s.created_at) || !date(s.source_version)) ||
          new Set(result.source_candidates.map(s => s.id)).size !== result.source_candidates.length) throw Error("request")
      this.inputsSnapshot = result
      this.versionTarget.textContent = this.copyValue.revision + " " + result.revision + " · " + this.copyValue.modes[result.configured_mode]
      for (const source of result.source_candidates) {
        const row = this.sourceTemplateTarget.content.firstElementChild.cloneNode(true)
        row.querySelector("input").dataset.sourceId = String(source.id)
        row.querySelector("[data-source-label]").textContent = this.copyValue.source + " #" + source.id
        row.querySelector("[data-source-time]").textContent = source.created_at
        this.sourcesTarget.append(row)
      }
      for (const fact of result.facts) {
        const row = this.factTemplateTarget.content.firstElementChild.cloneNode(true)
        row.dataset.factId = fact
        row.querySelector("[data-fact-label]").textContent = fact
        row.querySelector('[role="group"]').setAttribute("aria-label", fact)
        this.factsTarget.append(row)
      }
      this.inputsTarget.hidden = false
      this.simulationStatusTarget.textContent = result.source_candidates.length ? "" : this.copyValue.no_sources
    } catch (_) { if (this.current(op)) this.clearInputs(this.copyValue.error) }
    finally { this.finish(op) }
  }

  chooseSource(event) {
    if (this.operation || !this.inputsSnapshot) return
    const input = event.currentTarget
    this.source = input.checked ? this.inputsSnapshot.source_candidates.find(s => s.id === Number(input.dataset.sourceId)) : null
    this.clearResult()
    this.refresh()
  }
  chooseFact(event) {
    if (this.operation || !this.inputsSnapshot) return
    const button = event.currentTarget, fact = button.closest("[data-fact-id]").dataset.factId
    if (!this.inputsSnapshot.facts.includes(fact)) return
    if (button.dataset.factValue === "unknown") this.selectedFacts.delete(fact)
    else this.selectedFacts.set(fact, button.dataset.factValue === "true")
    this.clearResult()
    this.refresh()
  }

  async simulate() {
    const snapshot = this.inputsSnapshot, source = this.source
    if (!snapshot || !source || this.operation) return
    const op = this.start()
    if (!op) return
    const c = this.copyValue
    const facts = Object.fromEntries(this.selectedFacts)
    try {
      const accepted = await requestConfirmation({title: c.simulation, message: c.confirm + " · " + c.revision +
        " " + snapshot.revision + " · " + c.source + " #" + source.id,
        action: c.run, signal: op.signal})
      if (!accepted || !this.current(op)) return
      this.clearResult()
      this.simulationStatusTarget.textContent = c.loading
      const result = await this.request(op, this.simulationUrlValue, "POST", {automation: {
        confirmed: true, expected_revision: snapshot.revision, expected_consent_event_id: snapshot.consent_event_id,
        expected_script_sha256: snapshot.script_sha256, source_message_id: source.id, source_version: source.source_version, facts}})
      if (!this.current(op)) return
      if (!offline(result) || result.revision !== snapshot.revision || result.synthetic_facts !== true ||
          result.persisted !== false || !["ask", "goal_met", "handoff"].includes(result.status) ||
          !identifier(result.step_id) || !(result.fact_id === null || snapshot.facts.includes(result.fact_id)) ||
          !(result.reason === null || REASONS.includes(result.reason)) ||
          !(result.question === null || typeof result.question === "string")) throw Error("request")
      this.pair(this.resultTarget, c.outcome, c["outcome_" + result.status])
      this.pair(this.resultTarget, c.step, result.step_id)
      if (result.fact_id) this.pair(this.resultTarget, c.fact, result.fact_id)
      if (result.question) this.pair(this.resultTarget, c.question, result.question)
      if (result.reason) this.pair(this.resultTarget, c.reason, this.reason(result.reason))
      this.pair(this.resultTarget, c.delivery, c.not_attempted)
      this.resultTarget.hidden = false
      this.simulationStatusTarget.textContent = ""
    } catch (error) {
      if (this.current(op)) this.clearInputs(error.message === "event_expired" ? c.source_expired :
        error.message === "stale" ? c.changed : c.error)
    } finally { this.finish(op) }
  }
}
