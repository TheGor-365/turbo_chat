import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/confirmation_dialog"

const MODES = ["off", "suggest", "auto_limited", "autonomous"]
const DECISIONS = ["not_required", "pending", "granted", "revoked"]
const STATES = ["not_selected", "current", "stale"]
const KINDS = ["ask", "branch", "complete", "handoff"]
const REASONS = ["unapproved_commitment", "payment_or_refund", "missing_required_fact",
  "human_takeover", "permission_changed", "limit_exhausted"]
const identifier = value => typeof value === "string" && /^[a-z][a-z0-9_]{0,39}$/.test(value)
const guidedScript = question => ({version: 1, entry: "ask", facts: ["required_fact"], steps: [
  {id: "ask", kind: "ask", fact: "required_fact", question, next: "decision"},
  {id: "decision", kind: "branch", fact: "required_fact", if_true: "goal", if_false: "handoff"},
  {id: "goal", kind: "complete", requires: {required_fact: true}},
  {id: "handoff", kind: "handoff", reason: "missing_required_fact"}]})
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
    "newScript", "existingScript", "question", "questions", "instruction", "knowledge", "reason", "load", "save",
    "editGraph", "graph", "facts", "entry", "steps", "addStep", "stepTemplate", "requirementTemplate", "graphError",
    "dependencyFold", "chooseDependencies", "dependencyPanel", "includeInstruction", "instructionChoice", "selectionCount",
    "inventory", "moreKnowledge", "clearKnowledge", "reviewDependencies", "dependencyPreview", "dependencyStatus", "knowledgeTemplate"]
  static values = { url: String, copy: Object, dependenciesUrl: String, inventoryUrl: String, instructionUrl: String }

  connect() {
    this.fold = this.element.closest("details")
    this.sheet = this.element.closest("dialog")
    this.invalidate = () => { if (!this.active()) this.clear() }
    this.cache = () => this.clear()
    this.fold?.addEventListener("toggle", this.invalidate)
    this.sheet?.addEventListener("close", this.cache)
    document.addEventListener("visibilitychange", this.invalidate)
    document.addEventListener("turbo:before-cache", this.cache)
    this.contextChanged = () => { if (this.dependencyEditing) this.clear(this.copyValue.dependencies_changed) }
    document.addEventListener("ai-room-context:updated", this.contextChanged)
    this.policyChanged = event => { if (event.target !== this.element && (this.snapshot || this.operation)) this.clear(this.copyValue.stale) }
    document.addEventListener("dialogue-policy:updated", this.policyChanged)
    this.observer = new MutationObserver(this.invalidate)
    if (this.sheet) this.observer.observe(this.sheet, {attributes: true, attributeFilter: ["open", "data-view"]})
    this.clear()
  }

  disconnect() {
    this.fold?.removeEventListener("toggle", this.invalidate)
    this.sheet?.removeEventListener("close", this.cache)
    document.removeEventListener("visibilitychange", this.invalidate)
    document.removeEventListener("turbo:before-cache", this.cache)
    document.removeEventListener("ai-room-context:updated", this.contextChanged)
    document.removeEventListener("dialogue-policy:updated", this.policyChanged)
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
    this.resetGraph()
    this.resetDependencies()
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

  async request(op, method, payload, endpoint = this.urlValue, query = null) {
    const url = new URL(endpoint, window.location.origin)
    if (url.origin !== window.location.origin) throw new Error("request")
    const headers = {Accept: "application/json"}
    if (method === "GET") {
      if (endpoint === this.urlValue) url.searchParams.set("view", "editor")
      if (query) for (const [key, value] of Object.entries(query)) url.searchParams.set(key, value)
    } else {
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
    this.resetGraph()
    this.resetDependencies()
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

  changed(event) {
    // Checkbox input bubbles before change. Do not re-render its checked
    // state from the old Map before its dedicated selection action runs.
    if (event?.target?.matches?.("[data-knowledge-id], [data-dialogue-owner-editor-target='includeInstruction']")) return
    if (!this.snapshot || this.operation || this.locked) return
    for (const step of this.stepsTarget.children) {
      step.querySelector("[data-step-caption]").textContent = step.querySelector('[data-step-field="id"]').value
    }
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

  resetGraph() {
    this.graphEditing = false
    this.graphTarget.hidden = true
    this.editGraphTarget.hidden = false
    this.factsTarget.value = ""
    this.entryTarget.value = ""
    this.stepsTarget.replaceChildren()
    this.graphErrorTarget.textContent = ""
  }

  editGraph() {
    if (!this.snapshot || this.operation || this.locked || this.graphEditing) return
    const script = this.snapshot.editor.configuration?.script || guidedScript(this.questionTarget.value.trim())
    this.graphEditing = true
    this.factsTarget.value = script.facts.join(", ")
    this.entryTarget.value = script.entry
    this.stepsTarget.replaceChildren()
    for (const step of script.steps) this.insertStep(step)
    this.newScriptTarget.hidden = true
    this.existingScriptTarget.hidden = true
    this.editGraphTarget.hidden = true
    this.graphTarget.hidden = false
    // Opening the editor is not a modification or publication.
    this.refresh()
    this.factsTarget.focus()
  }

  insertStep(step, open = false) {
    const template = this.stepTemplateTargets.find(t => t.dataset.kind === step.kind)
    if (!template) return
    const row = template.content.firstElementChild.cloneNode(true)
    row.open = open
    for (const field of row.querySelectorAll("[data-step-field]")) {
      field.value = step[field.dataset.stepField] ?? ""
    }
    row.querySelector("[data-step-caption]").textContent = step.id || ""
    if (step.kind === "handoff") {
      for (const button of row.querySelectorAll("[data-reason]")) {
        button.setAttribute("aria-pressed", String(button.dataset.reason === step.reason))
      }
    }
    if (step.kind === "complete") {
      const requires = Object.entries(step.requires || {})
      for (const [fact, value] of requires) this.insertRequirement(row, fact, value)
      if (!requires.length) this.insertRequirement(row)
    }
    this.stepsTarget.append(row)
    return row
  }

  addStep(event) {
    const kind = event.currentTarget.dataset.kind
    if (!this.graphEditing || this.operation || this.locked || this.stepsTarget.children.length >= 16 || !KINDS.includes(kind)) return
    const row = this.insertStep({kind}, true)
    this.changed()
    row.querySelector("input").focus()
  }

  removeStep(event) {
    if (this.operation || this.locked || this.stepsTarget.children.length <= 1) return
    event.currentTarget.closest("[data-step-kind]").remove()
    this.changed()
    this.addStepTargets[0].focus()
  }

  insertRequirement(row, fact = "", value = null) {
    const item = this.requirementTemplateTarget.content.firstElementChild.cloneNode(true)
    item.querySelector("[data-requirement-fact]").value = fact
    for (const button of item.querySelectorAll("[data-required-value]")) {
      button.setAttribute("aria-pressed", String(value !== null && button.dataset.requiredValue === String(value)))
    }
    row.querySelector("[data-requirements]").append(item)
    return item
  }

  addRequirement(event) {
    if (this.operation || this.locked) return
    const row = event.currentTarget.closest("[data-step-kind]")
    if (row.querySelector("[data-requirements]").children.length >= 16) return
    const item = this.insertRequirement(row)
    this.changed()
    item.querySelector("input").focus()
  }

  removeRequirement(event) {
    if (this.operation || this.locked) return
    const item = event.currentTarget.closest(".sd-dialogue-owner-editor__requirement")
    if (item.parentElement.children.length <= 1) return
    const row = item.closest("[data-step-kind]")
    item.remove()
    this.changed()
    row.querySelector("[data-add-requirement]").focus()
  }

  chooseReason(event) {
    if (this.operation || this.locked) return
    const button = event.currentTarget
    for (const item of button.closest("[data-step-kind]").querySelectorAll("[data-reason]")) {
      item.setAttribute("aria-pressed", String(item === button))
    }
    this.changed()
  }

  chooseRequiredValue(event) {
    if (this.operation || this.locked) return
    const button = event.currentTarget
    for (const item of button.closest(".sd-dialogue-owner-editor__requirement").querySelectorAll("[data-required-value]")) {
      item.setAttribute("aria-pressed", String(item === button))
    }
    this.changed()
  }

  // Advisory local validation only; Rails DialogueScript remains authoritative.
  graphResult() {
    const fail = key => ({error: key})
    const facts = this.factsTarget.value.split(",").map(f => f.trim())
    const entry = this.entryTarget.value.trim()
    if (!facts.length || facts.length > 16 || facts.some(f => !identifier(f)) ||
        new Set(facts).size !== facts.length || !identifier(entry)) return fail("graph_identifiers")
    const steps = []
    for (const row of this.stepsTarget.children) {
      const kind = row.dataset.stepKind
      const field = key => row.querySelector('[data-step-field="' + key + '"]')?.value.trim()
      const id = field("id")
      if (!identifier(id) || !KINDS.includes(kind) || steps.some(s => s.id === id)) return fail("graph_identifiers")
      const step = {id, kind}
      if (kind === "ask" || kind === "branch") {
        step.fact = field("fact")
        if (!facts.includes(step.fact)) return fail("graph_facts")
      }
      if (kind === "ask") {
        step.question = field("question")
        step.next = field("next")
        if (!step.question || Array.from(step.question).length > 500 ||
            new TextEncoder().encode(step.question).length > 2000) return fail("graph_question")
      } else if (kind === "branch") {
        step.if_true = field("if_true")
        step.if_false = field("if_false")
      } else if (kind === "complete") {
        const pairs = new Map()
        for (const item of row.querySelector("[data-requirements]").children) {
          const fact = item.querySelector("[data-requirement-fact]").value.trim()
          const value = item.querySelector('[data-required-value][aria-pressed="true"]')?.dataset.requiredValue
          if (!facts.includes(fact) || pairs.has(fact) || !["true", "false"].includes(value)) return fail("graph_requirements")
          pairs.set(fact, value === "true")
        }
        if (pairs.size < 1 || pairs.size > 16) return fail("graph_requirements")
        step.requires = Object.fromEntries(pairs)
      } else {
        step.reason = row.querySelector('[data-reason][aria-pressed="true"]')?.dataset.reason
        if (!REASONS.includes(step.reason)) return fail("graph_reason")
      }
      steps.push(step)
    }
    if (!steps.length || steps.length > 16) return fail("graph_size")
    const byId = new Map(steps.map(s => [s.id, s]))
    const edges = step => step.kind === "ask" ? [step.next] :
      step.kind === "branch" ? [step.if_true, step.if_false] : []
    if (!byId.has(entry) || steps.some(s => edges(s).some(id => !byId.has(id)))) return fail("graph_targets")
    const visiting = new Set(), visited = new Set()
    const visit = id => {
      if (visiting.has(id)) return false
      if (visited.has(id)) return true
      visiting.add(id)
      if (!edges(byId.get(id)).every(visit)) return false
      visiting.delete(id)
      visited.add(id)
      return true
    }
    if (!visit(entry)) return fail("graph_cycle")
    if (visited.size !== steps.length) return fail("graph_unreachable")
    return {script: {version: 1, entry, facts, steps}}
  }

  resetDependencies() {
    this.dependencyEditing = false
    this.dependencyReady = false
    this.dependencyReview = null
    this.dependencyCursor = null
    this.currentInstruction = null
    this.selectedKnowledge = new Map()
    this.dependencyPanelTarget.hidden = true
    this.dependencyFoldTarget.open = false
    this.includeInstructionTarget.checked = false
    this.instructionChoiceTarget.textContent = ""
    this.inventoryTarget.replaceChildren()
    this.selectionCountTarget.textContent = ""
    this.dependencyPreviewTarget.replaceChildren()
    this.dependencyPreviewTarget.hidden = true
    this.dependencyStatusTarget.textContent = ""
  }

  async chooseDependencies() {
    if (!this.snapshot || this.operation || this.locked || this.mode === "off") return
    const op = this.start()
    if (!op) return
    this.resetDependencies()
    this.dependencyFoldTarget.open = true
    this.dependencyEditing = true
    this.dependencyPanelTarget.hidden = false
    const config = this.snapshot.editor.configuration
    // A previously reviewed receipt stores IDs, not row revisions. Require
    // explicit re-selection instead of silently adopting a changed row.
    this.dependencyStatusTarget.textContent = this.copyValue.dependencies_loading
    try {
      const instruction = await this.request(op, "GET", null, this.instructionUrlValue)
      if (!this.current(op)) return
      if (typeof instruction?.configured !== "boolean" || instruction.ai_answer_available !== false ||
          !integer(instruction.current_revision, instruction.configured ? 1 : 0)) throw new Error("request")
      this.currentInstruction = instruction.configured ? instruction.current_revision : null
      this.instructionChoiceTarget.textContent = this.copyValue.include_instruction + " · " +
        (this.currentInstruction === null ? this.copyValue.none : this.currentInstruction)
      this.includeInstructionTarget.checked = config?.instruction_state === "current" &&
        config.instruction_revision === this.currentInstruction
      const page = await this.request(op, "GET", null, this.inventoryUrlValue)
      if (!this.current(op)) return
      this.appendInventory(page)
      this.dependencyReady = true
      this.dependencyStatusTarget.textContent = config?.knowledge_state !== undefined &&
        config.knowledge_state !== "not_selected" ? this.copyValue.reselect_knowledge : ""
    } catch (_) {
      if (this.current(op)) this.dependencyStatusTarget.textContent = this.copyValue.dependencies_error
    } finally { this.finish(op) }
  }

  appendInventory(page) {
    if (!Array.isArray(page?.items) || page.items.length > 20 ||
        page.provider_called !== false || page.budget_reserved !== false || page.automatic_inclusion !== false ||
        !(page.next_cursor === null || integer(page.next_cursor, 1, Number.MAX_SAFE_INTEGER)) ||
        page.items.some(row => !integer(row.id, 1, Number.MAX_SAFE_INTEGER) ||
          !integer(row.revision, 0) || row.ref !== "K" + row.id ||
          typeof row.selectable !== "boolean" || typeof row.text !== "string")) throw new Error("request")
    for (const row of page.items.filter(item => item.selectable)) {
      if (this.inventoryTarget.querySelector('[data-knowledge-id="' + row.id + '"]')) continue
      const node = this.knowledgeTemplateTarget.content.firstElementChild.cloneNode(true)
      const input = node.querySelector("input")
      input.dataset.knowledgeId = String(row.id)
      input.dataset.revision = String(row.revision)
      input.checked = this.selectedKnowledge.get(row.id) === row.revision
      node.querySelector("[data-knowledge-ref]").textContent = row.ref + " · " + this.copyValue.revision + " " + row.revision
      node.querySelector("[data-knowledge-excerpt]").textContent = Array.from(row.text).slice(0, 100).join("")
      this.inventoryTarget.append(node)
    }
    this.dependencyCursor = page.next_cursor
  }

  async moreKnowledge() {
    if (!this.dependencyReady || !this.dependencyCursor || this.operation) return
    const op = this.start()
    if (!op) return
    try {
      const page = await this.request(op, "GET", null, this.inventoryUrlValue, {after_id: this.dependencyCursor})
      if (this.current(op)) this.appendInventory(page)
    } catch (_) {
      if (this.current(op)) {
        this.dependencyReady = false
        this.dependencyChanged(true)
        this.dependencyStatusTarget.textContent = this.copyValue.dependencies_error
      }
    } finally { this.finish(op) }
  }

  dependencyChanged(force = false) {
    if (!this.dependencyEditing || (this.operation && force !== true)) return
    this.dependencyReview = null
    this.dependencyPreviewTarget.replaceChildren()
    this.dependencyPreviewTarget.hidden = true
    this.dependencyStatusTarget.textContent = this.copyValue.review_required
    this.dirty = true
    this.refresh()
  }

  toggleKnowledge(event) {
    if (this.operation || !this.dependencyReady) return
    const input = event.currentTarget
    const id = Number(input.dataset.knowledgeId)
    if (input.checked && this.selectedKnowledge.size < 16) this.selectedKnowledge.set(id, Number(input.dataset.revision))
    else this.selectedKnowledge.delete(id)
    this.dependencyChanged()
  }

  clearKnowledge() {
    if (this.operation || !this.dependencyReady) return
    this.selectedKnowledge.clear()
    this.dependencyChanged()
  }

  dependencySelection() {
    return {expected_revision: this.snapshot.revision, goal_revision: this.snapshot.editor.current_goal_revision,
      instruction_revision: this.includeInstructionTarget.checked ? this.currentInstruction : null,
      knowledge_ids: [...this.selectedKnowledge.keys()]}
  }

  async reviewDependencies() {
    if (!this.dependencyReady || this.operation || !this.snapshot?.editor.current_goal_revision) return
    const op = this.start()
    if (!op) return
    this.dependencyChanged(true)
    const selection = this.dependencySelection()
    this.dependencyStatusTarget.textContent = this.copyValue.dependencies_loading
    try {
      const result = await this.request(op, "POST", {automation: selection}, this.dependenciesUrlValue)
      if (!this.current(op)) return
      const rows = result?.knowledge_rows
      const receipt = result?.knowledge_receipt
      if (result?.origin !== "offline" || result.runtime_status !== "unavailable" ||
          result.actual_auto_send_authorized !== false || result.actual_spend_authorized !== false ||
          result.revision !== selection.expected_revision || result.goal_source !== "personal_dialogue_goal" ||
          result.goal?.revision !== selection.goal_revision || result.goal.active !== true ||
          typeof result.goal.purpose !== "string" ||
          (selection.instruction_revision === null ? result.instruction !== null :
            result.instruction?.revision !== selection.instruction_revision || typeof result.instruction.text !== "string") ||
          !Array.isArray(rows) || rows.length !== selection.knowledge_ids.length ||
          rows.some((row, i) => row.id !== selection.knowledge_ids[i] ||
            row.revision !== this.selectedKnowledge.get(row.id) || row.ref !== "K" + row.id || typeof row.text !== "string") ||
          (rows.length ? !receipt || JSON.stringify(receipt.ids) !== JSON.stringify(selection.knowledge_ids) ||
            !/^[0-9a-f]{64}$/.test(receipt.fingerprint) : receipt !== null)) throw new Error("request")
      const preview = this.dependencyPreviewTarget
      const section = (label, value) => {
        const title = document.createElement("strong")
        const body = document.createElement("p")
        title.textContent = label
        body.textContent = value
        preview.append(title, body)
      }
      section(this.copyValue.goal + " " + result.goal.revision,
        [result.goal.purpose, result.goal.constraints, result.goal.desired_outcome].filter(Boolean).join("\n\n"))
      if (result.instruction) section(this.copyValue.instruction + " " + result.instruction.revision, result.instruction.text)
      else section(this.copyValue.instruction, this.copyValue.state_not_selected)
      for (const row of rows) section(row.ref + " · " + this.copyValue.revision + " " + row.revision, row.text)
      if (!rows.length) section(this.copyValue.knowledge, this.copyValue.state_not_selected)
      this.dependencyReview = {goal_revision: selection.goal_revision,
        instruction_revision: selection.instruction_revision, knowledge_receipt: receipt}
      preview.hidden = false
      this.dependencyStatusTarget.textContent = this.copyValue.dependencies_reviewed
      this.dirty = true
    } catch (error) {
      if (this.current(op)) {
        if (error.message === "stale") this.locked = true
        this.dependencyStatusTarget.textContent = error.message === "stale" ? this.copyValue.stale : this.copyValue.dependencies_error
      }
    } finally { this.finish(op) }
  }

  payload() {
    if (!this.snapshot || this.locked || !integer(this.snapshot.revision, 0, 2147483646)) return null
    const result = {mode: this.mode, expected_revision: this.snapshot.revision, confirmed: true}
    if (this.mode === "off") return result
    const editor = this.snapshot.editor
    const config = editor.configuration
    if (this.snapshot.explicit_resume_required || !integer(editor.current_goal_revision, 1)) return null
    if (this.dependencyEditing ? !this.dependencyReview :
        ((config && this.snapshot.goal_revision !== editor.current_goal_revision) ||
        config?.instruction_state === "stale" || config?.knowledge_state === "stale")) return null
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
    if (this.graphEditing) {
      script = this.graphResult().script
      if (!script) return null
    } else if (!script) {
      const question = this.questionTarget.value.trim()
      if (!question || Array.from(question).length > 500 || new TextEncoder().encode(question).length > 2000) return null
      script = guidedScript(question)
    }
    return {...result, goal_revision: editor.current_goal_revision, max_turns, max_duration_seconds,
      max_spend_ticks, schedule: {timezone, windows}, script,
      ...(this.dependencyEditing ? {
        ...(this.dependencyReview.instruction_revision ? {instruction_revision: this.dependencyReview.instruction_revision} : {}),
        ...(this.dependencyReview.knowledge_receipt ? {knowledge_receipt: this.dependencyReview.knowledge_receipt} : {})
      } : {
        ...(config?.instruction_state === "current" ? {instruction_revision: config.instruction_revision} : {}),
        ...(config?.knowledge_state === "current" ? {knowledge_receipt: config.knowledge_receipt} : {})
      })}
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
    const graphEnabled = enabled && this.mode !== "off" && this.graphEditing
    this.editGraphTarget.disabled = !enabled || this.mode === "off"
    for (const button of this.addStepTargets) button.disabled = !graphEnabled || this.stepsTarget.children.length >= 16
    for (const row of this.stepsTarget.children) {
      row.querySelector("[data-remove-step]").disabled = !graphEnabled || this.stepsTarget.children.length <= 1
      const requirements = row.querySelector("[data-requirements]")
      if (requirements) {
        row.querySelector("[data-add-requirement]").disabled = !graphEnabled || requirements.children.length >= 16
        for (const button of requirements.querySelectorAll('[data-action$="#removeRequirement"]')) {
          button.disabled = !graphEnabled || requirements.children.length <= 1
        }
      }
    }
    const graphError = this.graphEditing ? this.graphResult().error : null
    this.graphErrorTarget.textContent = graphError ? copy[graphError] : ""
    const dependenciesEnabled = enabled && this.mode !== "off"
    const canSelect = dependenciesEnabled && this.dependencyReady
    this.chooseDependenciesTarget.disabled = !dependenciesEnabled
    this.includeInstructionTarget.disabled = !canSelect || this.currentInstruction === null
    this.moreKnowledgeTarget.hidden = !this.dependencyCursor
    this.moreKnowledgeTarget.disabled = !canSelect || !this.dependencyCursor
    this.clearKnowledgeTarget.disabled = !canSelect || !this.selectedKnowledge.size
    this.reviewDependenciesTarget.disabled = !canSelect || !this.snapshot?.editor.current_goal_revision
    for (const input of this.inventoryTarget.querySelectorAll("input")) {
      input.checked = this.selectedKnowledge.get(Number(input.dataset.knowledgeId)) === Number(input.dataset.revision)
      input.disabled = !canSelect || (!input.checked && this.selectedKnowledge.size >= 16)
    }
    this.selectionCountTarget.textContent = this.copyValue.knowledge + " · " + this.selectedKnowledge.size + "/16"
    let reason = ""
    if (this.snapshot?.explicit_resume_required) reason = copy.resume
    else if (this.locked) reason = copy.reload_required
    else if (this.mode !== "off") {
      if (!this.snapshot?.editor.current_goal_revision) reason = copy.goal_required
      else if (this.dependencyEditing && !this.dependencyReview) reason = copy.review_required
      else if (!this.dependencyEditing && config && this.snapshot.goal_revision !== this.snapshot.editor.current_goal_revision) reason = copy.goal_changed
      else if (!this.dependencyEditing && (config?.instruction_state === "stale" || config?.knowledge_state === "stale")) reason = copy.dependencies_stale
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
      this.element.dispatchEvent(new CustomEvent("dialogue-policy:updated", {bubbles: true}))
      this.loadTarget.focus()
    } catch (error) {
      if (this.current(op)) {
        this.locked = true
        this.statusTarget.textContent = error.message === "stale" ? copy.stale : copy.error
      }
    } finally { this.finish(op) }
  }
}
