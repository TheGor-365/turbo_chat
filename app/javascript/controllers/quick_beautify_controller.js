import { Controller } from "@hotwired/stimulus"
import { readPreparedSpendReview } from "../lib/prepared_spend_review"
import { renderPromptTree } from "../lib/generation_prompt_tree"
import { prependLanguageFlag } from "../lib/language_flag"

// Each arrow sends exactly one version through the canonical message form.
// Only Beautify makes one explicit paid request; neither Send invokes Grok.
const MAX_CHARS = 5000
const MAX_BYTES = 20000
const CONTROL = /[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/
const EMAIL = /\b[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}\b/i
const TOKEN = /\b(?:sk-(?:proj-)?[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{16,}|AIza[A-Za-z0-9_-]{24,})\b/i
const PRESETS = ["polish_clarity", "professional_client_reply", "friendly", "concise", "technical_summary"]

export default class extends Controller {
  static targets = ["body", "panel", "candidate", "status", "cost",
    "generate", "sendAi", "aiRow", "settingsToggle", "settingsPanel",
    "contextReview", "contextSummary", "contextConfirm", "contextIndicator", "nextOptions", "nextOptionsText", "nextOptionsLabel"]
  static values = { copy: Object }

  connect() {
    this.contextApproval = null
    this.ownDraftOnly = false
    this.beautifyKnowledge = Object.freeze([])
    this.beautifyHistory = null
    this.beautifyInstructionRevision = null
    this.requestOverrides = Object.freeze({})
    this.epoch = 0
    this.pending = false
    this.sending = false
    this.source = null
    this.preset = null
    this.lastGenerated = null
    this.generationDetails = null
    this.modelText = null
    this.provenance = null
    this.aiSubmission = null
    this.aiCustomHeight = false
    this.form = this.element.querySelector("form.message-composer")
    this.boundFormData = event => this.formData(event)
    this.boundResize = () => this.resizeEditors()
    this.form?.addEventListener("formdata", this.boundFormData)
    window.addEventListener("resize", this.boundResize)
    this.alignmentObserver = window.ResizeObserver ? new ResizeObserver(() => this.alignEditors()) : null
    this.alignmentObserver?.observe(this.bodyTarget)
    this.boundKnowledgeContext = event => {
      const changedKnowledgeId = event?.detail?.changedKnowledgeId
      const invalidatedKnowledge = this.beautifyKnowledge.some(row => row.id === changedKnowledgeId)
      if (invalidatedKnowledge) this.beautifyKnowledge = Object.freeze([])
      if (invalidatedKnowledge || (this.usesContext() && (this.pending || this.beautifyKnowledge.length || this.beautifyHistory || this.beautifyInstructionRevision)) || this.contextApproval?.contextual ||
          this.generationDetails?.mode === "contextual_draft" || this.generationDetails?.knowledge_refs?.length) {
        const interrupted = this.pending || this.contextApproval?.contextual
        ++this.epoch
        this.clearContextApproval()
        const staleResult = this.lastGenerated && (this.generationDetails?.mode === "contextual_draft" ||
          this.generationDetails?.knowledge_refs?.length)
        if (staleResult) this.provenance = null
        // The superseded response cannot update this status in its catch/finally.
        // Explain the interruption immediately; do not rearm or retry the request.
        if (interrupted || staleResult) {
          this.statusTarget.textContent = this.copyValue.contextStale
          this.statusTarget.hidden = false
        }
        this.refresh()
      }
    }
    this.boundKnowledgeCache = () => {
      this.boundKnowledgeContext()
      this.ownDraftOnly = false
      this.beautifyKnowledge = Object.freeze([])
      this.beautifyHistory = null
      this.beautifyInstructionRevision = null
      this.clearContextApproval()
    }
    this.boundKnowledgeVisibility = () => {
      if (document.hidden) this.boundKnowledgeContext()
    }
    document.addEventListener("ai-room-context:updated", this.boundKnowledgeContext)
    this.element.addEventListener("room-ai-instructions:saved", this.boundKnowledgeContext)
    document.addEventListener("turbo:before-cache", this.boundKnowledgeCache)
    document.addEventListener("visibilitychange", this.boundKnowledgeVisibility)
    this.refresh()
  }

  disconnect() {
    clearTimeout(this.settingsCloseTimer)
    clearTimeout(this.contextExpiryTimer)
    document.removeEventListener("ai-room-context:updated", this.boundKnowledgeContext)
    this.element.removeEventListener("room-ai-instructions:saved", this.boundKnowledgeContext)
    document.removeEventListener("turbo:before-cache", this.boundKnowledgeCache)
    document.removeEventListener("visibilitychange", this.boundKnowledgeVisibility)
    this.clearContextApproval()
    ++this.epoch
    this.form?.removeEventListener("formdata", this.boundFormData)
    window.removeEventListener("resize", this.boundResize)
    this.alignmentObserver?.disconnect()
  }

  editor() {
    return this.application.getControllerForElementAndIdentifier(this.element, "ai-draft")
  }

  composer() {
    return this.application.getControllerForElementAndIdentifier(this.form, "message-composer")
  }

  valid(value) {
    return typeof value === "string" && value.trim() && !CONTROL.test(value) &&
      Array.from(value).length <= MAX_CHARS && new TextEncoder().encode(value).length <= MAX_BYTES
  }

  // Persistent defaults remain owned by ai-draft. The optional delta is
  // owned by this quick Beautify session only; never PATCH or cache it.
  savedOptions() {
    const editor = this.editor()
    return {preset: editor?.selectedPresetId || "polish_clarity",
      language: editor?.selectedLanguage || "auto",
      tone: editor?.selectedTone || "neutral"}
  }

  currentOptions() {
    return {...this.savedOptions(), ...this.requestOverrides}
  }

  canChangeRequestOverrides() {
    return this.element.dataset.personalAiEnabled === "true" &&
      !this.pending && !this.sending && !this.editor()?.generating &&
      this.lastGenerated === null && this.valid(this.bodyTarget.value)
  }

  setRequestOverrides(delta) {
    if (!this.canChangeRequestOverrides() || !delta || typeof delta !== "object") return false
    const allowed = {preset: PRESETS, language: ["auto", "ru", "en", "hy", "es"],
      tone: ["neutral", "professional", "warm", "technical"]}
    if (!Object.entries(delta).every(([key, value]) =>
        Object.hasOwn(allowed, key) && allowed[key].includes(value))) return false
    this.requestOverrides = Object.freeze({...delta})
    this.clearContextApproval()
    this.refresh()
    return true
  }

  optionsKey(options = this.currentOptions()) {
    return JSON.stringify([options.preset, options.language, options.tone])
  }

  syncSettingsControls() {
    const details = this.generationDetails
    const tree = this.settingsPanelTarget.querySelector("[data-generation-prompt-tree]")
    const template = this.element.querySelector("template[data-ai-plan-icons]")
    renderPromptTree(tree, details?.request_metadata, this.copyValue, name =>
      template?.content.querySelector('[data-plan-icon="' + name + '"] svg')?.cloneNode(true))
    const sources = this.settingsPanelTarget.querySelector("[data-generation-source-branch]")
    if (sources) sources.hidden = !(details?.source_count > 0)
    this.settingsPanelTarget.querySelectorAll("[data-generation-field]").forEach(node => {
      const field = node.dataset.generationField
      const value = field.startsWith("request.") ? details?.request_metadata?.[field.slice(8)] : details?.[field]
      const labels = this.copyValue.inspectorValues || {}
      node.textContent = Array.isArray(value) ? (value.length ? value.join(", ") : (labels.none || "—")) :
        value == null ? this.copyValue.unknown : (labels[String(value)] || String(value))
      if (field === "writing_language") prependLanguageFlag(node, value)
    })
  }

  toggleSettings() {
    if (this.pending || this.sending || !this.lastGenerated) return
    const plan = this.application.getControllerForElementAndIdentifier(this.element, "ai-answer-entry")
    if (plan?.hasPlanPanelTarget) {
      plan.openBeautifyReceipt(this)
      return
    }
    // Public rooms do not yet have the canonical Plan workspace.
    const opening = this.settingsPanelTarget.hidden
    if (opening) {
      clearTimeout(this.settingsCloseTimer)
      this.syncSettingsControls()
      this.settingsPanelTarget.hidden = false
      requestAnimationFrame(() => this.settingsPanelTarget.classList.add("is-open"))
    } else {
      this.hideSettings()
    }
    this.settingsToggleTarget.setAttribute("aria-expanded", String(opening))
    if (opening) this.settingsToggleTarget.focus()
  }

  hideSettings() {
    clearTimeout(this.settingsCloseTimer)
    this.settingsPanelTarget.classList.remove("is-open")
    this.settingsToggleTarget.setAttribute("aria-expanded", "false")
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches) {
      this.settingsPanelTarget.hidden = true
      return
    }
    this.settingsCloseTimer = setTimeout(() => {
      if (!this.settingsPanelTarget.classList.contains("is-open")) this.settingsPanelTarget.hidden = true
    }, 190)
  }

  canAiSend() {
    return this.element.dataset.personalAiEnabled === "true" &&
      !this.pending && !this.sending && this.source !== null &&
      this.source === this.bodyTarget.value &&
      this.lastGenerated !== null &&
      this.optionsKey() === this.optionsKey(this.lastGenerated) &&
      this.modelText !== null && typeof this.provenance === "string" &&
      this.provenance.length > 20 && this.valid(this.candidateTarget.value) &&
      this.candidateTarget.value !== this.bodyTarget.value
  }

  renderNextOptions() {
    if (!this.hasNextOptionsTarget || !this.hasNextOptionsTextTarget) return
    const editor = this.editor()
    const options = this.currentOptions()
    const labels = this.copyValue.inspectorValues || {}
    this.nextOptionsTarget.hidden = !editor || !this.bodyTarget.value.trim() ||
      this.element.dataset.personalAiEnabled !== "true"
    const language = document.createElement("span")
    language.textContent = labels[options.language] || options.language
    prependLanguageFlag(language, options.language)
    this.nextOptionsTextTarget.replaceChildren(
      (labels[options.preset] || options.preset) + " · ", language,
      " · " + (labels[options.tone] || options.tone))
    if (this.hasNextOptionsLabelTarget) {
      this.nextOptionsLabelTarget.textContent = Object.keys(this.requestOverrides).length ?
        this.copyValue.oneShotActive : this.copyValue.nextOptions
    }
  }

  refresh() {
    if (!this.hasGenerateTarget) return
    this.renderNextOptions()
    const personalOff = this.element.dataset.personalAiEnabled !== "true"
    if (personalOff && this.contextApproval) this.clearContextApproval()
    this.renderContextIndicator()
    this.generateTarget.disabled = this.pending || this.sending ||
      (!personalOff && (this.lastGenerated !== null || this.editor()?.generating ||
      !PRESETS.includes(this.currentOptions().preset) || !this.valid(this.bodyTarget.value)))
    this.settingsToggleTarget.disabled = !this.lastGenerated || this.pending || this.sending
    this.sendAiTarget.disabled = !this.canAiSend()
  }

  changed() {
    this.clearContextApproval()
    if (!this.bodyTarget.value.trim() && this.lastGenerated === null) {
      this.requestOverrides = Object.freeze({})
      this.ownDraftOnly = false
      this.beautifyInstructionRevision = null
    }
    if (this.source !== null && this.bodyTarget.value !== this.source) {
      this.discard(this.copyValue.stale, true)
    }
    this.refresh()
  }

  presetChanged() {
    this.clearContextApproval()
    if (!this.settingsPanelTarget.hidden) this.syncSettingsControls()
    this.refresh()
  }

  discard(message = "", keepNotice = false) {
    const plan = this.application.getControllerForElementAndIdentifier(this.element, "ai-answer-entry")
    if (plan?.planKind === "beautify_receipt" && plan.planOpen) plan.hidePlan()
    this.clearContextApproval()
    ++this.epoch
    this.requestOverrides = Object.freeze({})
    this.ownDraftOnly = false
    this.source = null
    this.preset = null
    this.lastGenerated = null
    this.generationDetails = null
    this.modelText = null
    this.provenance = null
    this.candidateTarget.value = ""
    this.candidateTarget.hidden = true
    this.costTarget.hidden = true
    this.costTarget.textContent = ""
    this.panelTarget.hidden = !keepNotice
    this.settingsPanelTarget.hidden = true
    this.settingsToggleTarget.setAttribute("aria-expanded", "false")
    this.statusTarget.textContent = message
    this.statusTarget.hidden = !message
    this.element.classList.toggle("sd-quick-beautify-active", keepNotice)
    this.composer()?.resizeBody()
    this.refresh()
  }

  close() {
    this.beautifyInstructionRevision = null
    this.discard()
    this.bodyTarget.focus()
  }

  candidateChanged() {
    this.resizeAi()
    this.refresh()
  }

  resizeAi() {
    if (this.candidateTarget.hidden || this.aiCustomHeight) return
    const field = this.candidateTarget
    field.style.height = "auto"
    // Auto-layout leaves room for the AI toolbar, original and Send.
    // User-controlled expansion still reaches 46% viewport.
    field.style.height = Math.min(Math.max(field.scrollHeight, 60),
      Math.max(90, window.innerHeight * .32)) + "px"
  }

  resizeEditors() {
    this.resizeAi()
    this.composer()?.resizeBody()
    this.alignEditors()
  }

  // Align both textarea edges, Send button centers and grip midpoints
  // against the existing canonical human composer, without hiding its tools.
  alignEditors() {
    if (this.panelTarget.hidden || this.candidateTarget.hidden || !this.hasAiRowTarget) return
    const manualSend = this.form?.querySelector(".composer-controls button.composer-send")
    if (!manualSend) return
    const row = this.aiRowTarget
    row.style.marginRight = "0px"
    const rightDelta = manualSend.getBoundingClientRect().right -
      this.sendAiTarget.getBoundingClientRect().right
    row.style.marginRight = -rightDelta + "px"

    const rowLeft = row.getBoundingClientRect().left
    const gap = parseFloat(window.getComputedStyle(row).columnGap) || 2
    const desired = this.bodyTarget.getBoundingClientRect().left - rowLeft - gap
    const minEditorWidth = 120
    const available = Math.max(0, row.clientWidth -
      this.sendAiTarget.getBoundingClientRect().width - 2 * gap - minEditorWidth)
    row.style.setProperty("--sd-quick-ai-label-width",
      Math.min(Math.max(0, desired), available) + "px")
    const humanGrip = this.form?.querySelector('[data-resize-editor="manual"]')
    const aiGrip = row.querySelector('[data-resize-editor="ai"]')
    const field = aiGrip?.parentElement
    if (humanGrip && aiGrip && field) {
      const human = humanGrip.getBoundingClientRect()
      const bounds = field.getBoundingClientRect()
      const center = human.left + human.width / 2 - bounds.left
      if (human.width > 0 && center >= 0 && center <= bounds.width) {
        aiGrip.style.left = center + "px"
      } else {
        aiGrip.style.removeProperty("left")
      }
    }
  }

  editorForGrip(grip) {
    return grip.dataset.resizeEditor === "ai" ? this.candidateTarget : this.bodyTarget
  }

  setEditorHeight(field, requested) {
    const max = Math.max(90, window.innerHeight * .46)
    field.style.height = Math.min(max, Math.max(60, requested)) + "px"
    if (field === this.candidateTarget) this.aiCustomHeight = true
    else field.dataset.manualHeight = "true"
  }

  beginResize(event) {
    if (event.button !== 0) return
    const grip = event.currentTarget
    const field = this.editorForGrip(grip)
    if (field.hidden || (field === this.candidateTarget && this.panelTarget.hidden)) return
    event.preventDefault()
    this.drag = { id:event.pointerId, field,
      y:event.clientY, height:field.getBoundingClientRect().height }
    grip.setPointerCapture(event.pointerId)
  }

  dragResize(event) {
    if (!this.drag || this.drag.id !== event.pointerId) return
    // Handles sit on the top edge: moving UP increases height.
    this.setEditorHeight(this.drag.field, this.drag.height + this.drag.y - event.clientY)
  }

  endResize(event) {
    if (!this.drag || this.drag.id !== event.pointerId) return
    const grip = event.currentTarget
    if (grip.hasPointerCapture(event.pointerId)) grip.releasePointerCapture(event.pointerId)
    this.drag = null
  }

  resizeWithKeyboard(event) {
    if (!["ArrowUp", "ArrowDown", "Home", "End"].includes(event.key)) return
    const field = this.editorForGrip(event.currentTarget)
    if (field.hidden || (field === this.candidateTarget && this.panelTarget.hidden)) return
    event.preventDefault()
    const current = field.getBoundingClientRect().height
    const wanted = event.key === "Home" ? 60 : event.key === "End"
      ? window.innerHeight * .46 : current + (event.key === "ArrowUp" ? 24 : -24)
    this.setEditorHeight(field, wanted)
  }

  async generate() {
    if (this.element.dataset.personalAiEnabled !== "true") {
      this.application.getControllerForElementAndIdentifier(
        this.element, "personal-ai-readiness")?.explain("beautify")
      return
    }
    if (this.generateTarget.disabled || this.lastGenerated !== null) return
    const approval = this.contextApproval
    if (approval?.fromPlan && this.currentApproval(approval, this.bodyTarget.value, this.currentOptions(), false)) {
      await this.performGeneration(false, approval)
    } else {
      await this.performGeneration(false)
    }
  }

  supportsContext(options = this.currentOptions()) {
    return Boolean(this.element.dataset.quickBeautifyContextPreviewUrl) && options.preset !== "technical_summary"
  }

  usesContext(options = this.currentOptions()) {
    return this.supportsContext(options) && !this.ownDraftOnly
  }

  setOwnDraftOnly(value) {
    if (typeof value !== "boolean" || !this.canChangeRequestOverrides() ||
        !this.element.dataset.quickBeautifyContextPreviewUrl ||
        (!value && !this.supportsContext())) return false
    ++this.epoch
    this.ownDraftOnly = value
    // An explicit quick edit suspends existing M/K/revision selections.
    // Returning to context revalidates them; it never reuses a prior review.
    this.clearContextApproval()
    this.knowledgePlan()?.clearPlanSourceReview()
    this.refresh()
    return true
  }

  knowledgePlan() {
    return this.application.getControllerForElementAndIdentifier(this.element, "ai-answer-entry")
  }

  // Selection is transient metadata only. Never persist instruction text or
  // silently replace an explicitly selected revision with the current one.
  knowledgeKey() { return JSON.stringify([this.beautifyKnowledge || [], this.beautifyHistory, this.beautifyInstructionRevision, this.ownDraftOnly]) }

  instructionPayload(revision = this.beautifyInstructionRevision) {
    return revision === null ? {} : {instruction_revision: revision}
  }

  setInstructionRevision(revision) {
    if (!this.canChangeRequestOverrides() ||
        (revision !== null && (!this.canSelectKnowledge() ||
          !Number.isSafeInteger(revision) || revision < 1 || revision > 1000000000))) return false
    ++this.epoch
    this.beautifyInstructionRevision = revision
    this.clearContextApproval()
    this.knowledgePlan()?.clearPlanSourceReview()
    this.refresh()
    return true
  }

  // Context Studio uses the same request owner as Plan, but applies a new
  // revision only after a successful free server review. No review token is
  // retained from this background selection.
  async applyInstructionSelection(revision, text, accept = () => true) {
    if (!this.canSelectKnowledge() || !Number.isSafeInteger(revision) ||
        revision < 1 || revision > 1000000000 || typeof text !== "string" ||
        !text.trim() || Array.from(text).length > 1200 ||
        new TextEncoder().encode(text).length > 4800) return false
    const draft = this.bodyTarget.value, options = this.currentOptions(), key = this.optionsKey(options)
    const csrf = document.querySelector("meta[name='csrf-token']")?.content
    if (!csrf) return false
    const epoch = ++this.epoch, previous = this.knowledgeKey()
    this.clearContextApproval()
    try {
      const response = await fetch(this.element.dataset.quickBeautifyContextPreviewUrl, {
        method:"POST", credentials:"same-origin", cache:"no-store",
        headers:{"Content-Type":"application/json","Accept":"application/json","X-CSRF-Token":csrf},
        body:JSON.stringify({preview:{mode:"beautify", contextual:true, draft_text:draft,
          preset_id:options.preset, writing_language:options.language, writing_tone:options.tone,
          ...this.knowledgePayload(), ...this.historyPayload(), ...this.instructionPayload(revision)}})
      })
      const data = await response.json()
      if (!response.ok || epoch !== this.epoch || !accept() || !this.canSelectKnowledge() ||
          this.bodyTarget.value !== draft || this.optionsKey() !== key || this.knowledgeKey() !== previous ||
          !this.validKnowledgePreview(data, draft, this.beautifyKnowledge, this.beautifyHistory, revision) ||
          data.room_instruction.text !== text) return false
      readPreparedSpendReview(data)
      return this.setInstructionRevision(revision)
    } catch (_) { return false }
  }

  validInstructionPreview(data, revision = this.beautifyInstructionRevision) {
    const row = data.room_instruction
    if (revision === null) return row === undefined
    return row?.revision_number === revision &&
      row.scope === "low_trust_user_preference_not_evidence" &&
      typeof row.text === "string" && row.text.trim().length > 0 &&
      row.characters === Array.from(row.text).length && row.characters <= 1200 &&
      new TextEncoder().encode(row.text).length <= 4800 &&
      data.effective_plan?.provider_request?.request_metadata?.room_instructions_included === true
  }

  historyPayload(ids = this.beautifyHistory) {
    return ids ? {selected_ids: [...ids]} : {}
  }

  validHistoryPreview(data, expected = this.beautifyHistory) {
    const ids = data.source_ids, rows = data.sources
    if (!Array.isArray(ids) || !Array.isArray(rows) || ids.length !== rows.length ||
        ids.length > 16 || new Set(ids).size !== ids.length ||
        !ids.every((id, i) => Number.isSafeInteger(id) && id > 0 &&
          rows[i]?.ref === "M" + id && /^(you|participant_[1-9]\d*)$/.test(rows[i].speaker) &&
          typeof rows[i].text === "string" && rows[i].text.trim().length > 0) ||
        rows.reduce((sum, row) => sum + Array.from(row.text).length, 0) > 2400) return false
    if (!expected) return data.selected_ids === undefined
    return Array.isArray(data.selected_ids) && data.selected_ids.length === ids.length &&
      data.selected_ids.every((id, i) => id === ids[i]) &&
      ids.length === expected.length && ids.every(id => expected.includes(id))
  }

  async applyHistorySelection(ids, accept = () => true, onCapacityExceeded = () => {}) {
    if (!this.canSelectKnowledge() || !Array.isArray(ids) || !ids.length || ids.length > 16 ||
        new Set(ids).size !== ids.length || !ids.every(id => Number.isSafeInteger(id) && id > 0)) return false
    const draft = this.bodyTarget.value, options = this.currentOptions(), key = this.optionsKey(options)
    const csrf = document.querySelector("meta[name='csrf-token']")?.content
    if (!csrf) return false
    const epoch = ++this.epoch
    const previous = this.knowledgeKey()
    this.clearContextApproval()
    try {
      const response = await fetch(this.element.dataset.quickBeautifyContextPreviewUrl, {
        method:"POST", credentials:"same-origin", cache:"no-store",
        headers:{"Content-Type":"application/json","Accept":"application/json","X-CSRF-Token":csrf},
        body:JSON.stringify({preview:{mode:"beautify", contextual:true, draft_text:draft,
          preset_id:options.preset, writing_language:options.language, writing_tone:options.tone,
          ...this.knowledgePayload(), ...this.historyPayload(ids), ...this.instructionPayload()}})
      })
      const data = await response.json()
      if (epoch !== this.epoch || !accept() || !this.canSelectKnowledge() ||
          this.bodyTarget.value !== draft || this.optionsKey() !== key || this.knowledgeKey() !== previous) return false
      if (response.status === 422 && data.error === "context_capacity_exceeded") {
        onCapacityExceeded()
        return false
      }
      if (!response.ok || !this.validKnowledgePreview(data, draft, this.beautifyKnowledge, ids)) return false
      readPreparedSpendReview(data)
      this.beautifyHistory = Object.freeze([...data.selected_ids])
      this.knowledgePlan()?.clearPlanSourceReview()
      this.refresh()
      return true
    } catch (_) { return false }
  }

  clearHistorySelection(accept = () => true) {
    if (!this.canSelectKnowledge() || !accept()) return false
    ++this.epoch
    this.beautifyHistory = null
    this.clearContextApproval()
    this.knowledgePlan()?.clearPlanSourceReview()
    this.refresh()
    return true
  }

  canSelectKnowledge() {
    return this.canChangeRequestOverrides() && this.usesContext() && Boolean(this.knowledgePlan())
  }

  clearKnowledgeSelection() {
    if (this.pending || this.sending) return false
    this.beautifyKnowledge = Object.freeze([])
    this.clearContextApproval()
    this.knowledgePlan()?.clearPlanSourceReview()
    if (this.generationDetails?.knowledge_refs?.length) {
      this.provenance = null
      this.statusTarget.textContent = this.copyValue.contextStale
      this.statusTarget.hidden = false
    }
    this.refresh()
    return true
  }

  knowledgePayload(rows = this.beautifyKnowledge) {
    return rows.length ? {knowledge_ids: rows.map(row => row.id)} : {}
  }

  validContextPreview(data, draft, options = this.currentOptions()) {
    const plan = data.effective_plan, settings = plan?.one_shot_options
    return data.mode === "beautify" && data.draft_preview === draft &&
      data.provider_called === false && data.budget_reserved === false &&
      data.message_sent === false && data.automatic_send_active === false &&
      plan?.schema_version === 1 && plan.context?.policy === "draft_reference_context" &&
      plan.provider_called === false && plan.budget_reserved === false &&
      settings?.preset_id === options.preset && settings.writing_language === options.language &&
      settings.writing_tone === options.tone
  }

  validEmptyContextPreview(data, draft, options = this.currentOptions()) {
    return this.validContextPreview(data, draft, options) &&
      data.context_status === "no_relevant_context" && data.context_token === null &&
      data.prepared_review_token === undefined && data.prepared_request_id === undefined &&
      data.effective_plan.task === null && data.effective_plan.provider_request === null &&
      Array.isArray(data.source_ids) && data.source_ids.length === 0 &&
      Array.isArray(data.sources) && data.sources.length === 0 &&
      !this.beautifyKnowledge.length && !this.beautifyHistory &&
      this.beautifyInstructionRevision === null && data.room_instruction === undefined &&
      data.knowledge_ids === undefined && data.knowledge_sources === undefined &&
      data.selected_ids === undefined
  }

  validKnowledgePreview(data, draft, expected = this.beautifyKnowledge, history = this.beautifyHistory,
    revision = this.beautifyInstructionRevision) {
    if (!this.validContextPreview(data, draft) || !this.validInstructionPreview(data, revision) ||
        data.context_status !== "ready" || typeof data.context_token !== "string" ||
        !data.context_token || data.effective_plan.task !== "edit_own_draft_with_reference_context" ||
        typeof data.effective_plan.provider_request?.model !== "string" ||
        !Array.isArray(data.effective_plan.provider_request.request_metadata?.prompt_sections) ||
        data.effective_plan.provider_request.request_metadata.room_instructions_included !==
          (revision !== null) ||
        !this.validHistoryPreview(data, history)) return false
    return Boolean(data.source_ids.length || expected.length || revision !== null) &&
      Boolean(this.knowledgePlan()?.validKnowledgeReview(data, expected))
  }

  async applyKnowledgeSelection(rows, accept = () => true, onCapacityExceeded = () => {}) {
    if (!this.canSelectKnowledge() || !Array.isArray(rows) || rows.length < 1 ||
        rows.length > 16 || new Set(rows.map(row => row?.id)).size !== rows.length ||
        !rows.every(row => row && Number.isSafeInteger(row.id) && row.id > 0 &&
          Number.isSafeInteger(row.revision) && row.revision >= 0)) return false
    const knowledge = Object.freeze(rows.map(row => Object.freeze({id: row.id, revision: row.revision})))
    const draft = this.bodyTarget.value, options = this.currentOptions(), key = this.optionsKey(options)
    const csrf = document.querySelector("meta[name='csrf-token']")?.content
    if (!csrf) return false
    const epoch = ++this.epoch
    const previous = this.knowledgeKey()
    this.clearContextApproval()
    try {
      const response = await fetch(this.element.dataset.quickBeautifyContextPreviewUrl, {
        method: "POST", credentials: "same-origin", cache: "no-store",
        headers: {"Content-Type":"application/json","Accept":"application/json","X-CSRF-Token":csrf},
        body: JSON.stringify({preview: {mode:"beautify", contextual:true, draft_text:draft,
          preset_id:options.preset, writing_language:options.language, writing_tone:options.tone,
          ...this.knowledgePayload(knowledge), ...this.historyPayload(), ...this.instructionPayload()}})
      })
      const data = await response.json()
      if (epoch !== this.epoch || !accept() || !this.canSelectKnowledge() ||
          this.bodyTarget.value !== draft || this.optionsKey() !== key || this.knowledgeKey() !== previous) return false
      if (response.status === 422 && data.error === "context_capacity_exceeded") {
        onCapacityExceeded()
        return false
      }
      if (!response.ok || !this.validKnowledgePreview(data, draft, knowledge)) return false
      readPreparedSpendReview(data)
      // Background validation is not a displayed or spend-authorizing review.
      this.beautifyKnowledge = knowledge
      this.knowledgePlan()?.clearPlanSourceReview()
      this.refresh()
      return true
    } catch (_) { return false }
  }

  showKnowledgeReview(data) {
    const parent = this.contextReviewTarget.querySelector("[data-quick-reviewed-knowledge]")
    const plan = this.knowledgePlan()
    if (!parent || !plan) throw new Error("invalid_preview")
    parent.replaceChildren()
    plan.planCapacity(parent, data, plan.planCopyValue)
    if (data.sources.length) plan.planReviewedSources(parent, data, plan.planCopyValue)
    plan.planReviewedKnowledge(parent, data, plan.planCopyValue)
    if (data.room_instruction) plan.planReviewedInstruction(parent, data.room_instruction, plan.planCopyValue)
    parent.querySelectorAll("details").forEach(node => { node.open = true })
    parent.hidden = false
  }

  currentApproval(approval, draft, options, contextual) {
    return approval && approval === this.contextApproval &&
      approval.contextual === contextual && approval.draft === draft &&
      approval.options === this.optionsKey(options) &&
      approval.knowledgeKey === this.knowledgeKey() && Date.now() < approval.expiresAt
  }

  ownReview(data, draft, options, startedAt, fromPlan = false) {
    const plan = data.effective_plan
    const request = plan?.provider_request
    const oneShot = plan?.one_shot_options
    if (data.mode !== "beautify" || data.draft_preview !== draft ||
        data.knowledge_ids !== undefined || data.knowledge_sources !== undefined ||
        data.room_instruction !== undefined || plan?.context?.policy !== "own_draft_only" ||
        !Array.isArray(data.sources) || data.sources.length !== 0 ||
        !Array.isArray(data.source_ids) || data.source_ids.length !== 0 ||
        oneShot?.preset_id !== options.preset || oneShot.writing_language !== options.language ||
        oneShot.writing_tone !== options.tone ||
        typeof request?.model !== "string" || !Array.isArray(request.request_metadata?.prompt_sections) ||
        typeof plan.on_paid_request_reservation_usd !== "string") throw new Error("invalid_preview")
    return {review: readPreparedSpendReview(data), draft, options: this.optionsKey(options),
      contextual: false, fromPlan, retry: false, count: 0, knowledgeKey: this.knowledgeKey(), expiresAt: startedAt + 540000}
  }

  cacheOwnPlan(data, draft, options, startedAt) {
    if (this.usesContext(options) || this.pending || this.sending || this.lastGenerated ||
        this.element.dataset.personalAiEnabled !== "true" || this.bodyTarget.value !== draft ||
        this.optionsKey() !== this.optionsKey(options)) return
    this.clearContextApproval()
    this.contextApproval = this.ownReview(data, draft, options, startedAt, true)
  }

  showOwnReview(data, options) {
    const plan = data.effective_plan
    const labels = this.copyValue.inspectorValues || {}
    const label = value => labels[value] || value
    const request = plan.provider_request
    const summary = this.contextReviewTarget.querySelector("[data-quick-own-plan-summary]")
    const tree = this.contextReviewTarget.querySelector("[data-quick-own-plan-tree]")
    const template = this.element.querySelector("template[data-ai-plan-icons]")
    summary.textContent = [request.model, label(options.preset), label(options.language),
      label(options.tone), this.copyValue.ownReviewReserve.replace("{amount}",
        plan.on_paid_request_reservation_usd)].join(" · ")
    renderPromptTree(tree, request.request_metadata, this.copyValue, name =>
      template?.content.querySelector('[data-plan-icon="' + name + '"] svg')?.cloneNode(true))
    this.contextReviewTarget.querySelector("[data-quick-own-plan]").hidden = false
  }

  renderContextIndicator() {
    if (!this.hasContextIndicatorTarget) return
    const enabled = this.element.dataset.personalAiEnabled === "true"
    const supported = this.usesContext()
    const ready = enabled && supported && this.contextApproval?.contextual && Date.now() < this.contextApproval.expiresAt
    const state = !enabled ? "blocked" : !supported ? "own_draft" : ready ? "previewed" : "unchecked"
    this.contextIndicatorTarget.dataset.state = state
    this.contextIndicatorTarget.textContent = ready
      ? this.copyValue.contextReady.replace("{count}", String(this.contextApproval.count))
      : this.copyValue[({blocked:"contextIndicatorBlocked",own_draft:"contextIndicatorOwn",unchecked:"contextIndicatorUnchecked"})[state]]
  }

  clearContextApproval() {
    clearTimeout(this.contextExpiryTimer)
    this.contextApproval = null
    if (this.hasContextReviewTarget) {
      this.contextReviewTarget.hidden = true
      const knowledge = this.contextReviewTarget.querySelector("[data-quick-reviewed-knowledge]")
      if (knowledge) { knowledge.replaceChildren(); knowledge.hidden = true }
      const own = this.contextReviewTarget.querySelector("[data-quick-own-plan]")
      if (own) {
        own.hidden = true
        own.open = false
        own.querySelector("[data-quick-own-plan-summary]").textContent = ""
        own.querySelector("[data-quick-own-plan-tree]").replaceChildren()
      }
    }
    if (this.hasContextConfirmTarget) this.contextConfirmTarget.disabled = true
    this.renderContextIndicator()
  }

  async confirmContext() {
    const approval = this.contextApproval
    if (!approval || this.pending || this.sending) return
    if (this.element.dataset.personalAiEnabled !== "true" ||
        !this.currentApproval(approval, this.bodyTarget.value, this.currentOptions(), this.usesContext())) {
      this.clearContextApproval()
      this.statusTarget.textContent = this.copyValue.contextStale
      this.statusTarget.hidden = false
      return
    }
    await this.performGeneration(approval.retry, approval)
  }

  async performGeneration(isRetry, approval = null) {
    const editor = this.editor()
    if (this.element.dataset.personalAiEnabled !== "true" || this.pending || this.sending || editor?.generating || !this.valid(this.bodyTarget.value)) return
    const original = this.bodyTarget.value
    const options = this.currentOptions()
    const preset = options.preset
    const endpoint = this.element.dataset.quickBeautifyUrl
    if (!endpoint || !PRESETS.includes(preset)) {
      this.discard(this.copyValue.unavailable, true)
      return
    }
    if (EMAIL.test(original) || TOKEN.test(original)) {
      this.discard(this.copyValue.sensitive, true)
      return
    }
    const csrf = document.querySelector("meta[name='csrf-token']")?.content
    if (!csrf) {
      this.discard(this.copyValue.unavailable, true)
      return
    }
    const contextual = this.usesContext(options)
    const knowledge = this.beautifyKnowledge
    const history = this.beautifyHistory
    const knowledgeKey = this.knowledgeKey()
    const instructionRevision = this.beautifyInstructionRevision
    if ((knowledge.length || history || instructionRevision !== null) && !contextual && !this.ownDraftOnly) {
      this.clearContextApproval()
      this.panelTarget.hidden = false
      this.statusTarget.textContent = this.copyValue.contextStale
      this.statusTarget.hidden = false
      return
    }
    const previewUrl = contextual ? this.element.dataset.quickBeautifyContextPreviewUrl :
      this.element.dataset.aiDraftWorkingPreviewUrl
    if (approval && !this.currentApproval(approval, original, options, contextual)) return
    if (!previewUrl) {
      this.discard(this.copyValue.unavailable, true)
      return
    }
    this.clearContextApproval()
    const epoch = ++this.epoch
    this.source = original
    this.preset = preset
    if (!isRetry) {
      this.modelText = null
      this.provenance = null
    }
    this.panelTarget.hidden = false
    this.element.classList.add("sd-quick-beautify-active")
    if (!isRetry) {
      this.candidateTarget.value = ""
      this.candidateTarget.hidden = true
      this.costTarget.hidden = true
      this.costTarget.textContent = ""
    }
    this.settingsPanelTarget.hidden = true
    this.settingsToggleTarget.setAttribute("aria-expanded", "false")
    this.statusTarget.hidden = false
    this.statusTarget.textContent = approval ? this.copyValue.working :
      (contextual ? this.copyValue.contextChecking : this.copyValue.ownReviewChecking)
    this.pending = true
    if (editor) { editor.generating = true; editor.updateButtons() }
    this.resizeEditors()
    this.refresh()
    try {
      if (!approval) {
        const startedAt = Date.now()
        const response = await fetch(previewUrl, {
          method: "POST", credentials: "same-origin",
          headers: {"Content-Type":"application/json","Accept":"application/json","X-CSRF-Token":csrf},
          body: JSON.stringify({preview: {mode:"beautify",
            ...(contextual ? {contextual:true} : {working_copy:true}), draft_text:original,
            preset_id:preset, writing_language:options.language, writing_tone:options.tone,
            ...(contextual ? {...this.knowledgePayload(knowledge), ...this.historyPayload(history),
              ...this.instructionPayload(instructionRevision)} : {})}})
        })
        const plan = await response.json()
        if (!response.ok) throw new Error(contextual && response.status === 422 &&
          plan.error === "context_capacity_exceeded" ? "capacityExceeded" : "preview_failed")
        if (epoch !== this.epoch || !this.element.isConnected || this.bodyTarget.value !== original ||
            this.optionsKey() !== this.optionsKey(options) || this.knowledgeKey() !== knowledgeKey ||
            this.element.dataset.personalAiEnabled !== "true") return
        if (!this.hasContextReviewTarget || !this.hasContextConfirmTarget ||
            !this.hasContextSummaryTarget) throw new Error("invalid_preview")
        if (contextual && plan.context_status === "no_relevant_context") {
          if (!this.validEmptyContextPreview(plan, original, options)) throw new Error("invalid_preview")
          this.statusTarget.textContent = this.copyValue.contextEmpty
          return
        }
        if (contextual) {
          if (!this.validKnowledgePreview(plan, original, knowledge)) throw new Error("invalid_preview")
          const review = readPreparedSpendReview(plan)
          this.contextApproval = {token:plan.context_token, review, draft:original, contextual:true,
            options:this.optionsKey(options), knowledgeKey, retry:isRetry,
            sourceIds:Object.freeze([...plan.source_ids]),
            count:plan.source_ids.length + knowledge.length, expiresAt:startedAt+240000}
          this.showKnowledgeReview(plan)
        } else {
          this.contextApproval = {...this.ownReview(plan, original, options, startedAt), retry:isRetry}
          this.showOwnReview(plan, options)
        }
        this.contextExpiryTimer = setTimeout(() => {
          this.clearContextApproval()
          this.statusTarget.textContent = this.copyValue.contextStale
          this.statusTarget.hidden = false
        }, Math.max(0, this.contextApproval.expiresAt - Date.now()))
        this.contextSummaryTarget.textContent = contextual ?
          this.copyValue.contextReady.replace("{count}", String(plan.source_ids.length + knowledge.length)) :
          this.copyValue.ownReviewReady
        this.contextConfirmTarget.querySelector("[data-quick-review-confirm-label]").textContent =
          contextual ? this.copyValue.contextConfirm : this.copyValue.ownReviewConfirm
        this.contextReviewTarget.hidden = false
        this.contextConfirmTarget.disabled = false
        this.statusTarget.hidden = true
        return
      }
      const response = await fetch(endpoint, {
        method: "POST", credentials: "same-origin",
        headers: {"Content-Type":"application/json","Accept":"application/json","X-CSRF-Token":csrf},
        body: JSON.stringify({draft:{
          text: original, preset_id: preset, consent:"1",
          writing_language: options.language, writing_tone: options.tone,
          request_id: approval.review.requestId, prepared_review_token: approval.review.token,
          ...(contextual ? {context_token: approval.token, ...this.knowledgePayload(knowledge),
            ...this.historyPayload(history), ...this.instructionPayload(instructionRevision)} : {})
        }})
      })
      if (!response.ok) throw new Error("request_failed")
      const result = await response.json()
      if (!this.valid(result.text)) throw new Error("invalid_result")
      if (epoch !== this.epoch || !this.element.isConnected ||
          this.bodyTarget.value !== original || this.element.dataset.personalAiEnabled !== "true") return
      if (this.optionsKey() !== this.optionsKey(options) || this.knowledgeKey() !== knowledgeKey) {
        this.statusTarget.textContent = this.copyValue.staleSettings
        return
      }
      const reviewedIds = contextual ? approval.sourceIds : []
      if (contextual && (!Array.isArray(result.source_ids) || result.source_ids.length !== reviewedIds.length ||
          result.source_ids.some((id, i) => id !== reviewedIds[i]) ||
          !Array.isArray(result.generation_details?.source_refs) ||
          result.generation_details.source_refs.length !== reviewedIds.length ||
          result.generation_details.source_refs.some((ref, i) => ref !== "M" + reviewedIds[i]))) {
        throw new Error("invalid_result")
      }
      const refs = result.generation_details?.knowledge_refs
      if (contextual && knowledge.length ? (!Array.isArray(refs) || refs.length !== knowledge.length ||
          !knowledge.every((row, i) => refs[i] === "K" + row.id)) : refs !== undefined) {
        throw new Error("invalid_result")
      }
      const actualInstructionRevision = result.generation_details?.instruction_revision
      if (!contextual || instructionRevision === null ? actualInstructionRevision !== undefined :
          actualInstructionRevision !== instructionRevision) throw new Error("invalid_result")
      this.lastGenerated = {...options}
      this.generationDetails = result.generation_details ? Object.freeze({...result.generation_details}) : null
      this.costTarget.textContent = "$" + String(result.cost_usd ?? this.copyValue.unknown)
      this.costTarget.hidden = false
      if (result.outcome === "unchanged" || result.text === original) {
        this.modelText = null
        this.provenance = null
        this.candidateTarget.value = ""
        this.candidateTarget.hidden = true
        this.statusTarget.textContent = this.copyValue.unchanged
        return
      }
      this.modelText = result.text
      this.provenance = typeof result.provenance_token === "string" ?
        result.provenance_token : null
      this.candidateTarget.value = result.text
      this.candidateTarget.hidden = false
      this.statusTarget.textContent = this.provenance ? "" : this.copyValue.proofUnavailable
      this.statusTarget.hidden = !!this.provenance
      this.aiCustomHeight = false
      this.resizeEditors()
      this.panelTarget.scrollTop = 0
    } catch (error) {
      if (epoch === this.epoch) {
        this.clearContextApproval()
        this.statusTarget.hidden = false
        this.statusTarget.textContent = error.message === "capacityExceeded" ?
          this.knowledgePlan().planCopyValue.capacityExceeded :
          approval ? this.copyValue.failed : this.copyValue.ownReviewFailed
      }
    } finally {
      this.pending = false
      if (editor) { editor.generating = false; editor.updateButtons() }
      this.refresh()
    }
  }

  // formdata is constructed by Turbo after the submit event. No alternate
  // endpoint, draft replacement or duplicate Send is used.
  beforeSubmit(event) {
    this.submittingAi = event.submitter === this.sendAiTarget
    this.aiSubmission = null
    if (this.submittingAi && !this.canAiSend()) {
      event.preventDefault()
      this.submittingAi = false
      return
    }
    if (this.submittingAi) {
      this.aiSubmission = {
        body: this.candidateTarget.value,
        source: this.modelText,
        proof: this.provenance
      }
    }
  }

  formData(event) {
    // Turbo may set sending=true before constructing FormData.
    // Retain the reviewed snapshot from submit, not live mutable controls.
    if (!this.submittingAi || !this.aiSubmission) return
    event.formData.set("message[send_variant]", "ai")
    event.formData.set("message[ai_body]", this.aiSubmission.body)
    event.formData.set("message[ai_source]", this.aiSubmission.source)
    event.formData.set("message[ai_proof]", this.aiSubmission.proof)
  }

  submitStart() {
    this.sending = true
    this.refresh()
  }

  submitEnd(event) {
    this.sending = false
    this.submittingAi = false
    this.aiSubmission = null
    if (event.detail.success) {
      this.beautifyInstructionRevision = null
      this.discard()
      this.bodyTarget.removeAttribute("data-manual-height")
      this.aiCustomHeight = false
    }
    this.refresh()
  }
}
