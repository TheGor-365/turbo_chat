import { observeDialoguePanel } from "../lib/dialogue_panel_observer"
import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/confirmation_dialog"
import { PRESET, LOCALES, ESCALATIONS, ticks, usd, minutes, clock, bounded, validSchedule, validTerms, sameTerms, validPeerTerms } from "../lib/dialogue_product_terms"

// Product preview: explicit reviewed setup only, not live runtime.
// Never expose synthetic IDs, private scripts, runtime grants, dispatch or history.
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
const resultLocked = data => data?.preview_only === true && data.runtime_status === "unavailable" &&
  data.paid_authorized === false && data.send_authorized === false
const positiveID = value => Number.isSafeInteger(value) && value > 0
const exactKeys = (object, keys) => object && typeof object === "object" && !Array.isArray(object) &&
  Object.keys(object).sort().join("|") === keys.slice().sort().join("|")
const validResult = data => resultLocked(data) &&
  exactKeys(data, ["status", "preview_only", "runtime_status", "paid_authorized", "send_authorized", "discard", "question"]) &&
  (data.status === "empty" ? data.discard === null && data.question === null :
    ["pending_review", "pending_unavailable"].includes(data.status) &&
    exactKeys(data.discard, ["id", "expected_revision", "expected_sequence"]) &&
    Object.values(data.discard).every(positiveID) &&
    (data.status === "pending_review" ? typeof data.question === "string" &&
      !!data.question.trim() && data.question.length <= 500 : data.question === null))
const EVENTS = ["ai-room-context:updated", "room-ai-instructions:saved", "room-membership:changed", "dialogue-policy:updated"]

export default class extends Controller {
  static targets = ["mode", "facts", "status", "actions", "retry", "goal", "configure", "stop", "starter",
    "editor", "fields", "progress", "choices", "locale", "budget", "turns", "duration", "timezone", "windows", "windowTemplate",
    "addWindow", "reviewPanel", "reviewFacts", "reviewGoal", "faq", "cancelEdit", "review", "apply",
    "peerPanel", "peerFacts", "peerNote", "peerActions", "agree", "withdraw",
    "resultPanel", "resultNote", "resultQuestion", "discard"]
  static values = { role: { type: String, default: "preview" }, url: String, reviewUrl: String, peerUrl: String, resultUrl: String, copy: Object, modes: Object }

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
    // Message changes can invalidate canonical evidence. An interrupted
    // read-only snapshot may restart once; pending previews, review/write
    // operations and further invalidations require explicit retry. Never
    // replay a mutation or loop requests during a burst of messages.
    this.streamChanged = event => {
      const target = event.target?.getAttribute?.("target")
      const targets = event.target?.getAttribute?.("targets")
      const roomId = document.getElementById("messages-container")?.dataset.roomId
      const append = roomId && targets === "#messages-container[data-room-id='" + roomId + "']"
      if (!this.active() || !(append || target === "messages-container" || /^message_\d+$/.test(target || ""))) return
      if (!this.pendingResult && !this.operation) return
      const refresh = !this.pendingResult && this.operation && this.operation === this.refreshableRead
      this.clear()
      if (refresh) {
        this.load(false)
        return
      }
      this.loaded = true
      this.statusTarget.textContent = this.copyValue.stale
      this.actions(true)
    }
    this.cache = () => { this.cached = true; this.draft = null; this.clear() }
    document.addEventListener("visibilitychange", this.sync)
    document.addEventListener("turbo:before-cache", this.cache)
    document.addEventListener("turbo:before-stream-render", this.streamChanged)
    EVENTS.forEach(event => document.addEventListener(event, this.changed))
    this.observer = observeDialoguePanel(this)
    this.clear()
    this.sync()
  }

  disconnect() {
    document.removeEventListener("visibilitychange", this.sync)
    document.removeEventListener("turbo:before-cache", this.cache)
    document.removeEventListener("turbo:before-stream-render", this.streamChanged)
    EVENTS.forEach(event => document.removeEventListener(event, this.changed))
    this.observer?.disconnect()
    this.draft = null
    this.clear()
  }

  active() {
    return !this.cached && this.element.isConnected && this.fold?.open &&
      this.sheet?.open && !this.sheet.hidden && this.sheet.dataset.view === "room" && !document.hidden
  }

  actions(retry = false, goal = false, configure = false, stop = false) {
    if (this.hasStarterTarget) {
      const starter = this.starterTarget
      starter.hidden = !goal || this.instructions()?.revisionValue !== 0
      starter.inert = !!this.operation
      if (starter.hidden) {
        starter.open = false
        starter.querySelector("input").value = ""
        this.setTask("faq")
        this.businessChanged()
      }
    }
    this.actionsTarget.hidden = !(retry || goal || configure || stop)
    for (const [button, visible] of [[this.retryTarget, retry], [this.goalTarget, goal],
      [this.configureTarget, configure], [this.stopTarget, stop]]) {
      button.hidden = !visible
      button.disabled = !visible || !!this.operation
    }
  }

  // Derive control availability from the current editor, proof and operation,
  // not from a previous request's mutations of the DOM. A fresh open after
  // a successful save must not inherit the prior confirmation's disabled
  // buttons. The native locale select owns its canonical picker state.
  refreshEditorControls() {
    const enabled = !this.editorTarget.hidden && !this.operation
    this.fieldsTarget.inert = !enabled
    this.localeTarget.disabled = !enabled
    this.localeTarget.dispatchEvent(new Event("ui-select:sync"))
    this.cancelEditTarget.disabled = !enabled
    this.reviewTarget.disabled = !enabled || !!this.proof
    this.applyTarget.disabled = !enabled || !this.proof
    this.addWindowTarget.disabled = !enabled || this.windowsTarget.children.length >= 28
    this.windowsTarget.querySelectorAll("button").forEach(button => button.disabled = !enabled)
  }

  clearReview() {
    this.proof = null
    clearTimeout(this.reviewExpiry)
    this.faqEntries = null
    this.faqTarget.hidden = true
    this.faqTarget.querySelector("[data-faq-list]").replaceChildren()
    this.faqTarget.querySelector("[data-faq-trial]").value = ""
    this.faqTarget.querySelector("[data-faq-result]").textContent = ""
    this.faqTarget.querySelector("[data-faq-result]").hidden = true
    this.reviewPanelTarget.hidden = true
    this.reviewFactsTarget.replaceChildren()
    this.reviewGoalTarget.textContent = ""
    this.applyTarget.hidden = true
    this.applyTarget.disabled = true
    this.reviewTarget.hidden = false
    if (!this.editorTarget.hidden && this.setup) this.updateProgress()
    this.refreshEditorControls()
  }

  hideEditor() {
    this.clearReview()
    // The language picker can occupy a separate browser top layer. Close
    // that canonical popup before hiding the editor or entering Turbo cache.
    this.application.getControllerForElementAndIdentifier(this.localeTarget, "ui-select")?.close(false, true)
    this.progressTarget.querySelector("details").open = false
    this.toggleChoice()
    this.editorTarget.hidden = true
    this.editorTarget.inert = true
    this.windowsTarget.replaceChildren()
    for (const field of [this.localeTarget, this.budgetTarget, this.turnsTarget,
      this.durationTarget, this.timezoneTarget]) field.value = ""
    this.refreshEditorControls()
  }

  clear() {
    this.operation?.abort()
    this.operation = null
    this.refreshableRead = null
    this.loaded = false
    this.setup = null
    this.sharedGoal = null
    this.clearResult()
    this.clearPeer()
    this.hideEditor()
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

  async request(url, operation, method = "GET", body = null) {
    const headers = { Accept: "application/json" }
    if (method !== "GET") {
      const csrf = document.querySelector('meta[name="csrf-token"]')?.content
      if (!csrf) throw new Error("permission")
      headers["Content-Type"] = "application/json"
      headers["X-CSRF-Token"] = csrf
    }
    const response = await fetch(url, { method, headers,
      ...(body ? {body: JSON.stringify(body)} : {}),
      credentials: "same-origin", cache: "no-store", redirect: "error", signal: operation.signal })
    if (!response.ok) {
      if (response.status === 429) {
        const header = response.headers.get("Retry-After")
        const seconds = header && /^\d+$/.test(header) ? Number(header) : 60
        this.retryAfter = Date.now() + Math.max(1, seconds) * 1000
      }
      if (response.status === 422) {
        const error = (await response.json().catch(() => ({}))).error
        throw new Error(["prerequisite_consent_required", "source_capacity_exceeded", "shared_goal_required"].includes(error) ? error : "invalid")
      }
      throw new Error(response.status === 429 ? "rate" : [401,403].includes(response.status) ? "permission" :
        response.status === 409 ? "stale" : "unavailable")
    }
    return response.json()
  }

  async load(allowStreamRefresh = true) {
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
    this.refreshableRead = allowStreamRefresh ? operation : null
    this.element.setAttribute("aria-busy", "true")
    this.statusTarget.textContent = this.copyValue.loading
    try {
      if (this.roleValue === "customer") {
        const terms = await this.request(this.peerUrlValue, operation)
        if (!this.current(operation)) return
        if (!validPeerTerms(terms) || (terms.status === "configured" &&
            terms.configured_mode !== "auto_limited")) throw new Error("unavailable")
        this.loaded = true
        this.statusTarget.textContent = terms.status === "not_configured" ? this.copyValue.states.not_configured : ""
        if (terms.status === "configured") {
          this.modeTarget.dataset.automationMode = terms.configured_mode
          this.modeTarget.textContent = this.modesValue[terms.configured_mode]
        }
        this.renderPeer(terms)
        return
      }
      if (this.roleValue === "owner") {
        const owner = await this.request(this.urlValue, operation)
        if (!this.current(operation)) return
        if (owner?.setup?.status === "configured" && owner.setup.configured_mode !== "auto_limited")
          throw new Error("unavailable")
        this.render(owner, null)
        return
      }
      if (this.roleValue !== "preview") throw new Error("permission")
      const [owner, peer] = await Promise.all([this.request(this.urlValue, operation), this.request(this.peerUrlValue, operation)])
      if (!this.current(operation)) return
      // An owner with no historical setup cannot have a pending product
      // result. Avoid an extra request in that common state.
      const result = snapshot(owner?.setup) && owner.setup.revision > 0 ?
        await this.request(this.resultUrlValue, operation) : null
      if (!this.current(operation)) return
      if (result && !validResult(result)) throw new Error("unavailable")
      if (result?.status === "pending_review" &&
          (owner.setup.status !== "configured" || owner.setup.revision !== result.discard.expected_revision)) throw new Error("stale")
      this.render(owner, peer)
      if (result) this.renderResult(result)
    } catch (error) {
      if (!this.current(operation)) return
      this.clear()
      this.loaded = true
      const kind = ["rate", "permission", "stale"].includes(error.message) ? error.message : "unavailable"
      if (kind === "permission") this.draft = null
      this.statusTarget.textContent = this.copyValue[kind]
      this.actions(kind !== "permission")
    } finally {
      // Rendering occurs while GET is busy. Only the current completed
      // operation may unlock controls; stale/aborted responses cannot.
      this.end(operation)
    }
  }

  retry() { return this.load() }

  guardEnter(event) {
    if (event.key === "Enter" && event.target instanceof HTMLInputElement) event.preventDefault()
  }

  instructions() {
    const panel = this.sheet?.querySelector('[data-controller~="room-ai-instructions"]')
    return panel && this.application.getControllerForElementAndIdentifier(panel, "room-ai-instructions")
  }

  businessChanged() {
    const panel = this.starterTarget
    panel.querySelector("[data-compose-goal]").disabled = !panel.querySelector("input").value.trim()
    panel.querySelector("[data-goal-warning]").textContent = ""
  }

  chooseTask(event) {
    this.setTask(event.currentTarget.dataset.task)
  }

  setTask(task) {
    const panel = this.starterTarget
    for (const option of panel.querySelectorAll("[data-task]")) {
      option.setAttribute("aria-pressed", String(option.dataset.task === task))
    }
    panel.querySelector("[data-task-preview]").textContent = this.copyValue["start_" + task + "_text"]
  }

  composeGoal() {
    if (!this.active() || this.operation || this.goalTarget.disabled || this.starterTarget.hidden) return
    const panel = this.starterTarget
    const business = panel.querySelector("input").value.trim()
    if (!business) return
    const text = (business + "\n" + panel.querySelector("[data-task-preview]").textContent).normalize("NFC")
    const instructions = this.instructions()
    if (!instructions?.startGoal(text)) {
      panel.querySelector("[data-goal-warning]").textContent = this.copyValue.start_occupied
      return
    }
    this.goalTarget.click()
    instructions.editorTarget.focus()
    instructions.editorTarget.scrollIntoView({block: "center"})
    instructions.resizeEditor()
  }

  configure() {
    if (!this.active() || this.operation || !this.setup || this.sharedGoal?.status !== "configured") return
    const saved = validTerms(this.setup, this.roleValue === "owner") ? this.setup : null
    const draft = this.draft || (saved ? {locale: saved.locale, budget: usd(saved.max_spend_ticks),
      turns: String(saved.max_turns), duration: String(saved.max_duration_seconds),
      timezone: saved.schedule.timezone, windows: saved.schedule.windows.map(w => [String(w[0]), clock(w[1]), clock(w[2])])}
      : {locale: "", budget: "", turns: "", duration: "", timezone: "", windows: [["", "", ""]]})
    for (const name of ["locale", "budget", "turns", "duration", "timezone"]) this[name + "Target"].value = draft[name]
    this.localeTarget.dispatchEvent(new Event("ui-select:sync"))
    this.windowsTarget.replaceChildren()
    draft.windows.forEach(w => this.appendWindow(w))
    this.clearReview()
    this.editorTarget.hidden = false
    this.editorTarget.inert = false
    this.refreshEditorControls()
    this.statusTarget.textContent = ""
    this.actions()
    this.refreshPeerControls()
    this.refreshResultControls()
    this.capture()
    this.updateProgress()
    this.progressTarget.querySelector("summary").focus()
  }

  toggleChoice(event) {
    for (const button of this.choicesTarget.querySelectorAll("[data-option]")) {
      const expand = button === event?.currentTarget && button.getAttribute("aria-expanded") !== "true"
      button.setAttribute("aria-expanded", String(expand))
      this.choicesTarget.querySelector("#" + button.getAttribute("aria-controls")).inert = !expand
    }
  }

  blankSchedule() {
    return this.draft.windows.length === 1 && this.draft.windows[0].every(value => !value)
  }

  fillWeekdays() {
    if (!this.active() || this.operation || this.editorTarget.hidden || this.proof) return
    this.capture()
    if (!this.blankSchedule()) return
    if (!this.localeTarget.value) {
      this.localeTarget.value = this.choicesTarget.dataset.language
      this.localeTarget.dispatchEvent(new Event("ui-select:sync"))
    }
    if (!this.turnsTarget.value) this.turnsTarget.value = "1"
    if (!this.durationTarget.value) this.durationTarget.value = this.choicesTarget.dataset.seconds
    if (!this.timezoneTarget.value) this.timezoneTarget.value = Intl.DateTimeFormat().resolvedOptions().timeZone || ""
    this.windowsTarget.replaceChildren()
    for (let day = 1; day <= 5; day++) this.appendWindow([String(day), "09:00", "18:00"])
    this.edited()
    this.toggleChoice()
    this.budgetTarget.focus()
  }

  // Draft validation mirrors the pilot ceiling. Only the server can authorize a revision.
  pilotBounds(terms) {
    if (this.roleValue !== "owner") return null
    const {request, ceiling, seconds} = this.choicesTarget.dataset
    const spend = terms.max_spend_ticks
    const budget = spend >= Number(request) && spend <= Number(ceiling)
    const count = budget ? Math.floor(spend / Number(request)) : 0
    return {budget, count, turns: !!terms.max_turns && terms.max_turns <= count,
      duration: !!terms.max_duration_seconds && terms.max_duration_seconds <= Number(seconds)}
  }

  appendWindow(values = ["", "", ""]) {
    const fragment = this.windowTemplateTarget.content.cloneNode(true)
    ;["day", "from", "until"].forEach((name, i) => fragment.querySelector("[data-window-" + name + "]").value = values[i])
    this.windowsTarget.append(fragment)
    this.addWindowTarget.disabled = this.windowsTarget.children.length >= 28
  }

  addWindow() {
    if (this.operation || this.editorTarget.hidden || this.windowsTarget.children.length >= 28) return
    this.appendWindow()
    this.edited()
    this.windowsTarget.lastElementChild.querySelector("input")?.focus()
  }

  removeWindow(event) {
    if (this.operation || this.editorTarget.hidden) return
    event.currentTarget.closest("[data-product-window]")?.remove()
    this.addWindowTarget.disabled = false
    this.edited()
    this.addWindowTarget.focus()
  }

  capture() {
    this.draft = Object.fromEntries(["locale", "budget", "turns", "duration", "timezone"].map(name => [name, this[name + "Target"].value]))
    this.draft.windows = Array.from(this.windowsTarget.children, row =>
      ["day", "from", "until"].map(name => row.querySelector("[data-window-" + name + "]").value))
  }

  edited(event) {
    if (event?.target?.matches("[data-faq-trial]")) return
    if (this.editorTarget.hidden || this.operation) return
    this.capture()
    this.clearReview()
    this.statusTarget.textContent = ""
  }

  cancelEdit() {
    if (this.operation || this.editorTarget.hidden) return
    this.capture()
    this.hideEditor()
    this.restoreActions()
    this.configureTarget.focus()
  }

  restoreActions() {
    this.actions(false, this.sharedGoal?.status === "required" && !!this.sheet.querySelector(".sd-room-ai-instructions__fold"),
      this.sharedGoal?.status === "configured",
      this.roleValue === "preview" && !!this.setup && this.setup.revision > 0 && ["configured", "review_required"].includes(this.setup.status))
    this.refreshPeerControls()
    this.refreshResultControls()
  }

  clearResult() {
    this.pendingResult = null
    this.resultQuestionTarget.textContent = ""
    this.resultQuestionTarget.hidden = true
    this.resultNoteTarget.textContent = ""
    this.refreshResultControls()
  }

  refreshResultControls() {
    const visible = !!this.pendingResult && this.editorTarget.hidden
    this.resultPanelTarget.hidden = !visible
    this.resultPanelTarget.inert = !visible
    this.discardTarget.disabled = !visible || !!this.operation
  }

  renderResult(result) {
    this.clearResult()
    if (result.status === "empty") return
    // Keep only optimistic discard identity in JS; never expose it in DOM.
    this.pendingResult = Object.freeze({...result.discard})
    this.resultNoteTarget.textContent = result.status === "pending_review" ?
      this.copyValue.result_pending : this.copyValue.result_unavailable
    if (result.status === "pending_review") {
      this.resultQuestionTarget.textContent = result.question
      this.resultQuestionTarget.hidden = false
    }
    this.refreshResultControls()
  }

  async discardResult() {
    const viewed = this.pendingResult
    if (!viewed || this.resultPanelTarget.hidden || this.discardTarget.disabled) return
    const operation = this.begin()
    if (!operation) return
    const c = this.copyValue
    try {
      const accepted = await requestConfirmation({title: c.discard_result,
        message: c.confirm_discard_result, action: c.discard_result_short,
        danger: true, signal: operation.signal})
      if (!accepted || !this.current(operation) || this.pendingResult !== viewed) return
      this.statusTarget.textContent = c.discarding_result
      const result = await this.request(this.resultUrlValue, operation, "PATCH", {result: {...viewed, confirmed: true}})
      if (!this.current(operation)) return
      if (!resultLocked(result) || result.status !== "discarded" ||
          !exactKeys(result, ["status", "preview_only", "runtime_status", "paid_authorized", "send_authorized"])) throw new Error("stale")
      this.clear()
      this.fold?.querySelector("summary")?.focus({preventScroll: true})
      this.sync()
    } catch (error) { this.failed(operation, error) }
    finally {
      this.end(operation)
      if (this.active() && !this.resultPanelTarget.hidden && !this.discardTarget.disabled)
        this.discardTarget.focus({preventScroll: true})
    }
  }

  clearPeer() {
    this.peerReview = null
    this.peerFactsTarget.replaceChildren()
    this.peerFactsTarget.hidden = true
    this.peerNoteTarget.textContent = ""
    this.refreshPeerControls()
  }

  refreshPeerControls() {
    const peer = this.peerReview
    const visible = !!peer && this.editorTarget.hidden
    this.peerPanelTarget.hidden = !visible
    this.peerPanelTarget.inert = !visible
    const grant = visible && peer.grant_available === true
    const withdraw = visible && peer.withdraw_available === true
    this.peerActionsTarget.hidden = !(grant || withdraw)
    this.agreeTarget.hidden = !grant
    this.agreeTarget.disabled = !grant || !!this.operation
    this.withdrawTarget.hidden = !withdraw
    this.withdrawTarget.disabled = !withdraw || !!this.operation
  }

  renderPeer(peer) {
    this.clearPeer()
    if (peer.status === "not_configured") return
    const c = this.copyValue
    // Keep the confirmation bound to the validated revision even when
    // the narrow sheet has scrolled the limits out of view.
    const limits = this.roleValue === "customer" && peer.status === "configured" && peer.grant_available
      ? [c.turns + ": " + peer.max_turns, c.duration + ": " + peer.max_duration_seconds,
        c.spend_usd + ": " + usd(peer.max_spend_ticks) + " USD"].join(" · ")
      : ""
    this.peerReview = Object.freeze({limits, revision: peer.revision, expected_event_id: peer.expected_event_id,
      peer_decision: peer.peer_decision, grant_available: peer.grant_available,
      withdraw_available: peer.withdraw_available})
    this.pair(this.peerFactsTarget, c.revision_label, peer.revision)
    this.pair(this.peerFactsTarget, c.peer_decision, c.decisions[peer.peer_decision])
    if (peer.status === "configured") {
      for (const [label,value] of [[c.mode_label,this.modesValue[peer.configured_mode]],
        [c.channel_label,c.channel_chat],[c.spend_usd,usd(peer.max_spend_ticks)+" USD"],
        [c.turns,peer.max_turns],[c.duration,peer.max_duration_seconds],
        [c.schedule,peer.schedule.timezone+"\n"+peer.schedule.windows.map(w => c.days[String(w[0])]+" "+clock(w[1])+"–"+clock(w[2])).join("\n")],
        [c.handoff,ESCALATIONS.map(e => c.escalations[e]).join("\n")]]) this.pair(this.peerFactsTarget,label,value)
    }
    this.peerFactsTarget.hidden = false
    this.peerNoteTarget.textContent = peer.status === "review_required" ? c.peer_stale :
      (this.roleValue === "customer" ? c.pilot_notice : c.peer_notice)
    this.refreshPeerControls()
  }

  agree() { return this.decidePeer(true) }
  withdraw() { return this.decidePeer(false) }

  async decidePeer(granted) {
    const viewed = this.peerReview
    if (!viewed || !this.editorTarget.hidden || this.peerPanelTarget.hidden ||
        !(granted ? viewed.grant_available : viewed.withdraw_available)) return
    const operation = this.begin()
    if (!operation) return
    const c = this.copyValue
    const focus = granted ? this.agreeTarget : this.withdrawTarget
    try {
      const accepted = await requestConfirmation({title: c.peer_terms,
        message: (granted ? c.confirm_agree : c.confirm_withdraw)+" "+c.revision_label+" "+viewed.revision+"." +
          (granted && viewed.limits ? " " + viewed.limits : ""),
        action: granted ? c.agree_short : c.withdraw_short, danger: !granted, signal: operation.signal})
      if (!accepted || !this.current(operation) || this.peerReview !== viewed) return
      this.statusTarget.textContent = c.saving
      const result = await this.request(this.peerUrlValue, operation, "PATCH", {consent: {
        confirmed: true, granted, expected_revision: viewed.revision, expected_event_id: viewed.expected_event_id}})
      if (!this.current(operation)) return
      if (!validPeerTerms(result) || result.revision !== viewed.revision ||
          result.peer_decision !== (granted ? "granted" : "revoked") ||
          !Number.isSafeInteger(result.expected_event_id) || result.expected_event_id <= 0 ||
          result.expected_event_id === viewed.expected_event_id) throw new Error("stale")
      this.clear()
      document.dispatchEvent(new CustomEvent("dialogue-policy:updated"))
      this.sync()
    } catch (error) { this.failed(operation,error) }
    finally {
      this.end(operation)
      if (this.active() && !focus.hidden && !focus.disabled) focus.focus({preventScroll: true})
    }
  }

  // Completion of this draft only. Never used to authorize saving or sending.
  updateProgress(rows) {
    const terms = this.draftTerms()
    const c = this.copyValue
    const offerPreset = this.blankSchedule() && !this.proof
    this.choicesTarget.querySelector("[data-weekdays]").hidden = !offerPreset
    this.choicesTarget.querySelector("[data-fill-hint]").hidden = !offerPreset
    this.choicesTarget.querySelector('[data-check="schedule"]').hidden = offerPreset
    const bounds = this.pilotBounds(terms)
    if (bounds) {
      const {request, ceiling, seconds} = this.choicesTarget.dataset
      this.fieldsTarget.querySelector("[data-limit-hint]").textContent = c.setup_limit_hint
        .replaceAll("{min}", usd(Number(request))).replace("{max}", usd(Number(ceiling))).replace("{seconds}", seconds)
      const error = this.fieldsTarget.querySelector("[data-limit-error]")
      error.hidden = !(this.draft.budget && (!bounds.budget || (this.draft.turns && !bounds.turns)) ||
        this.draft.duration && !bounds.duration)
      error.textContent = error.hidden ? "" : c.setup_limit_error.replace("{count}", bounds.count)
    }
    const settings = {locale: LOCALES.includes(terms.locale), budget: !!terms.max_spend_ticks,
      turns: !!terms.max_turns, duration: !!terms.max_duration_seconds, schedule: validSchedule(terms.schedule),
      review: !!this.proof}
    if (bounds) Object.assign(settings, {budget: bounds.budget, turns: bounds.turns, duration: bounds.duration})
    const context = {goal: this.sharedGoal?.status === "configured",
      faq: !!rows?.length && rows.every(row => row.answer !== null)}
    for (const [group, checks] of Object.entries({settings, context})) {
      const meter = this.progressTarget.querySelector('[data-meter="' + group + '"]')
      const values = Object.values(checks)
      const percent = Math.round(100 * values.filter(Boolean).length / values.length)
      const blocked = group === "settings" ? !settings.budget ||
        (bounds && (this.draft.turns && !bounds.turns || this.draft.duration && !bounds.duration)) :
        !context.goal || (!!rows && !context.faq)
      meter.dataset.state = blocked ? "blocked" : percent === 100 ? "complete" : "pending"
      meter.querySelector("strong").textContent = percent + "%"
      meter.querySelector("circle:last-child").setAttribute("stroke-dasharray", percent + " 100")
      for (const [key, ok] of Object.entries(checks)) {
        const item = this.progressTarget.querySelector('[data-check="' + key + '"]')
        item.dataset.state = ok ? "complete" : blocked && ["budget", "faq", "goal", "turns", "duration"].includes(key) ? "blocked" : "pending"
        item.querySelector("small").textContent = ok ? c.progress_complete :
          item.dataset.state === "blocked" ? c.progress_fix : c.progress_pending
      }
    }
  }

  jump(event) {
    if (this.operation || this.editorTarget.hidden || !this.active()) return
    const key = event.currentTarget.dataset.check
    if (key === "goal" || key === "faq") {
      const root = this.element.closest('[data-controller~="ai-draft"]')
      const draft = root && this.application.getControllerForElementAndIdentifier(root, "ai-draft")
      if (key === "goal") return draft?.openInstructions(event)
      return draft?.openContextStudio(event, {knowledge: true})
    }
    let target
    if (key === "schedule") {
      this.toggleChoice()
      this.timezoneTarget.closest("details").open = true
      target = this.timezoneTarget
    } else if (key === "locale") {
      target = this.localeTarget.parentElement.querySelector('[role="combobox"]') || this.localeTarget
    } else if (key === "review") {
      if (this.proof) {
        this.reviewFactsTarget.tabIndex = -1
        target = this.reviewFactsTarget
      } else target = this.reviewTarget
    } else if (["budget", "turns", "duration"].includes(key)) {
      target = this[key + "Target"]
    }
    target?.focus()
    target?.scrollIntoView({block: "center"})
  }

  draftTerms() {
    this.capture()
    const d = this.draft
    const integer = text => /^\d+$/.test(text) && bounded(Number(text)) ? Number(text) : null
    const max_spend_ticks = ticks(d.budget), max_turns = integer(d.turns), max_duration_seconds = integer(d.duration)
    const windows = d.windows.map(w => [integer(w[0]), minutes(w[1]), minutes(w[2], true)])
      .sort((a,b) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2])
    const schedule = {timezone: d.timezone.trim(), windows}
    return {locale: d.locale, max_spend_ticks, max_turns, max_duration_seconds, schedule}
  }

  selection() {
    const terms = this.draftTerms()
    const bounds = this.pilotBounds(terms)
    if (bounds && !(bounds.budget && bounds.turns && bounds.duration)) return null
    const {locale, max_spend_ticks, max_turns, max_duration_seconds, schedule} = terms
    if (!LOCALES.includes(locale) || !max_spend_ticks || !max_turns || !max_duration_seconds || !validSchedule(schedule)) return null
    return {expected_revision: this.setup.revision, preset: PRESET, locale, max_spend_ticks,
      max_turns, max_duration_seconds, schedule, goal_source: "room_instructions", use_instruction: true}
  }

  begin() {
    if (!this.active() || this.operation) return null
    if (Date.now() < (this.retryAfter || 0)) {
      this.statusTarget.textContent = this.copyValue.rate
      return null
    }
    const operation = new AbortController()
    this.operation = operation
    this.element.setAttribute("aria-busy", "true")
    this.application.getControllerForElementAndIdentifier(this.localeTarget, "ui-select")?.close(false, true)
    this.refreshEditorControls()
    for (const button of [this.retryTarget, this.goalTarget, this.stopTarget, this.configureTarget]) {
      button.disabled = true
    }
    this.refreshPeerControls()
    this.refreshResultControls()
    return operation
  }

  end(operation) {
    if (this.operation !== operation) return
    this.operation = null
    this.refreshableRead = null
    this.element.removeAttribute("aria-busy")
    this.refreshEditorControls()
    if (this.editorTarget.hidden) this.restoreActions()
    else this.refreshPeerControls()
    this.refreshResultControls()
  }

  failed(operation, error) {
    if (!this.current(operation)) return
    const kind = ["rate", "permission", "stale", "invalid", "prerequisite_consent_required",
      "source_capacity_exceeded", "shared_goal_required"].includes(error.message) ? error.message : "unavailable"
    // A PATCH can have committed despite transport failure. No repeat write:
    // discard the proof and require an explicit authoritative reload.
    this.clear()
    if (kind === "permission") this.draft = null
    this.loaded = true
    this.statusTarget.textContent = this.copyValue[kind]
    this.actions(kind !== "permission")
  }

  revealReviewStatus() {
    if (!this.active() || !this.statusTarget.textContent.trim()) return
    this.statusTarget.focus({preventScroll: true})
    this.statusTarget.scrollIntoView({block: "center", inline: "nearest", behavior: "instant"})
  }

  renderFaq({faq_preview: rows, knowledge_count: count}) {
    if (!Array.isArray(rows) || rows.length > 16) throw new Error("stale")
    const entries = new Map()
    const refs = new Set()
    const c = this.copyValue
    const list = this.faqTarget.querySelector("[data-faq-list]")
    const template = this.faqTarget.querySelector("template[data-faq-item]")
    const valid = value => typeof value === "string" && value.trim() && !/[\r\n]/.test(value)
    for (const row of rows) {
      if (!valid(row?.question) || entries.has(row.question) || !Array.isArray(row.sources) ||
          !row.sources.length || (row.sources.length === 1 ? !valid(row.answer) : row.answer !== null)) throw new Error("stale")
      const sources = row.sources.map(source => {
        if (!/^K[1-9]\d*$/.test(source?.ref) || refs.has(source.ref) || !revision(source.revision)) throw new Error("stale")
        refs.add(source.ref)
        return source.ref + " · " + c.revision_label + " " + source.revision
      })
      if (refs.size > count) throw new Error("stale")
      const reply = (row.answer ?? c.faq_duplicate) + "\n" + sources.join(", ")
      entries.set(row.question, reply)
      const item = template.content.cloneNode(true)
      item.querySelector("summary span").textContent = row.question
      item.querySelector("p").textContent = reply
      list.append(item)
    }
    this.faqEntries = entries
    // A conflict needs correction, not another shared answer. Keep the trial
    // available after the last source disappears so the owner can verify handoff.
    const note = rows.length ? c.faq_exact : c.faq_empty
    this.faqTarget.querySelector("[data-faq-note]").textContent =
      rows.some(row => row.answer === null) ? note + " " + c.faq_duplicate : note
    this.faqTarget.hidden = false
  }

  tryFaq(event) {
    if (!this.proof || this.operation || !this.faqEntries || !this.active()) return
    const question = event.target.value
    const output = this.faqTarget.querySelector("[data-faq-result]")
    output.textContent = question ? this.faqEntries.get(question) ?? this.copyValue.faq_miss : ""
    output.hidden = !question
  }

  async review() {
    if (!this.active() || this.operation || this.editorTarget.hidden || !this.setup) return
    const selection = this.selection()
    this.clearReview()
    if (!selection) {
      this.statusTarget.textContent = this.fieldsTarget.querySelector("[data-limit-error]")?.textContent || this.copyValue.invalid
      this.revealReviewStatus()
      return
    }
    const operation = this.begin()
    if (!operation) {
      this.revealReviewStatus()
      return
    }
    this.statusTarget.textContent = this.copyValue.reviewing
    try {
      const result = await this.request(this.reviewUrlValue, operation, "POST", {automation: selection})
      if (!this.current(operation)) return
      if (!locked(result) || result.status !== "review" || result.revision !== selection.expected_revision ||
          !sameTerms(result, selection, this.roleValue === "owner") || result.goal_source !== "room_instructions" ||
          result.goal_revision !== this.sharedGoal.revision || result.instruction_selected !== true ||
          typeof result.goal?.purpose !== "string" || !result.goal.purpose.trim() ||
          typeof result.question !== "string" || !result.question.trim() ||
          !revision(result.knowledge_count) || typeof result.review_token !== "string" ||
          !result.review_token.length || result.review_token.length > 4096) throw new Error("stale")
      const c = this.copyValue
      this.reviewFactsTarget.replaceChildren()
      if (this.roleValue === "owner") this.pair(this.reviewFactsTarget, c.mode_label, this.modesValue[result.configured_mode])
      for (const [label, value] of [[c.preset,c.preset_clarify],[c.goal_revision,result.goal_revision],
        [c.answer_language,c.languages[result.locale]],[c.spend_usd,usd(result.max_spend_ticks)+" USD"],
        [c.turns,result.max_turns],[c.duration,result.max_duration_seconds],
        [c.schedule,result.schedule.timezone+"\n"+result.schedule.windows.map(w => c.days[String(w[0])]+" "+clock(w[1])+"–"+clock(w[2])).join("\n")],
        [c.sources,result.knowledge_count],[c.question,result.question],
        [c.handoff,ESCALATIONS.map(e => c.escalations[e]).join("\n")]]) this.pair(this.reviewFactsTarget,label,value)
      this.renderFaq(result)
      this.pair(this.reviewFactsTarget, c.setup_verified_faq, result.faq_preview.filter(row => row.answer !== null).length)
      this.reviewGoalTarget.textContent = result.goal.purpose
      this.proof = {selection, token: result.review_token, expires: Date.now() + 9 * 60 * 1000}
      this.updateProgress(result.faq_preview)
      this.reviewExpiry = setTimeout(() => {
        if (!this.proof) return
        this.clearReview()
        this.statusTarget.textContent = this.copyValue.stale
      }, 9 * 60 * 1000)
      this.reviewPanelTarget.hidden = false
      this.reviewTarget.hidden = true
      this.applyTarget.hidden = false
      this.statusTarget.textContent = ""
    } catch (error) {
      if (this.current(operation)) {
        this.failed(operation,error)
        this.revealReviewStatus()
      }
    }
    finally { this.end(operation) }
    if (this.active() && this.proof) {
      const first = this.faqTarget.querySelector("summary")
      if (first) first.focus()
      else {
        const note = this.faqTarget.querySelector("[data-faq-note]")
        note.tabIndex = -1
        note.focus()
      }
    }
  }

  async apply() {
    const proof = this.proof
    if (!this.active() || this.operation || this.editorTarget.hidden || !proof) return
    if (Date.now() >= proof.expires || JSON.stringify(this.selection()) !== JSON.stringify(proof.selection)) {
      this.clearReview()
      this.statusTarget.textContent = this.copyValue.stale
      return
    }
    await this.commitSetup({automation: {...proof.selection, confirmed: true, review_token: proof.token}}, false)
  }

  async stop() {
    if (!this.active() || this.operation || this.stopTarget.disabled || !this.setup) return
    await this.commitSetup({automation: {mode: "off", expected_revision: this.setup.revision, confirmed: true}}, true)
  }

  async commitSetup(body, stopping) {
    const operation = this.begin()
    if (!operation) return
    const c = this.copyValue
    const focus = stopping ? this.stopTarget : this.applyTarget
    try {
      const accepted = await requestConfirmation({title: stopping ? c.stop : c.apply,
        message: stopping ? c.confirm_stop : c.confirm_apply,
        action: stopping ? c.stop_short : c.apply_short, danger: stopping, signal: operation.signal})
      if (!this.current(operation) || !accepted) return
      if (!stopping && (!this.proof || Date.now() >= this.proof.expires)) {
        this.clearReview()
        this.statusTarget.textContent = c.stale
        return
      }
      this.statusTarget.textContent = c.saving
      const result = await this.request(this.urlValue, operation, "PATCH", body)
      if (!this.current(operation)) return
      if (!snapshot(result.setup) || !revision(result.applied_revision) ||
          result.applied_revision <= body.automation.expected_revision ||
          result.setup.revision !== result.applied_revision ||
          (stopping ? result.setup.status !== "off" : result.setup.status !== "configured")) throw new Error("stale")
      this.draft = null
      this.clear()
      document.dispatchEvent(new CustomEvent("dialogue-policy:updated"))
      this.sync()
    } catch (error) { this.failed(operation,error) }
    finally {
      this.end(operation)
      if (this.active() && !focus.hidden && !focus.disabled) focus.focus({preventScroll: true})
    }
  }

  pair(facts, label, value) {
    const dt = document.createElement("dt")
    const dd = document.createElement("dd")
    dt.textContent = label
    const help = label === this.copyValue.handoff && this.element.querySelector("template[data-handoff-help]")
    if (help) {
      dt.hidden = true
      dd.className = "sd-dialogue-handoff"
      dd.append(help.content.cloneNode(true))
      dd.querySelector("p").textContent = String(value)
    } else {
      dd.textContent = String(value)
    }
    facts.append(dt, dd)
  }

  render(owner, peer) {
    const setup = owner?.setup
    const goal = owner?.goal_prerequisite
    const ready = owner?.readiness
    const copy = this.copyValue
    if (!snapshot(setup) || (this.roleValue !== "owner" && !validPeerTerms(peer)) || !locked(ready) ||
        !Object.hasOwn(copy.blockers, ready.blocker) ||
        goal?.source !== "room_instructions" ||
        !(goal.status === "configured" && revision(goal.revision) && goal.revision > 0 ||
          goal.status === "required" && goal.revision === null)) throw new Error("unavailable")
    // Separately observed server snapshots must not mix different revisions.
    if ((ready.revision != null && ready.revision !== setup.revision) ||
        (setup.status === "configured" && setup.goal_source === "room_instructions" &&
          (goal.status !== "configured" || setup.goal_revision !== goal.revision))) throw new Error("stale")
    const facts = this.factsTarget
    const pair = (label, value) => this.pair(facts, label, value)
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
    if (peer && peer.status !== "not_configured") {
      pair(copy.peer_setup, copy.states[peer.status])
      if (DECISIONS.includes(peer.peer_decision)) pair(copy.peer_decision, copy.decisions[peer.peer_decision])
    }
    facts.hidden = false
    this.statusTarget.textContent = ""
    this.loaded = true
    this.setup = setup
    this.sharedGoal = goal
    if (peer) this.renderPeer(peer)
    this.restoreActions()
  }
}
