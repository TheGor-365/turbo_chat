import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/confirmation_dialog"

const MODES = ["off", "suggest", "auto_limited", "autonomous"]
const DECISIONS = ["not_required", "pending", "granted", "revoked"]
const STATES = ["not_selected", "current", "stale"]
const integer = (n, min, max = 2147483647) => Number.isSafeInteger(n) && n >= min && n <= max
const number = value => /^[0-9]+$/.test(value) ? Number(value) : NaN
const clock = n => String(Math.floor(n / 60)).padStart(2, "0") + ":" + String(n % 60).padStart(2, "0")
const minute = value => {
  if (!/^(?:[01][0-9]|2[0-3]):[0-5][0-9]$|^24:00$/.test(value)) return NaN
  const [h, m] = value.split(":").map(Number)
  return h * 60 + m
}

// Test-only policy editor: no provider, worker, auto-Send or authorization changes.
export default class extends Controller {
  static targets = ["status", "editor", "revision", "goal", "decision", "mode", "activeFields",
    "turns", "duration", "budget", "timezone", "windows", "add", "windowTemplate",
    "newScript", "existingScript", "question", "questions", "instruction", "knowledge", "reason", "load", "save"]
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
    if (this.sheet) this.observer.observe(this.sheet, {attributes: true, attributeFilter: ["open", "data-view"]})
    this.clear()
  }

  disconnect() {
    this.fold?.removeEventListener("toggle", this.invalidate)
    this.sheet?.removeEventListener("close", this.cache)
    document.removeEventListener("visibilitychange", this.invalidate)
    document.removeEventListener("turbo:before-cache", this.cache)
    this.observer?.disconnect()
    this.operation?.abort()
  }

  active() {
    return this.element.isConnected && this.fold?.open && this.sheet?.open &&
      this.sheet.dataset.view === "room" && !document.hidden
  }

  guardEnter(event) {
    if (event.key === "Enter" && event.target instanceof HTMLInputElement) event.preventDefault()
  }

  clear(status = this.copyValue.initial) {
    this.operation?.abort()
    this.operation = null
    this.snapshot = null
    this.mode = "off"
    this.locked = false
    this.dirty = false
    this.editorTarget.hidden = true
    this.windowsTarget.replaceChildren()
    this.questionsTarget.replaceChildren()
    for (const field of [this.turnsTarget, this.durationTarget, this.budgetTarget, this.timezoneTarget, this.questionTarget]) field.value = ""
    for (const field of [this.revisionTarget, this.goalTarget, this.decisionTarget, this.instructionTarget, this.knowledgeTarget]) field.textContent = ""
    this.statusTarget.textContent = status
    this.element.removeAttribute("aria-busy")
    this.refresh()
  }

  validSnapshot(result) {
    if (!result || result.origin !== "offline" || result.runtime_status !== "unavailable" ||
        result.actual_auto_send_authorized !== false || result.actual_spend_authorized !== false ||
        !MODES.includes(result.configured_mode) || !DECISIONS.includes(result.peer_decision_at_revision) ||
        !integer(result.revision, 0) || typeof result.explicit_resume_required !== "boolean" ||
        result.editor?.current_goal_source !== "personal_dialogue_goal" ||
        !(result.editor.current_goal_revision === null || integer(result.editor.current_goal_revision, 1))) return false
    const config = result.editor.configuration
    if (result.configured_mode === "off") return config === null
    return integer(result.goal_revision, 1) && integer(result.max_turns, 1) &&
      integer(result.max_duration_seconds, 1) && integer(result.max_spend_ticks, 1, Number.MAX_SAFE_INTEGER) &&
      typeof config?.schedule?.timezone === "string" && Array.isArray(config.schedule.windows) &&
      config.schedule.windows.length > 0 && config.schedule.windows.length <= 28 &&
      config.schedule.windows.every(w => Array.isArray(w) && w.length === 3 &&
        integer(w[0], 1, 7) && integer(w[1], 0, 1439) && integer(w[2], w[1] + 1, 1440)) &&
      config.script?.version === 1 && Array.isArray(config.script.steps) &&
      STATES.includes(config.instruction_state) && STATES.includes(config.knowledge_state) &&
      (config.instruction_state !== "current" || integer(config.instruction_revision, 1)) &&
      (config.knowledge_state !== "current" || (Array.isArray(config.knowledge_receipt?.ids) &&
        config.knowledge_receipt.ids.every(id => integer(id, 1, Number.MAX_SAFE_INTEGER)) &&
        /^[0-9a-f]{64}$/.test(config.knowledge_receipt.fingerprint)))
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

  async request(op, method, payload) {
    const url = new URL(this.urlValue, window.location.origin)
    if (url.origin !== window.location.origin) throw new Error("request")
    const headers = {Accept: "application/json"}
    if (method === "GET") url.searchParams.set("view", "editor")
    else {
      const token = document.querySelector('meta[name="csrf-token"]')?.content
      if (!token) throw new Error("request")
      headers["Content-Type"] = "application/json"
      headers["X-CSRF-Token"] = token
    }
    const response = await fetch(url, {method, headers, credentials: "same-origin", cache: "no-store",
      redirect: "error", signal: op.signal, ...(payload ? {body: JSON.stringify(payload)} : {})})
    if (!response.ok) throw new Error(response.status === 409 ? "stale" : "request")
    return response.json()
  }

  async load() {
    const op = this.start()
    if (!op) return
    try {
      if (this.dirty) {
        const accepted = await requestConfirmation({title: this.copyValue.title, message: this.copyValue.discard,
          action: this.copyValue.load_short, signal: op.signal})
        if (!accepted || !this.current(op)) return
      }
      this.statusTarget.textContent = this.copyValue.loading
      const result = await this.request(op, "GET")
      if (!this.current(op)) return
      if (!this.validSnapshot(result)) throw new Error("request")
      this.render(result)
    } catch (_) {
      if (this.current(op)) {
        this.locked = true
        this.statusTarget.textContent = this.copyValue.error
      }
    } finally { this.finish(op) }
  }

  render(result) {
    this.snapshot = result
    this.mode = result.configured_mode
    this.locked = false
    this.dirty = false
    const config = result.editor.configuration
    const copy = this.copyValue
    this.revisionTarget.textContent = String(result.revision)
    this.goalTarget.textContent = result.editor.current_goal_revision === null ? copy.none :
      String(result.editor.current_goal_revision)
    this.decisionTarget.textContent = copy["decision_" + result.peer_decision_at_revision]
    this.turnsTarget.value = result.max_turns ?? ""
    this.durationTarget.value = result.max_duration_seconds ?? ""
    this.budgetTarget.value = result.max_spend_ticks ?? ""
    this.timezoneTarget.value = config?.schedule.timezone || ""
    this.windowsTarget.replaceChildren()
    for (const w of config?.schedule.windows || []) this.insertWindow(w)
    if (!config) this.insertWindow()
    this.questionTarget.value = ""
    this.questionsTarget.replaceChildren()
    for (const step of config?.script.steps || []) {
      if (step.kind !== "ask") continue
      const li = document.createElement("li")
      li.textContent = step.question
      this.questionsTarget.append(li)
    }
    this.newScriptTarget.hidden = !!config
    this.existingScriptTarget.hidden = !config
    this.instructionTarget.textContent = copy["state_" + (config?.instruction_state || "not_selected")] +
      (config?.instruction_state === "current" ? " · " + config.instruction_revision : "")
    this.knowledgeTarget.textContent = copy["state_" + (config?.knowledge_state || "not_selected")] +
      (config?.knowledge_state === "current" ? " · " + config.knowledge_receipt.ids.length : "")
    this.editorTarget.hidden = false
    this.statusTarget.textContent = ""
    this.refresh()
  }

  chooseMode(event) {
    const mode = event.currentTarget.dataset.mode
    if (!this.snapshot || this.operation || this.locked || !MODES.includes(mode)) return
    if (mode !== this.mode) { this.mode = mode; this.changed() }
  }

  changed() {
    if (!this.snapshot || this.operation || this.locked) return
    this.dirty = true
    this.refresh()
  }

  insertWindow(window = [null, null, null]) {
    const row = this.windowTemplateTarget.content.firstElementChild.cloneNode(true)
    row.querySelector("[data-window-day]").value = window[0] ?? ""
    row.querySelector("[data-window-from]").value = window[1] === null ? "" : clock(window[1])
    row.querySelector("[data-window-until]").value = window[2] === null ? "" : clock(window[2])
    this.windowsTarget.append(row)
  }

  addWindow() {
    if (this.operation || this.locked || this.windowsTarget.children.length >= 28) return
    this.insertWindow()
    this.changed()
    this.windowsTarget.lastElementChild.querySelector("input").focus()
  }

  removeWindow(event) {
    if (this.operation || this.locked || this.windowsTarget.children.length <= 1) return
    event.currentTarget.closest(".sd-dialogue-owner-editor__window").remove()
    this.changed()
    this.addTarget.focus()
  }

  payload() {
    if (!this.snapshot || this.locked || !integer(this.snapshot.revision, 0, 2147483646)) return null
    const result = {mode: this.mode, expected_revision: this.snapshot.revision, confirmed: true}
    if (this.mode === "off") return result
    const editor = this.snapshot.editor
    const config = editor.configuration
    if (this.snapshot.explicit_resume_required || !integer(editor.current_goal_revision, 1) ||
        (config && this.snapshot.goal_revision !== editor.current_goal_revision) ||
        config?.instruction_state === "stale" || config?.knowledge_state === "stale") return null
    const max_turns = number(this.turnsTarget.value)
    const max_duration_seconds = number(this.durationTarget.value)
    const max_spend_ticks = number(this.budgetTarget.value)
    if (!integer(max_turns, 1) || !integer(max_duration_seconds, 1) ||
        !integer(max_spend_ticks, 1, Number.MAX_SAFE_INTEGER)) return null
    const timezone = this.timezoneTarget.value.trim()
    if (!timezone || timezone.length > 100) return null
    const windows = Array.from(this.windowsTarget.children, row => [
      number(row.querySelector("[data-window-day]").value), minute(row.querySelector("[data-window-from]").value),
      minute(row.querySelector("[data-window-until]").value)])
    if (!windows.length || windows.length > 28 || windows.some(w =>
      !integer(w[0], 1, 7) || !integer(w[1], 0, 1439) || !integer(w[2], w[1] + 1, 1440))) return null
    windows.sort((a, b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2])
    if (windows.some((w, i) => i > 0 && windows[i-1][0] === w[0] && windows[i-1][2] > w[1])) return null
    let script = config?.script
    if (!script) {
      const question = this.questionTarget.value.trim()
      if (!question || Array.from(question).length > 500 || new TextEncoder().encode(question).length > 2000) return null
      script = {version: 1, entry: "ask", facts: ["required_fact"], steps: [
        {id: "ask", kind: "ask", fact: "required_fact", question, next: "decision"},
        {id: "decision", kind: "branch", fact: "required_fact", if_true: "goal", if_false: "handoff"},
        {id: "goal", kind: "complete", requires: {required_fact: true}},
        {id: "handoff", kind: "handoff", reason: "missing_required_fact"}]}
    }
    return {...result, goal_revision: editor.current_goal_revision, max_turns, max_duration_seconds,
      max_spend_ticks, schedule: {timezone, windows}, script,
      ...(config?.instruction_state === "current" ? {instruction_revision: config.instruction_revision} : {}),
      ...(config?.knowledge_state === "current" ? {knowledge_receipt: config.knowledge_receipt} : {})}
  }

  refresh() {
    const busy = !!this.operation
    const copy = this.copyValue
    const config = this.snapshot?.editor.configuration
    const enabled = !!this.snapshot && !busy && !this.locked
    this.loadTarget.disabled = busy
    this.activeFieldsTarget.hidden = this.mode === "off"
    for (const button of this.modeTargets) {
      button.setAttribute("aria-pressed", String(button.dataset.mode === this.mode))
      button.disabled = !enabled || (this.snapshot?.explicit_resume_required && button.dataset.mode !== "off")
    }
    for (const field of this.activeFieldsTarget.querySelectorAll("input,textarea,button")) field.disabled = !enabled || this.mode === "off"
    this.addTarget.disabled = !enabled || this.mode === "off" || this.windowsTarget.children.length >= 28
    for (const button of this.windowsTarget.querySelectorAll("button")) button.disabled = !enabled || this.windowsTarget.children.length <= 1
    let reason = ""
    if (this.snapshot?.explicit_resume_required) reason = copy.resume
    else if (this.locked) reason = copy.reload_required
    else if (this.mode !== "off") {
      if (!this.snapshot?.editor.current_goal_revision) reason = copy.goal_required
      else if (config && this.snapshot.goal_revision !== this.snapshot.editor.current_goal_revision) reason = copy.goal_changed
      else if (config?.instruction_state === "stale" || config?.knowledge_state === "stale") reason = copy.dependencies_stale
      else if (!this.payload()) reason = copy.invalid
    }
    this.reasonTarget.textContent = reason
    this.saveTarget.disabled = !enabled || !this.dirty || !this.payload()
  }

  async save() {
    const payload = this.payload()
    if (!payload || this.saveTarget.disabled) return
    const before = this.snapshot
    const op = this.start()
    if (!op) return
    const copy = this.copyValue
    try {
      const accepted = await requestConfirmation({title: copy.title,
        message: copy.confirm + " " + copy.revision + " " + payload.expected_revision + " · " + copy.modes[payload.mode],
        action: copy.save_short, danger: payload.mode === "off", signal: op.signal})
      if (!accepted || !this.current(op) || this.snapshot !== before ||
          JSON.stringify(this.payload()) !== JSON.stringify(payload)) return
      this.statusTarget.textContent = copy.saving
      const result = await this.request(op, "PATCH", {automation: payload})
      if (!this.current(op)) return
      if (result?.origin !== "offline" || result.runtime_status !== "unavailable" ||
          result.actual_auto_send_authorized !== false || result.actual_spend_authorized !== false ||
          result.configured_mode !== payload.mode ||
          result.revision !== before.revision + (before.configured_mode === "off" && payload.mode === "off" ? 0 : 1)) {
        throw new Error("request")
      }
      this.clear(copy.saved + " " + copy.revision + " " + result.revision)
      this.loadTarget.focus()
    } catch (error) {
      if (this.current(op)) {
        this.locked = true
        this.statusTarget.textContent = error.message === "stale" ? copy.stale : copy.error
      }
    } finally { this.finish(op) }
  }
}
