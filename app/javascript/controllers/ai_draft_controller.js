import { MAX_CONTEXT_SOURCES, MAX_CONTEXT_CHARS } from "../lib/context_source_limits"
import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/confirmation_dialog"
import { readPreparedSpendReview } from "../lib/prepared_spend_review"
import { prependLanguageFlag } from "../lib/language_flag"
import { renderPromptTree } from "../lib/generation_prompt_tree"
import { renderDeliverablePreview, safeSourceLink } from "../lib/ai_deliverable_preview"
import { briefSessionKey, storeBrief, readBrief, discardBrief } from "../lib/ai_brief_session_cache"
import { localTemplateKey, validAuthorNote, normalizedTemplate, readLocalTemplates,
  writeLocalTemplates, MAX_TEMPLATES } from "../lib/local_ai_templates"

// H3e: local draft + opt-in, single-request Grok suggestion.
// Changes require Apply; sending remains a distinct user action.
const GENERATE_LABELS = Object.freeze({
  polish_clarity: "Improve with Grok",
  professional_client_reply: "Draft client reply with Grok",
  friendly: "Rewrite with Grok",
  concise: "Shorten with Grok",
  translate_preserving_tone: "Translate with Grok",
  technical_summary: "Summarize with Grok"
})
const TRANSLATION_ID = "translate_preserving_tone"
const SUPPORTED_LANGUAGES = Object.freeze(["en", "ru", "hy", "es"])
const MAX_CHARS = 5000
const MAX_BYTES = 20000
const CONTROL = /[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/
const EMAIL = /\b[A-Z0-9._%+\-]+@[A-Z0-9.\-]+\.[A-Z]{2,}\b/i
const POSSIBLE_TOKEN = /\b(?:sk-(?:proj-)?[A-Za-z0-9_-]{16,}|gh[pousr]_[A-Za-z0-9]{16,}|AIza[A-Za-z0-9_-]{24,})\b/

export default class extends Controller {
  static targets = [
    "body", "toggle", "panel", "preset", "editor",
    "result", "status", "counter", "apply", "undo",
    "settingsPanel", "roomFeedback", "presetBadge", "browserName", "roomStyleLabel", "profile", "profileSummary",
    "languageSelect", "toneSelect", "roomSyncStatus", "preferenceOrigin", "resetRoomDefaults",
    "roomSummaryProfile", "roomSummaryLanguage", "roomSummaryStyle",
    "spellToggle", "spellState", "autoIndicator", "aiIndicator", "spellIndicator", "spellIndicatorLabel",
    "generateButton", "generateLabel", "comparison", "originalText",
    "manualOptions", "manualPreset", "manualLanguage", "manualTone", "manualReset",
    "manualPreviewButton", "manualPreviewStatus", "manualPreview", "manualPreviewDraft", "manualPreviewFacts", "manualPreviewRules",
    "translationPreviewButton", "translationPreviewStatus", "translationPreview", "translationPreviewDraft", "translationPreviewFacts", "translationPreviewRules",
    "editorLabel", "styleLabel", "styleDetails", "quickUndo", "backdrop", "providerCost",
    "translationControls", "targetLocale", "translateButton", "profileCurrent", "profileDisclosure", "profileContent",
    "smartReplyToggle", "smartReplyState", "smartReplyStatus",
    "replyButton", "replyLabel", "contextSources",
    "legacyReview", "legacyReviewFacts", "legacyReviewSources", "legacyReviewRequest", "legacyReviewDetails",
    "taskControls", "taskSelect", "taskButton", "taskLabel", "contextAvailability",
    "briefSpendConsentRow", "briefSpendConsent",
    "taskPicker", "taskOption", "taskSummaryLabel",
    "consentSummary", "consentCount", "consentCompact", "consentMembers",
    "preview", "previewBody", "previewSources", "copyButton", "exportButton", "reviewDocumentButton", "structuredReview", "previewFeedback",
    "previewDraftButton",
    "customHint", "templateName", "templateList", "templateFeedback",
    "sourceReviewButton", "sourceReviewStatus", "sourceReviewList", "workflowNotice", "sourceReviewRules",
    "roomInstructionToggle", "roomInstructionPreview", "roomInstructionRevision", "roomInstructionText",
    "businessPlan", "businessPlanHeading", "businessPlanSources", "businessPlanChecks",
    "evidenceReview", "evidenceReviewSummary", "evidenceReviewIssues"
  ]
  static values = { copy: Object, roomPreferenceCopy: Object }

  aiText(key, args = {}) {
    let value = this.copyValue[key] || key
    for (const [name, text] of Object.entries(args)) value = value.replaceAll(`{${name}}`, String(text))
    return value
  }

  connect() {
    this.selectedPresetId = this.presetTargets[0]?.dataset.presetId
    this.selectedProfileId = "universal"
    this.selectedLanguage = "auto"
    this.selectedTone = "neutral"
    this.preferenceSaveQueue = Promise.resolve()
    this.preferenceSaveSerial = 0
    this.preferenceConfirmedSerial = 0
    this.sharedPreferenceRevision = Number(this.element.dataset.aiDraftSharedRevision || 0)
    this.boundSharedDefaults = event => this.refreshInheritedSharedDefaults(event.detail?.revision)
    this.element.addEventListener("shared-writing-defaults:confirmed", this.boundSharedDefaults)
    this.hasSavedPreset = false
    this.manuallySelectedPreset = false
    this.spellcheckEnabled = true
    this.storageAvailable = true
    this.restoreRoomPreferences()
    this.restoreServerRoomPreferences()
    this.customWriting = this.readCustomWriting()
    this.customRevision = 0
    this.customSyncBlocked = false
    try {
      const saved = JSON.parse(this.element.dataset.aiDraftCustomPreference || "null")
      if (!this.acceptServerCustom(saved, true)) this.customSyncBlocked = true
    } catch (_) { this.customSyncBlocked = true }
    if (this.customRevision === 0 && this.selectedProfileId === null &&
        (this.element.dataset.aiDraftPreferenceSource === "room" || !this.customWriting)) this.rememberCustomWriting()
    this.manualEpoch = 0
    this.manualPreviewEpoch = 0
    this.manualPreviewSnapshot = null
    this.sourceText = null
    this.editorTouched = false
    this.internalUpdate = false
    this.undoRecord = null
    this.generating = false
    this.generatedApplied = false
    this.contextReady = false
    this.contextGranted = false
    this.contextStatusError = false
    this.consentReadVersion = 0
    this.consentUpdating = false
    this.consentSignature = null
    this.previewKind = null
    this.previewSourceLinks = {}
    this.briefRecoveryAttempted = false
    this.restoredBriefVisible = false
    this.briefRecoveryKey = briefSessionKey(
      this.element.dataset.aiDraftUserId, this.element.dataset.aiDraftRoomId
    )
    this.legacyReviewEpoch = 0
    this.legacyReviewSnapshot = null
    this.sourceReviewEpoch = 0
    this.reviewingSources = false
    this.sourceSelectionToken = null
    this.sourceReviewRows = []
    this.sourceSelectionIds = []
    this.roomInstructionReview = null
    this.businessPlanKind = null
    this.selectedTemplateName = null
    this.localTemplates = []
    this.loadLocalTemplates()
    this.selectVisualState()
    this.renderRoomState()
    this.renderExperienceProfileState()
    if (this.hasBrowserNameTarget) this.browserNameTarget.textContent = this.aiText("device", {browser: this.detectBrowser().split(" · ")[0]})
    if (this.hasTaskSelectTarget) this.changeContextTask()
    this.updateButtons()
    this.boundSheetKeydown = event => this.sheetKeydown(event)
    document.addEventListener("keydown", this.boundSheetKeydown)
    this.boundPositionSheet = () => this.positionSheet()
    window.addEventListener("resize", this.boundPositionSheet)
    this.syncSheet()
    if (this.hasSmartReplyToggleTarget) {
      this.loadSmartReplyStatus()
      // Authorized room metadata only; never polls message content.
      this.consentTimer = window.setInterval(() => {
        if (!document.hidden && !this.consentUpdating) this.loadSmartReplyStatus()
      }, 6000)
      this.consentVisibility = () => {
        if (!document.hidden && !this.consentUpdating) this.loadSmartReplyStatus()
      }
      document.addEventListener("visibilitychange", this.consentVisibility)
    }
    // Navigation from room-local AI Workspace prepares the editor only.
    // It never enables consent, selects sources, or dispatches a provider call.
    if (this.hasTaskSelectTarget &&
        window.location.pathname === this.element.dataset.aiDraftRoomPath &&
        new URLSearchParams(window.location.search).get("ai_task") === "client_brief") {
      this.taskSelectTarget.value = "client_brief"
      this.changeContextTask()
      this.showEditor()
      this.setStatus(this.aiText("brief_selected"))
    }
  }

  disconnect() {
    ++this.manualEpoch
    ++this.manualPreviewEpoch
    this.profileAnimation?.cancel()
    this.element.removeEventListener("shared-writing-defaults:confirmed", this.boundSharedDefaults)
    this.sharedPreferenceRead?.abort()
    this.clearLegacyReview()
    this.sourceReviewEpoch += 1
    document.removeEventListener("keydown", this.boundSheetKeydown)
    window.removeEventListener("resize", this.boundPositionSheet)
    window.clearInterval(this.consentTimer)
    if (this.consentVisibility) document.removeEventListener("visibilitychange", this.consentVisibility)
    this.consentReadVersion += 1
    // Turbo navigation must never leave a modal in the browser top layer.
    for (const sheet of [this.panelTarget, this.settingsPanelTarget]) {
      if (sheet.open) sheet.close()
    }
    document.body.classList.remove("sd-ai-sheet-open")
  }

  get activeSheet() {
    if (!this.panelTarget.hidden) return this.panelTarget
    if (!this.settingsPanelTarget.hidden) return this.settingsPanelTarget
    return null
  }

  positionSheet() {
    const room = document.querySelector("#room_container")
    if (!room) return
    const bounds = room.getBoundingClientRect()
    const gutter = window.innerWidth <= 600 ? 10 : 16
    const left = Math.max(gutter, bounds.left + gutter)
    const right = Math.max(gutter, window.innerWidth - bounds.right + gutter)
    const top = Math.max(gutter, Math.min(window.innerHeight - 110, bounds.top + gutter))
    for (const sheet of [this.panelTarget, this.settingsPanelTarget]) {
      sheet.style.setProperty("--sd-ai-room-left", Math.round(left) + "px")
      sheet.style.setProperty("--sd-ai-room-right", Math.round(right) + "px")
      sheet.style.setProperty("--sd-ai-room-top", Math.round(top) + "px")
    }
  }

  syncSheet() {
    this.positionSheet()
    // A native modal dialog escapes transformed/overflow-clipped chat containers
    // via the browser top layer. Close the previous view before opening another.
    for (const sheet of [this.panelTarget, this.settingsPanelTarget]) {
      if (sheet.hidden && sheet.open) sheet.close()
    }
    const active = this.activeSheet
    if (active && !active.open) active.show()
    this.backdropTarget.hidden = true
    document.body.classList.remove("sd-ai-sheet-open")
  }

  dismissOnBackdrop(event) {
    // Native ::backdrop clicks dispatch on the dialog itself; clicks within
    // the actual sheet must never discard an in-progress working copy.
    if (event.target !== event.currentTarget) return
    const bounds = event.currentTarget.getBoundingClientRect()
    if (event.clientX < bounds.left || event.clientX > bounds.right ||
        event.clientY < bounds.top || event.clientY > bounds.bottom) this.close()
  }

  sheetKeydown(event) {
    const sheet = this.activeSheet
    if (!sheet) return
    if (event.key === "Escape") {
      // The canonical ui-select handles Escape in the capture phase.
      // Respect its dismissal/focus restoration; the same key must not
      // close the parent sheet and discard the user's working context.
      if (event.defaultPrevented) return
      event.preventDefault()
      if (this.hasTaskPickerTarget && this.taskPickerTarget.open &&
          this.taskPickerTarget.contains(event.target)) {
        this.taskPickerTarget.open = false
        this.taskPickerTarget.querySelector("summary")?.focus()
        return
      }
      this.close()
      return
    }
    if (event.key !== "Tab") return
    const focusable = Array.from(sheet.querySelectorAll(
      'button:not([disabled]):not([hidden]), textarea:not([disabled]), input:not([disabled]), summary, a[href]'
    )).filter(node => node.getClientRects().length && !node.closest("[hidden]"))
    if (!focusable.length) return
    const first = focusable[0], last = focusable[focusable.length - 1]
    if (!sheet.contains(document.activeElement) || (event.shiftKey && document.activeElement === first)) {
      event.preventDefault()
      ;(event.shiftKey ? last : first).focus()
    } else if (!event.shiftKey && document.activeElement === last) {
      event.preventDefault()
      first.focus()
    }
  }

  get templateStorageKey() {
    return localTemplateKey(this.element.dataset.aiDraftUserId, this.element.dataset.aiDraftRoomId)
  }

  loadLocalTemplates() {
    if (!this.hasTemplateListTarget) return
    const loaded = readLocalTemplates(this.templateStorageKey)
    this.localTemplates = loaded || []
    this.renderLocalTemplates()
    if (!loaded) this.templateFeedbackTarget.textContent =
      this.aiText("template_unavailable")
  }

  renderLocalTemplates() {
    if (!this.hasTemplateListTarget) return
    const fragment = document.createDocumentFragment()
    this.localTemplates.forEach((entry, index) => {
      const item = document.createElement("li")
      item.className = "sd-ai-local-template"
      const panel = document.createElement("details")
      panel.className = "sd-ai-local-template__details"
      const summary = document.createElement("summary")
      summary.className = "sd-ai-local-template__summary"
      const number = document.createElement("span")
      number.className = "sd-ai-local-template__number"
      number.textContent = `#${index + 1}`
      const name = document.createElement("strong")
      name.className = "sd-ai-local-template__name"
      name.textContent = entry.name
      summary.append(number, name)
      const content = document.createElement("p")
      content.className = "sd-ai-local-template__content"
      // Text only: never interpret saved local instructions as HTML.
      content.textContent = entry.instruction
      const actions = document.createElement("div")
      actions.className = "sd-ai-local-template__actions"
      const use = document.createElement("button")
      use.type = "button"
      use.textContent = this.aiText("use")
      use.setAttribute("aria-label", this.aiText("use_template", {name: entry.name}))
      use.addEventListener("click", () => this.chooseLocalTemplate(index))
      const remove = document.createElement("button")
      remove.type = "button"
      remove.textContent = this.aiText("delete")
      remove.className = "sd-ai-local-template__delete"
      remove.setAttribute("aria-label", this.aiText("delete_template", {name: entry.name}))
      remove.addEventListener("click", () => this.deleteLocalTemplate(index))
      actions.append(use, remove)
      panel.append(summary, content, actions)
      item.append(panel)
      fragment.append(item)
    })
    this.templateListTarget.replaceChildren(fragment)
  }

  editCustomHint() {
    this.clearSourceReview()
    // Explicit Save is the only persistence path.
    this.templateFeedbackTarget.textContent = this.customHintTarget.value.trim()
      ? this.aiText("changed")
      : this.aiText("template_empty")
  }

  chooseLocalTemplate(index) {
    const entry = this.localTemplates[index]
    if (!entry || !this.hasCustomHintTarget) return
    this.customHintTarget.value = entry.instruction
    this.clearSourceReview()
    this.templateNameTarget.value = entry.name
    this.selectedTemplateName = entry.name
    this.templateFeedbackTarget.textContent = this.aiText("loaded")
    this.customHintTarget.focus()
  }

  newLocalTemplate() {
    this.selectedTemplateName = null
    this.templateNameTarget.value = ""
    this.templateFeedbackTarget.textContent = this.aiText("new_template")
    this.templateNameTarget.focus()
  }

  saveLocalTemplate() {
    if (!this.hasCustomHintTarget || this.generating) return
    const entry = normalizedTemplate(this.templateNameTarget.value, this.customHintTarget.value)
    if (!entry) {
      this.templateFeedbackTarget.textContent =
        this.aiText("template_invalid")
      return
    }
    const existing = this.localTemplates.findIndex(e =>
      e.name.toLocaleLowerCase() === entry.name.toLocaleLowerCase())
    const selected = this.selectedTemplateName === null ? -1 :
      this.localTemplates.findIndex(e => e.name === this.selectedTemplateName)
    if (existing >= 0 && existing !== selected) {
      this.templateFeedbackTarget.textContent = this.aiText("template_duplicate")
      return
    }
    const next = [...this.localTemplates]
    if (selected >= 0) next[selected] = entry
    else if (next.length >= MAX_TEMPLATES) {
      this.templateFeedbackTarget.textContent = this.aiText("template_limit")
      return
    } else next.push(entry)
    if (!writeLocalTemplates(this.templateStorageKey, next)) {
      this.templateFeedbackTarget.textContent = this.aiText("template_save_failed")
      return
    }
    this.localTemplates = next
    this.selectedTemplateName = entry.name
    this.templateNameTarget.value = entry.name
    this.renderLocalTemplates()
    this.templateFeedbackTarget.textContent = this.aiText("saved")
  }

  async deleteLocalTemplate(index) {
    const entry = this.localTemplates[index]
    if (!entry || this.generating) return
    const storageKey = this.templateStorageKey
    const accepted = await requestConfirmation({
      message: this.aiText("confirm_template", {name: entry.name}), kind: "delete", danger: true
    })
    if (!accepted || !this.element.isConnected || this.generating ||
        this.templateStorageKey !== storageKey || this.localTemplates[index] !== entry) return
    const next = this.localTemplates.filter((_, i) => i !== index)
    if (!writeLocalTemplates(this.templateStorageKey, next)) {
      this.templateFeedbackTarget.textContent = this.aiText("template_delete_failed")
      return
    }
    this.localTemplates = next
    if (this.selectedTemplateName === entry.name) {
      this.selectedTemplateName = null
      this.templateNameTarget.value = ""
    }
    this.renderLocalTemplates()
    this.templateFeedbackTarget.textContent =
      this.aiText("template_deleted")
  }

  get roomPreferenceKey() {
    const user = this.element.dataset.aiDraftUserId
    const room = this.element.dataset.aiDraftRoomId
    return /^\d+$/.test(user || "") && /^\d+$/.test(room || "")
      ? `turbo-chat:writing:v1:user:${user}:room:${room}`
      : null
  }

  get customWritingKey() {
    return this.roomPreferenceKey ? this.roomPreferenceKey + ":custom:v1" : null
  }

  readCustomWriting() {
    try {
      const saved = JSON.parse(window.localStorage.getItem(this.customWritingKey) || "null")
      if (saved && this.presetTargets.some(item => item.dataset.presetId === saved.style) &&
          ["auto", "ru", "en", "hy", "es"].includes(saved.language) &&
          ["neutral", "professional", "warm", "technical"].includes(saved.tone)) return saved
    } catch (_) {}
    return null
  }

  // The independent server slot wins over stale browser-local history.
  // A missing server slot leaves a legacy local snapshot available for
  // explicit selection only; opening the page never sends a write.
  acceptServerCustom(slot, applySnapshot) {
    if (!slot || !Number.isSafeInteger(slot.revision) || slot.revision < 0) return false
    if (slot.configured === true) {
      const saved = slot.preference
      if (slot.revision < 1 || !saved || saved.profile_id !== null ||
          !this.presetTargets.some(item => item.dataset.presetId === saved.writing_style) ||
          !["auto", "ru", "en", "hy", "es"].includes(saved.language) ||
          !["neutral", "professional", "warm", "technical"].includes(saved.tone)) return false
      if (applySnapshot) {
        this.customWriting = {style: saved.writing_style, language: saved.language, tone: saved.tone}
        try {
          if (this.customWritingKey) window.localStorage.setItem(this.customWritingKey, JSON.stringify(this.customWriting))
        } catch (_) {}
      }
    } else if (slot.configured !== false || slot.revision !== 0 || slot.preference !== null) {
      return false
    }
    this.customRevision = slot.revision
    this.element.dataset.aiDraftCustomPreference = JSON.stringify(slot)
    return true
  }

  rememberCustomWriting() {
    this.customWriting = { style: this.selectedPresetId, language: this.selectedLanguage, tone: this.selectedTone }
    try {
      if (!this.customWritingKey) throw new Error("Invalid room scope")
      window.localStorage.setItem(this.customWritingKey, JSON.stringify(this.customWriting))
    } catch (_) {
      // Keep the current custom snapshot in memory, but report persistence
      // limitations when the user explicitly changes a preference.
      return false
    }
    return true
  }

  toggleProfiles(event) {
    if (!this.hasProfileDisclosureTarget || !this.hasProfileContentTarget ||
        window.matchMedia("(prefers-reduced-motion: reduce)").matches ||
        !this.profileContentTarget.animate) return
    event.preventDefault()
    const details = this.profileDisclosureTarget
    const content = this.profileContentTarget
    const opening = this.profileAnimation ? !this.profileOpening : !details.open
    const from = content.getBoundingClientRect().height
    this.profileAnimation?.cancel()
    this.profileOpening = opening
    if (opening) details.open = true
    const to = opening ? content.scrollHeight : 0
    const animation = content.animate([{height: from + "px", opacity: opening ? .6 : 1},
      {height: to + "px", opacity: opening ? 1 : 0}], {duration: 190, easing: "ease-in-out"})
    this.profileAnimation = animation
    animation.onfinish = () => {
      if (this.profileAnimation !== animation) return
      if (!opening) details.open = false
      this.profileAnimation = null
    }
  }

  restoreRoomPreferences() {
    try {
      const key = this.roomPreferenceKey
      const saved = key ? JSON.parse(window.localStorage.getItem(key) || "null") : null
      if (!saved || typeof saved !== "object" || Array.isArray(saved)) return
      const allowed = this.presetTargets.map(button => button.dataset.presetId)
      const savedStyle = saved.preset === TRANSLATION_ID ? "polish_clarity" : saved.preset
      if (typeof savedStyle === "string" && allowed.includes(savedStyle)) {
        this.selectedPresetId = savedStyle
        this.hasSavedPreset = true
        // Pre-profile local settings remain a deliberate custom style.
        this.selectedProfileId = null
      }
      if (typeof saved.profile === "string" &&
          this.profileTargets.some(item => item.dataset.profileId === saved.profile)) {
        const profile = this.profileTargets.find(item => item.dataset.profileId === saved.profile)
        if (profile?.dataset.profileStyle === this.selectedPresetId) {
          this.selectedProfileId = saved.profile
        }
      }
      if (typeof saved.spellcheck === "boolean") this.spellcheckEnabled = saved.spellcheck
      if (["auto", "ru", "en", "hy", "es"].includes(saved.language)) this.selectedLanguage = saved.language
      if (["neutral", "professional", "warm", "technical"].includes(saved.tone)) this.selectedTone = saved.tone
    } catch (_) {
      this.storageAvailable = false
    }
  }

  // Persisted room/account choices override this device's legacy localStorage.
  // Shared defaults are resolved server-side; when no server layer is configured
  // preserve the existing unsaved device style and advisory draft selection.
  restoreServerRoomPreferences() {
    try {
      const effective = JSON.parse(this.element.dataset.aiDraftEffectivePreference || "null")
      const roomSaved = JSON.parse(this.element.dataset.aiDraftSavedPreference || "null")
      const accountSaved = JSON.parse(this.element.dataset.aiDraftAccountPreference || "null")
      const source = this.element.dataset.aiDraftPreferenceSource
      const saved = source === "shared" ? effective :
        roomSaved && typeof roomSaved === "object" && !Array.isArray(roomSaved)
          ? roomSaved : accountSaved
      this.applyServerWritingPreference(saved)
    } catch (_) {
      // A malformed payload never authorizes AI or overwrites the draft.
    }
  }

  applyServerWritingPreference(saved) {
      if (!saved || Array.isArray(saved) || typeof saved !== "object") return false
      // Legacy translation snapshots were saved as a style. Read them as
      // the neutral writing fallback; never rewrite a row simply by opening UI.
      if (saved.writing_style === TRANSLATION_ID) saved = {...saved, writing_style: "polish_clarity", profile_id: null}
      if (saved.profile_id === "personal") saved = {...saved, profile_id: null}
      const styleAllowed = this.presetTargets.some(button => button.dataset.presetId === saved.writing_style)
      const profileAllowed = saved.profile_id === null ||
        this.profileTargets.some(button => button.dataset.profileId === saved.profile_id &&
          button.dataset.profileStyle === saved.writing_style)
      if (!styleAllowed || !profileAllowed ||
          !["auto", "ru", "en", "hy", "es"].includes(saved.language) ||
          !["neutral", "professional", "warm", "technical"].includes(saved.tone)) return
      this.selectedPresetId = saved.writing_style
      this.selectedProfileId = saved.profile_id
      this.selectedLanguage = saved.language
      this.selectedTone = saved.tone
      this.hasSavedPreset = true
      return true
  }

  // A confirmed shared snapshot is only a refresh hint. Read this actor's
  // effective preference from the server, never copy the owner's form values.
  async refreshInheritedSharedDefaults(revision) {
    if (!Number.isSafeInteger(revision) || revision <= this.sharedPreferenceRevision ||
        this.generating || this.preferenceConfirmedSerial !== this.preferenceSaveSerial) return
    const serial = this.preferenceSaveSerial
    const url = this.element.dataset.aiDraftEffectivePreferenceUrl
    if (!url) return
    this.sharedPreferenceRead?.abort()
    const request = new AbortController()
    this.sharedPreferenceRead = request
    try {
      const response = await fetch(url, { credentials: "same-origin", cache: "no-store",
        signal: request.signal, headers: { Accept: "application/json" } })
      if (!response.ok || response.redirected) return
      const data = await response.json()
      if (request.signal.aborted || !this.element.isConnected ||
          serial !== this.preferenceSaveSerial || this.generating ||
          data.source !== "shared" || data.configured !== false ||
          !Number.isSafeInteger(data.shared_revision) ||
          data.shared_revision < revision || data.shared_revision <= this.sharedPreferenceRevision ||
          this.element.dataset.aiDraftPreferenceSource === "room") return
      if (!this.applyServerWritingPreference(data.preference)) return
      this.sharedPreferenceRevision = data.shared_revision
      this.element.dataset.aiDraftEffectivePreference = JSON.stringify(data.preference)
      this.updateRoomPreferenceOrigin("shared")
      this.manuallySelectedPreset = false
      this.selectVisualState()
      this.renderRoomState()
      this.renderExperienceProfileState()
      this.updateButtons()
      this.element.dispatchEvent(new CustomEvent("ai-draft:preset-change", {bubbles: true}))
    } catch (_) {
      // Leave existing local choices intact if the server cannot confirm.
    }
  }

  saveRoomPreferences(syncServer = false) {
    try {
      if (!this.roomPreferenceKey) throw new Error("Invalid room scope")
      window.localStorage.setItem(this.roomPreferenceKey,
        JSON.stringify({ preset: this.selectedPresetId, spellcheck: this.spellcheckEnabled,
          profile: this.selectedProfileId, language: this.selectedLanguage, tone: this.selectedTone }))
      this.storageAvailable = true
    } catch (_) {
      this.storageAvailable = false
    }
    // Only explicit changes to writing choices contact the server. Native
    // browser spellcheck and inactive editor drafts remain device-local.
    if (syncServer) {
      if (this.selectedProfileId === null) this.rememberCustomWriting()
      this.queueServerRoomPreferences()
    }
    return this.storageAvailable
  }

  queueServerRoomPreferences() {
    const url = this.element.dataset.aiDraftRoomPreferenceUrl
    if (!url) return
    const serial = ++this.preferenceSaveSerial
    const snapshot = {
      profile_id: this.selectedProfileId, writing_style: this.selectedPresetId,
      language: this.selectedLanguage, tone: this.selectedTone
    }
    if (this.hasRoomSyncStatusTarget) {
      this.roomSyncStatusTarget.classList.add("sd-visually-hidden")
      this.roomSyncStatusTarget.textContent = this.roomPreferenceCopyValue.syncing
    }
    this.preferenceSaveQueue = this.preferenceSaveQueue.catch(() => {}).then(async () => {
      if (this.customSyncBlocked) throw new Error("HTTP 409")
      const csrf = document.querySelector("meta[name='csrf-token']")?.content
      if (!csrf) throw new Error("Missing CSRF protection")
      const response = await fetch(url, {
        method: "PATCH", credentials: "same-origin",
        headers: { "Accept": "application/json", "Content-Type": "application/json", "X-CSRF-Token": csrf },
        body: JSON.stringify({ preference: snapshot, custom_revision: this.customRevision })
      })
      if (response.status === 409) this.customSyncBlocked = true
      if (!response.ok || response.redirected) throw new Error("HTTP " + response.status)
      return response.json()
    }).then(data => {
      if (!this.acceptServerCustom(data.custom, serial === this.preferenceSaveSerial && this.element.isConnected)) {
        this.customSyncBlocked = true
        throw new Error("HTTP 409")
      }
      if (serial === this.preferenceSaveSerial && this.element.isConnected &&
          data.configured === true) {
        if (this.hasRoomSyncStatusTarget) {
          this.roomSyncStatusTarget.textContent = this.roomPreferenceCopyValue.synced
        }
        this.preferenceConfirmedSerial = serial
        this.updateRoomPreferenceOrigin("room")
        this.element.dataset.aiDraftSavedPreference = JSON.stringify(data.preference)
        this.element.dataset.aiDraftEffectivePreference = JSON.stringify(data.preference)
        this.element.dispatchEvent(new CustomEvent("ai-draft:preferences-saved", {bubbles: true}))
        return true
      }
      return false
    }).catch(error => {
      if (serial === this.preferenceSaveSerial && this.element.isConnected &&
          this.hasRoomSyncStatusTarget) {
        const status = /^HTTP [1-5][0-9]{2}$/.test(error?.message || "") ?
          " (" + error.message + ")" : ""
        this.roomSyncStatusTarget.classList.remove("sd-visually-hidden")
        this.roomSyncStatusTarget.textContent = this.customSyncBlocked ?
          this.roomPreferenceCopyValue.conflict : this.roomPreferenceCopyValue.localOnly + status
      }
      return false
    })
    return this.preferenceSaveQueue
  }

  // The AI Plan inspector delegates to this SAME owner of room writing
  // preferences, so local UI, defaults and server rows cannot diverge.
  async applyPlanPreferences(snapshot) {
    if (this.generating || this.consentUpdating ||
        !this.applyServerWritingPreference(snapshot)) return false
    this.manuallySelectedPreset = true
    this.renderExperienceProfileState()
    this.selectVisualState()
    this.renderRoomState()
    this.updateButtons()
    this.element.dispatchEvent(new CustomEvent("ai-draft:preset-change", {bubbles: true}))
    this.saveRoomPreferences(true)
    return (await this.preferenceSaveQueue) === true
  }

  updateRoomPreferenceOrigin(source) {
    this.element.dataset.aiDraftPreferenceSource = source
    if (this.hasResetRoomDefaultsTarget) this.resetRoomDefaultsTarget.disabled = source !== "room"
    if (this.hasPreferenceOriginTarget) {
      const label = this.preferenceOriginTarget.dataset
      this.preferenceOriginTarget.textContent = source === "room" ? label.room :
        source === "shared" ? label.shared :
        source === "account" ? label.account : label.system
    }
  }

  resetRoomWritingOverrides() {
    if (this.generating || !this.element.dataset.aiDraftRoomPreferenceUrl) return
    const url = this.element.dataset.aiDraftRoomPreferenceUrl
    const serial = ++this.preferenceSaveSerial
    this.resetRoomDefaultsTarget.disabled = true
    if (this.hasRoomSyncStatusTarget) {
      this.roomSyncStatusTarget.classList.add("sd-visually-hidden")
      this.roomSyncStatusTarget.textContent = this.roomPreferenceCopyValue.syncing
    }
    // Serialize after any pending preference PATCH, so no delayed write can
    // recreate the very room override that the user explicitly removed.
    this.preferenceSaveQueue = this.preferenceSaveQueue.catch(() => {}).then(async () => {
      if (this.customSyncBlocked) throw new Error("HTTP 409")
      const csrf = document.querySelector("meta[name='csrf-token']")?.content
      if (!csrf) throw new Error("Missing CSRF protection")
      const response = await fetch(url, {
        method: "DELETE", credentials: "same-origin",
        headers: { "Accept": "application/json", "Content-Type": "application/json", "X-CSRF-Token": csrf },
        body: JSON.stringify({custom_revision: this.customRevision})
      })
      if (response.status === 409) this.customSyncBlocked = true
      if (!response.ok || response.redirected) throw new Error("HTTP " + response.status)
      return response.json()
    }).then(data => {
      if (!this.acceptServerCustom(data.custom, serial === this.preferenceSaveSerial && this.element.isConnected)) {
        this.customSyncBlocked = true
        throw new Error("HTTP 409")
      }
      if (serial !== this.preferenceSaveSerial || !this.element.isConnected) return
      // The DELETE response resolves the latest inherited layer server-side.
      // Never substitute a stale account snapshot for shared room defaults.
      if (data?.configured !== false ||
          !["shared", "account", "system"].includes(data.source) ||
          !this.applyServerWritingPreference(data.preference)) {
        throw new Error("Invalid inherited writing defaults")
      }
      try {
        window.localStorage.setItem(this.roomPreferenceKey,
          JSON.stringify({ spellcheck: this.spellcheckEnabled }))
      } catch (_) { this.storageAvailable = false }
      this.element.dataset.aiDraftSavedPreference = "null"
      this.element.dataset.aiDraftEffectivePreference = JSON.stringify(data.preference)
      this.preferenceConfirmedSerial = serial
      this.sharedPreferenceRevision = data.shared_revision
      this.updateRoomPreferenceOrigin(data.source)
      this.manuallySelectedPreset = false
      this.selectVisualState()
      this.renderRoomState()
      this.renderExperienceProfileState()
      this.updateButtons()
      this.element.dispatchEvent(new CustomEvent("ai-draft:preset-change", {bubbles: true}))
      if (this.hasRoomSyncStatusTarget) {
        this.roomSyncStatusTarget.textContent = this.roomPreferenceCopyValue.synced
      }
    }).catch(error => {
      if (serial !== this.preferenceSaveSerial || !this.element.isConnected) return
      this.resetRoomDefaultsTarget.disabled = false
      if (this.hasRoomSyncStatusTarget) {
        this.roomSyncStatusTarget.classList.remove("sd-visually-hidden")
        this.roomSyncStatusTarget.textContent =
          this.customSyncBlocked ? this.roomPreferenceCopyValue.conflict :
            this.roomPreferenceCopyValue.localOnly + " (" + (error?.message || "error") + ")"
      }
    })
  }

  changeRoomLanguage(event) {
    const value = event.currentTarget.value
    if (!["auto", "ru", "en", "hy", "es"].includes(value)) return
    // Language is independent of a named profile's writing style and tone.
    // Only editing those two choices switches to Custom. A named profile's
    // language change must not overwrite the separately remembered Custom.
    this.selectedLanguage = value
    this.renderExperienceProfileState()
    this.saveRoomPreferences(true)
    this.selectVisualState()
    this.element.dispatchEvent(new CustomEvent("ai-draft:preset-change", {bubbles: true}))
  }

  changeRoomTone(event) {
    const value = event.currentTarget.value
    if (!["neutral", "professional", "warm", "technical"].includes(value)) return
    this.selectedTone = value
    // A custom tone supersedes the one-tap profile, not AI safety policy.
    this.selectedProfileId = null
    this.renderExperienceProfileState()
    this.saveRoomPreferences(true)
    this.selectVisualState()
    this.element.dispatchEvent(new CustomEvent("ai-draft:preset-change", {bubbles: true}))
  }

  renderExperienceProfileState() {
    if (!this.hasProfileSummaryTarget) return
    this.profileTargets.forEach(item => {
      item.setAttribute("aria-pressed", String(item.dataset.profileId === (this.selectedProfileId || "custom")))
    })
    const active = this.profileTargets.find(item =>
      item.dataset.profileId === (this.selectedProfileId || "custom"))
    const name = active?.textContent?.trim()
    if (this.hasProfileCurrentTarget) this.profileCurrentTarget.textContent = name || this.profileCurrentTarget.dataset.custom || this.aiText("experience_profile_custom")
    this.profileSummaryTarget.textContent = name
      ? this.aiText("experience_profile_active", {name})
      : this.aiText("experience_profile_custom")
    if (this.hasRoomSummaryProfileTarget) {
      this.roomSummaryProfileTarget.textContent = name || this.aiText("experience_profile_custom")
    }
  }

  chooseExperienceProfile(event) {
    if (this.generating) return
    const button = event.currentTarget
    const profile = button.dataset.profileId
    const style = button.dataset.profileStyle
    if (!this.profileTargets.includes(button) || !profile) return
    if (profile !== "custom" && !this.presetTargets.some(item => item.dataset.presetId === style)) return
    if (!this.customWriting && this.selectedProfileId === null) this.rememberCustomWriting()
    if (profile === "custom") {
      const custom = this.customWriting || {style: this.selectedPresetId, language: this.selectedLanguage, tone: this.selectedTone}
      this.selectedProfileId = null
      this.selectedPresetId = custom.style
      this.selectedLanguage = custom.language
      this.selectedTone = custom.tone
    } else {
      this.selectedProfileId = profile
      this.selectedPresetId = style
      this.selectedTone = button.dataset.profileTone || "neutral"
    }
    this.element.dispatchEvent(new CustomEvent("ai-draft:preset-change", {bubbles:true}))
    this.hasSavedPreset = true
    this.manuallySelectedPreset = true
    this.selectVisualState()
    this.renderRoomState()
    this.renderExperienceProfileState()
    this.updateButtons()
    this.roomFeedbackTarget.textContent = this.saveRoomPreferences(true)
      ? this.aiText("experience_profile_saved")
      : this.aiText("experience_profile_not_saved")
  }

  renderRoomState() {
    const label = this.presetTargets.find(button => button.dataset.presetId === this.selectedPresetId)?.querySelector(".sd-ai-preset-name")?.textContent.trim() || "Polish / Clarity"
    this.presetBadgeTarget.textContent = label
    this.presetBadgeTarget.title = this.aiText("saved_style", { label }) +
      (this.hasGenerateButtonTarget ? this.aiText("style_hint") : "")
    this.spellToggleTarget.setAttribute("aria-checked", String(this.spellcheckEnabled))
    this.spellToggleTarget.setAttribute("aria-label", this.aiText(this.spellcheckEnabled ? "spell_toggle_off" : "spell_toggle_on"))
    this.spellStateTarget.textContent = this.aiText(this.spellcheckEnabled ? "on" : "off")
    this.spellIndicatorLabelTarget.textContent = this.aiText(this.spellcheckEnabled ? "spell_on" : "spell_off")
    this.spellIndicatorTarget.dataset.enabled = String(this.spellcheckEnabled)
    this.element.dataset.aiSpellcheckEnabled = String(this.spellcheckEnabled)
    this.spellIndicatorTarget.setAttribute("aria-label", this.aiText("aria_spellcheck", {state: this.aiText(this.spellcheckEnabled ? "on" : "off")}))
    this.aiIndicatorTarget.setAttribute("aria-label", this.hasGenerateButtonTarget
      ? this.aiText("aria_manual_available") : this.aiText("aria_ai_off"))
    this.autoIndicatorTarget.setAttribute("aria-label", this.aiText("aria_auto_off"))
    this.bodyTarget.spellcheck = this.spellcheckEnabled
    this.editorTarget.spellcheck = this.spellcheckEnabled
  }

  detectBrowser() {
    const ua = navigator.userAgent || ""
    if (/Edg\//.test(ua)) return "Edge · this device"
    if (/OPR\//.test(ua)) return "Opera · this device"
    if (/Firefox\//.test(ua)) return "Firefox · this device"
    if (/Chrome\//.test(ua)) return "Chrome · this device"
    if (/Safari\//.test(ua)) return "Safari · this device"
    return "This browser · this device"
  }

  // Composer actions are direct entrypoints; no nested duplicate inspector.
  openComposerEditor(event) {
    event.preventDefault()
    this.lastSheetTrigger = event.currentTarget
    event.currentTarget.closest("details")?.removeAttribute("open")
    this.showEditor()
  }

  openComposerRoom(event) {
    event.preventDefault()
    this.lastSheetTrigger = event.currentTarget
    event.currentTarget.closest("details")?.removeAttribute("open")
    this.showSettings()
  }

  // Transfer the native modal top layer without calling finishClose():
  // finishClose intentionally discards an editing session, which is unsafe
  // when the user only wants to inspect room context.
  openContextStudio(event, {knowledge = false} = {}) {
    event?.preventDefault()
    const active = this.activeSheet
    if (active?.open) active.close()
    this.panelTarget.hidden = true
    this.settingsPanelTarget.hidden = true
    this.backdropTarget.hidden = true
    this.toggleTarget.setAttribute("aria-expanded", "false")
    document.body.classList.remove("sd-ai-sheet-open")
    const studio = this.application.getControllerForElementAndIdentifier(
      this.element, "ai-context-studio")
    studio?.open(undefined, {scope: event?.currentTarget?.dataset.contextScope, knowledge})
  }

  // Navigate between the canonical modal workspace and the read-only Plan
  // without finishClose(), which would discard a user's in-progress draft.
  openPlanFromSettings(event) {
    event?.preventDefault()
    const active = this.activeSheet
    if (active?.open) active.close()
    this.panelTarget.hidden = true
    this.settingsPanelTarget.hidden = true
    this.backdropTarget.hidden = true
    this.toggleTarget.setAttribute("aria-expanded", "false")
    document.body.classList.remove("sd-ai-sheet-open")
    const plan = this.application.getControllerForElementAndIdentifier(
      this.element, "ai-answer-entry")
    if (plan && !plan.planOpen) plan.inspectPlan()
  }

  // One canonical Room preference controller; the Instructions entrypoint
  // narrows the same sheet to its existing versioned editor (no cloned form).
  openInstructions(event) {
    event?.preventDefault()
    this.lastSheetTrigger = event?.currentTarget || null
    this.showSettings()
    this.settingsPanelTarget.dataset.view = "instructions"
    const title = this.settingsPanelTarget.querySelector("#ai-room-settings-title")
    if (title) title.textContent = event?.currentTarget?.dataset.instructionsLabel || title.textContent
    const heading = this.settingsPanelTarget.querySelector("[data-sheet-heading]")
    if (heading) heading.textContent = event?.currentTarget?.dataset.instructionsLabel || heading.textContent
    const fold = this.settingsPanelTarget.querySelector(".sd-room-ai-instructions__fold")
    if (fold) {
      fold.open = true
      fold.querySelector("summary")?.focus({preventScroll: true})
    }
  }

  hideOverlappingPlan() {
    this.application.getControllerForElementAndIdentifier(
      this.element, "ai-answer-entry")?.hidePlan()
  }

  showSettings() {
    this.hideOverlappingPlan()
    this.settingsPanelTarget.dataset.view = "room"
    const title = this.settingsPanelTarget.querySelector("#ai-room-settings-title")
    if (title) {
      this.originalRoomSettingsTitle ||= title.textContent
      title.textContent = this.originalRoomSettingsTitle
    }
    const heading = this.settingsPanelTarget.querySelector("[data-sheet-heading]")
    if (heading) heading.textContent = this.originalRoomSettingsTitle || heading.textContent
    this.panelTarget.hidden = true
    this.settingsPanelTarget.hidden = false
    this.syncSheet()
    this.toggleTarget.setAttribute("aria-expanded", "true")
    this.roomFeedbackTarget.textContent = ""
    if (this.hasSmartReplyToggleTarget) this.loadSmartReplyStatus()
    this.settingsPanelTarget.querySelector("button[data-preset-id]")?.focus()
  }

  showEditor() {
    this.hideOverlappingPlan()
    this.settingsPanelTarget.hidden = true
    this.panelTarget.hidden = false
    this.syncSheet()
    this.toggleTarget.setAttribute("aria-expanded", "true")
    if (this.sourceText === null) this.refresh()
    else this.updateButtons()
    if (this.hasSmartReplyToggleTarget) this.loadSmartReplyStatus()
    this.resizeEditor()
    this.editorTarget.focus()
  }

  closeSettings(event) { this.close(event) }

  async loadSmartReplyStatus() {
    const url = this.element.dataset.aiDraftContextStatusUrl
    if (!url || !this.hasSmartReplyToggleTarget || this.consentUpdating) return
    const version = ++this.consentReadVersion
    try {
      const response = await fetch(url, {
        credentials: "same-origin", cache: "no-store",
        headers: { Accept: "application/json" }
      })
      if (!response.ok) throw new Error("Context not available")
      const data = await response.json()
      if (version !== this.consentReadVersion || this.consentUpdating) return
      this.applySmartReplyStatus(data, {origin: "consent-status"})
      if (this.contextReady) this.restoreSavedBrief()
    } catch (_) {
      if (version !== this.consentReadVersion || this.consentUpdating) return
      this.contextReady = false
      this.element.dataset.aiRoomContextReady = "false"
      this.contextBlockReason = null
      this.contextStatusError = true
      this.smartReplyToggleTarget.disabled = true
      this.smartReplyStatusTarget.textContent = this.aiText("consent_error")
      this.renderConsentRoster({ participants: [], available: false, ready: false, reason: "status_error" })
      this.updateButtons()
      this.renderPreview()
    }
  }

  applySmartReplyStatus(data, {origin} = {}) {
    this.lastConsentStatus = data
    const previouslyReady = this.contextReady
    this.contextStatusError = false
    this.contextBlockReason = data.reason || null
    this.contextGranted = data.enabled === true
    // Consent is shared by context tools; legacy reply-engine availability alone
    // must not mark a consented AI Answer room as blocked.
    this.contextReady = data.ready === true &&
      (data.available === true || data.answer_available === true)
    this.element.dataset.aiRoomContextReady = String(this.contextReady)
    if (!this.contextReady) {
      this.forgetSavedBrief()
      if (this.restoredBriefVisible) {
        this.restoredBriefVisible = false
        this.editorTarget.value = ""
        this.sourceText = null
        this.clearComparison()
        this.resultTarget.hidden = true
        this.setStatus(this.aiText("consent_changed_clear"))
      }
    }
    this.renderConsentRoster(data)
    if (this.hasSmartReplyToggleTarget) {
      // Consent is a member-owned permission, not a provider feature flag.
      // A disabled legacy reply engine must not block AI Answer opt-in.
      this.smartReplyToggleTarget.disabled = data.consent_available !== true
      this.smartReplyToggleTarget.setAttribute("aria-checked", String(this.contextGranted))
      this.smartReplyStateTarget.textContent = this.aiText(this.contextGranted ? "on" : "off")
      const granted = Number(data.granted) || 0
      const members = Number(data.members) || 0
      const consentReady = data.ready === true &&
        (data.available === true || data.answer_available === true)
      this.smartReplyStatusTarget.textContent =
        data.reason === "not_enough_members"
          ? this.aiText("consent_need_two")
          : data.reason === "too_many_members"
            ? this.aiText("consent_too_many")
            : data.consent_available !== true ||
                (data.available !== true && data.answer_available !== true)
              ? this.aiText("consent_unavailable")
              : consentReady
                ? this.aiText("consent_ready")
                : this.contextGranted
                  ? this.aiText("consent_wait", { granted, members })
                  : this.aiText("consent_off")
    }
    this.updateButtons()
    const signature = JSON.stringify([this.contextReady, this.contextGranted,
      data.members, data.granted, data.participants?.map(member => [member.id, member.enabled])])
    if (signature !== this.lastEmittedConsentSignature) {
      this.lastEmittedConsentSignature = signature
      this.element.dispatchEvent(new CustomEvent("ai-room-context:updated", {
        bubbles: true, detail: {ready: this.contextReady, granted: this.contextGranted,
          ...(origin ? {origin} : {})}
      }))
    }
    if (previouslyReady !== this.contextReady) {
      this.clearSourceReview()
      this.renderPreview()
    }
  }

  renderConsentRoster(data) {
    if (!this.hasConsentCountTarget || !this.hasConsentMembersTarget ||
        !this.hasConsentCompactTarget || !this.hasConsentSummaryTarget) return

    const raw = Array.isArray(data.participants) ? data.participants : []
    const members = raw.filter(member =>
      member && Number.isSafeInteger(member.id) && member.id > 0 &&
      typeof member.name === "string" && typeof member.enabled === "boolean"
    )
    const count = Number(data.members) || members.length
    const granted = Number(data.granted) || 0
    const ready = data.ready === true &&
      (data.available === true || data.answer_available === true)
    this.consentCountTarget.textContent = data.reason === "not_enough_members"
      ? this.aiText("count_two")
      : data.reason === "too_many_members"
        ? this.aiText("count_many")
        : data.reason === "status_error" || data.consent_available !== true ||
            (data.available !== true && data.answer_available !== true)
          ? this.aiText("count_unavailable")
          : this.aiText(ready ? "count_ready" : "count_wait", { granted, count })
    this.consentSummaryTarget.dataset.ready = String(ready)

    // Use only textContent; other members' profile labels are not trusted HTML.
    const signature = JSON.stringify(members.map(member =>
      [member.id, member.name, member.enabled, member.avatar_url || null]))
    if (signature === this.consentSignature) return
    this.consentSignature = signature
    const roster = document.createDocumentFragment()
    const compact = document.createDocumentFragment()
    const viewer = Number(this.element.dataset.aiDraftUserId)
    members.forEach(member => {
      const description = member.name + (member.id === viewer ? this.aiText("you") : "")
      const item = document.createElement("li")
      item.className = "sd-ai-member"
      const name = document.createElement("span")
      name.className = "sd-ai-member-name"
      name.textContent = description
      const avatar = document.createElement("span")
      avatar.className = "sd-ai-member-avatar"
      avatar.setAttribute("aria-hidden", "true")
      let imageUrl = null
      if (typeof member.avatar_url === "string" && member.avatar_url) {
        try {
          const parsed = new URL(member.avatar_url, window.location.href)
          if (parsed.origin === window.location.origin) imageUrl = parsed.href
        } catch (_) { /* Use fallback initials. */ }
      }
      if (imageUrl) {
        const photo = document.createElement("img")
        photo.src = imageUrl
        photo.alt = ""
        photo.loading = "lazy"
        avatar.append(photo)
      } else {
        avatar.textContent = Array.from(member.name.trim())[0]?.toUpperCase() || "?"
      }
      const state = document.createElement("span")
      state.className = member.enabled ? "sd-ai-member-state is-on" : "sd-ai-member-state is-off"
      state.textContent = (member.enabled ? "✓ " : "– ") + this.aiText(member.enabled ? "on" : "off")
      item.append(avatar, name, state)
      roster.append(item)

      const chip = document.createElement("span")
      chip.className = member.enabled ? "sd-ai-member-chip is-on" : "sd-ai-member-chip is-off"
      chip.setAttribute("role", "listitem")
      chip.setAttribute("aria-label", description + ": " + this.aiText("room_label") + " " +
        this.aiText(member.enabled ? "on" : "off"))
      chip.title = description + ": " + this.aiText("room_label") + " " + this.aiText(member.enabled ? "on" : "off")
      const glyph = document.createElement("span")
      glyph.className = "sd-ai-consent-dot"
      glyph.textContent = member.enabled ? "✓" : "–"
      glyph.setAttribute("aria-hidden", "true")
      chip.append(avatar.cloneNode(true), glyph, document.createTextNode(description))
      compact.append(chip)
    })
    if (members.length === 0) {
      const item = document.createElement("li")
      item.textContent = this.aiText("member_unavailable")
      roster.append(item)
    }
    this.consentMembersTarget.replaceChildren(roster)
    this.consentCompactTarget.replaceChildren(compact)
  }

  async toggleSmartReplies() {
    if (!this.hasSmartReplyToggleTarget || this.smartReplyToggleTarget.disabled) return
    const url = this.element.dataset.aiDraftContextConsentUrl
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content
    if (!url || !csrf) return
    this.smartReplyToggleTarget.disabled = true
    this.consentUpdating = true
    this.consentReadVersion += 1
    try {
      const response = await fetch(url, {
        method: "PATCH", credentials: "same-origin",
        headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": csrf },
        body: JSON.stringify({ consent: { enabled: this.contextGranted ? "0" : "1" } })
      })
      if (!response.ok) throw new Error("Consent update rejected")
      const responseData = await response.json()
      this.consentUpdating = false
      this.applySmartReplyStatus(responseData)
    } catch (_) {
      this.consentUpdating = false
      this.smartReplyStatusTarget.textContent = this.aiText("consent_save_error")
      this.smartReplyToggleTarget.disabled = true
      await this.loadSmartReplyStatus()
    }
  }

  toggleSpellcheck() {
    this.spellcheckEnabled = !this.spellcheckEnabled
    this.renderRoomState()
    const saved = this.saveRoomPreferences()
    this.roomFeedbackTarget.textContent = saved
      ? "Spelling hints " + (this.spellcheckEnabled ? "on" : "off") + " for this room. AI correction remains off."
      : "Spelling hints changed for now, but your browser blocked saving preferences."
  }

  autoUnavailable() {
    this.roomFeedbackTarget.textContent =
      this.aiText("auto_off")
  }

  toggle() {
    if (!this.panelTarget.hidden || !this.settingsPanelTarget.hidden) return this.close()
    this.showEditor()
  }

  choosePreset(event) {
    const selected = event.currentTarget.dataset.presetId
    if (!this.presetTargets.some(button => button.dataset.presetId === selected)) return
    this.selectedPresetId = selected
    this.element.dispatchEvent(new CustomEvent("ai-draft:preset-change", {bubbles:true}))
    // A manual style change supersedes the reusable profile for this room.
    this.selectedProfileId = null
    this.manuallySelectedPreset = true
    this.renderExperienceProfileState()
    this.selectVisualState()
    this.renderRoomState()
    this.updateButtons()
    const saved = this.saveRoomPreferences(true)
    if (!this.settingsPanelTarget.hidden) {
      this.roomFeedbackTarget.textContent = saved
        ? this.aiText("saved_preset")
        : "Preset changed for now, but your browser blocked saving preferences."
    }
    if (!this.panelTarget.hidden) this.setStatus("")
  }

  selectVisualState() {
    if (this.hasLanguageSelectTarget) {
      this.languageSelectTarget.value = this.selectedLanguage
      this.languageSelectTarget.dispatchEvent(new Event("ui-select:sync"))
    }
    if (this.hasToneSelectTarget) {
      this.toneSelectTarget.value = this.selectedTone
      this.toneSelectTarget.dispatchEvent(new Event("ui-select:sync"))
    }
    this.presetTargets.forEach(button => {
      button.setAttribute("aria-pressed", String(button.dataset.presetId === this.selectedPresetId))
    })
    const active = this.presetTargets.find(button => button.dataset.presetId === this.selectedPresetId)
    const label = active?.querySelector(".sd-ai-preset-name")?.textContent.trim() || "Polish / Clarity"
    if (this.hasStyleLabelTarget) this.styleLabelTarget.textContent = label
    if (this.hasRoomStyleLabelTarget) this.roomStyleLabelTarget.textContent = label
    if (this.hasRoomSummaryStyleTarget) this.roomSummaryStyleTarget.textContent = label
    if (this.hasRoomSummaryLanguageTarget && this.hasLanguageSelectTarget) {
      const language = [...this.languageSelectTarget.options].find(
        option => option.value === this.selectedLanguage)
      this.roomSummaryLanguageTarget.textContent = language?.textContent?.trim() || this.selectedLanguage
      prependLanguageFlag(this.roomSummaryLanguageTarget, this.selectedLanguage)
    }
    if (this.hasGenerateLabelTarget && !this.generating) {
      this.renderManualOptions()
    }
  }

  changeTargetLocale() {
    // No stored locale; translation target is an explicit per-draft choice.
    this.updateButtons()
    this.setStatus("")
  }

  valid(text) {
    if (typeof text !== "string" || !text.trim() || CONTROL.test(text)) return false
    return Array.from(text).length <= MAX_CHARS && new TextEncoder().encode(text).length <= MAX_BYTES
  }

  draftChanged() {
    if (this.internalUpdate || this.panelTarget.hidden) return
    this.clearSourceReview()
    this.syncUndo()
    if (!this.editorTouched) {
      this.refresh()
    } else {
      this.updateButtons()
      this.setStatus(this.bodyTarget.value !== this.sourceText
        ? this.aiText("draft_changed_notice")
        : this.aiText("draft_manual_notice"))
    }
  }

  refresh() {
    if (this.panelTarget.hidden) return
    this.clearManualOverrides()
    this.clearEvidenceReview()
    this.clearSourceReview()
    const source = this.bodyTarget.value
    this.sourceText = source
    this.editorTouched = false
    this.clearComparison()
    if (!this.valid(source)) {
      this.editorTarget.value = ""
      this.resultTarget.hidden = true
      this.counterTarget.textContent = ""
      this.setStatus(!source.trim()
        ? ""
        : this.aiText("draft_limit"))
      this.updateButtons()
      return
    }
    this.editorTarget.value = source
    this.resultTarget.hidden = false
    this.resizeEditor()
    this.describeWorkingCopy()
    this.updateButtons()
  }

  editWorking() {
    ++this.manualEpoch
    this.invalidateManualPreview()
    if (this.previewKind === "client_brief" && this.contextReady && this.briefRecoveryKey) {
      const stored = readBrief(window.sessionStorage, this.briefRecoveryKey)
      if (stored) {
        if (!this.editorTarget.value.trim()) this.forgetSavedBrief()
        else storeBrief(window.sessionStorage, this.briefRecoveryKey,
          { kind: "client_brief", text: this.editorTarget.value,
            sourceIds: stored.sourceIds, cost: stored.cost }, stored.at)
      }
    }
    this.clearSourceReview()
    this.clearEvidenceReview()
    this.editorTouched = true
    this.resizeEditor()
    this.describeWorkingCopy()
    this.updateButtons()
    this.renderPreview()
  }

  resizeEditor() {
    const node = this.editorTarget
    node.style.height = "auto"
    node.style.height = Math.min(node.scrollHeight, 236) + "px"
  }

  clearComparison() {
    this.clearPreview()
    if (this.hasComparisonTarget) this.comparisonTarget.hidden = true
    if (this.hasOriginalTextTarget) this.originalTextTarget.textContent = ""
    if (this.hasEditorLabelTarget) this.editorLabelTarget.textContent = "Draft"
    if (this.hasContextSourcesTarget) {
      this.contextSourcesTarget.textContent = ""
      this.contextSourcesTarget.hidden = true
    }
  }

  describeWorkingCopy() {
    const proposed = this.editorTarget.value
    const chars = Array.from(proposed).length
    this.counterTarget.textContent = chars + " / 5000"
    if (!this.valid(proposed)) {
      this.setStatus(this.aiText("copy_limit"))
      return
    }
    if (this.bodyTarget.value !== this.sourceText) {
      this.setStatus(this.aiText("draft_changed_reload"))
      return
    }
    const flags = []
    if (EMAIL.test(proposed)) flags.push("possible email")
    if (POSSIBLE_TOKEN.test(proposed)) flags.push("possible secret")
    this.setStatus(flags.length
      ? "Review before processing: " + flags.join(", ") + "."
      : "")
  }

  updateButtons() {
    const review = this.legacyReviewSnapshot
    if (review && (!this.contextReady || this.panelTarget.hidden ||
        this.element.dataset.personalAiEnabled !== "true" ||
        review.key !== this.legacyReviewKey(review.kind) || Date.now() >= review.expiresAt)) {
      this.clearLegacyReview()
    }
    if (!this.generating) {
      const armed = this.legacyReviewSnapshot
      if (this.hasReplyLabelTarget) this.replyLabelTarget.textContent = this.aiText(
        armed && armed.kind === null ? "context_confirm_spend" : "context_suggest_label")
      if (this.hasTaskLabelTarget) this.taskLabelTarget.textContent = this.aiText(
        armed && armed.kind !== null ? "context_confirm_spend" : "context_generate_label")
    }
    this.renderManualOptions()
    const validCopy = this.valid(this.editorTarget.value)
    if (this.hasPreviewDraftButtonTarget) {
      this.previewDraftButtonTarget.disabled = this.panelTarget.hidden || !validCopy
    }
    this.applyTarget.disabled = this.panelTarget.hidden || !validCopy ||
      this.sourceText === null || this.bodyTarget.value !== this.sourceText ||
      this.editorTarget.value === this.bodyTarget.value
    this.syncUndo()
    this.syncPreviewActions()
    this.undoTarget.hidden = !this.undoRecord
    this.undoTarget.disabled = !this.undoRecord ||
      this.bodyTarget.value !== this.undoRecord.after
    if (this.hasGenerateButtonTarget) {
      // A reviewed contextual suggestion can be refined with another,
      // separately authorized own-draft Grok request before Apply.
      this.generateButtonTarget.hidden = false
      this.generateButtonTarget.disabled = this.element.dataset.personalAiEnabled !== "true" || this.generating || this.panelTarget.hidden ||
        !validCopy || this.sourceText === null || this.bodyTarget.value !== this.sourceText
    }
    if (this.hasTranslateButtonTarget && this.hasTargetLocaleTarget) {
      const unavailable = !this.hasGenerateButtonTarget || this.element.dataset.personalAiEnabled !== "true" ||
        this.generating || this.panelTarget.hidden || !validCopy ||
        this.sourceText === null || this.bodyTarget.value !== this.sourceText
      this.targetLocaleTarget.disabled = !this.hasGenerateButtonTarget || this.generating
      this.translateButtonTarget.disabled = unavailable || !SUPPORTED_LANGUAGES.includes(this.targetLocaleTarget.value)
    }
    const contextCopySafe = this.sourceText !== null &&
      this.bodyTarget.value === this.sourceText &&
      (this.hasComparisonTarget ? this.comparisonTarget.hidden : true)
    const contextualCandidate = this.contextReady && !this.panelTarget.hidden &&
      contextCopySafe && !this.reviewingSources
    if (this.hasSourceReviewButtonTarget) {
      this.sourceReviewButtonTarget.disabled =
        this.generating || this.reviewingSources || !this.contextReady ||
        this.panelTarget.hidden || !contextCopySafe
      this.sourceReviewListTarget.querySelectorAll("input[type=checkbox]").forEach(input => {
        input.disabled = this.generating || !this.contextReady || this.panelTarget.hidden
      })
    }
    const roomInstructionsReady = !this.hasRoomInstructionToggleTarget ||
      !this.roomInstructionToggleTarget.checked ||
      Boolean(this.sourceSelectionToken && this.roomInstructionReview)
    const selectedSourcesValid = !this.sourceSelectionToken ||
      (this.sourceSelectionIds.length > 0 &&
        this.sourceReviewRows.some(row => this.sourceSelectionIds.includes(row.id) &&
          row.speaker !== "you"))
    // Expose controls in their disabled state; the server always rechecks consent.
    if (this.hasReplyButtonTarget) {
      this.replyButtonTarget.disabled = this.element.dataset.personalAiEnabled !== "true" || this.generating || !contextualCandidate ||
        !selectedSourcesValid || !roomInstructionsReady
    }
    if (this.hasTaskControlsTarget) {
      const briefNeedsConsent = this.taskSelectTarget.value === "client_brief" &&
        (!this.hasBriefSpendConsentTarget || !this.briefSpendConsentTarget.checked)
      this.taskButtonTarget.disabled = this.element.dataset.personalAiEnabled !== "true" || this.generating || !contextualCandidate ||
        !this.taskSelectTarget.value || !selectedSourcesValid ||
        !roomInstructionsReady || briefNeedsConsent
    }
    if (this.hasContextAvailabilityTarget) {
      this.contextAvailabilityTarget.textContent = this.contextStatusError
        ? this.aiText("context_permission_error")
        : this.contextBlockReason === "not_enough_members"
          ? this.aiText("context_needs_members")
          : this.contextBlockReason === "too_many_members"
            ? this.aiText("context_too_many")
            : !this.contextGranted
          ? this.aiText("context_switch_off")
          : !this.contextReady
            ? this.aiText("context_wait_all")
            : !contextCopySafe
              ? this.aiText("context_finish_previous")
              : ""
    }
    if (this.hasQuickUndoTarget) {
      // Quick Undo is available whenever a reviewed edit was applied and
      // the overlay is closed. This also covers manually edited drafts.
      this.quickUndoTarget.hidden = !(this.undoRecord && this.panelTarget.hidden &&
        this.bodyTarget.value === this.undoRecord.after)
    }
  }

  syncUndo() {
    if (this.undoRecord && this.bodyTarget.value !== this.undoRecord.after) {
      // A later human edit wins. Never overwrite it with an obsolete undo.
      this.undoRecord = null
    }
  }

  // Request-local controls live only inside this working-copy session.
  // They never call saveRoomPreferences or modify the Custom slot.
  manualEffectiveOptions() {
    return {
      preset: this.hasManualPresetTarget && this.manualPresetTarget.value || this.selectedPresetId,
      language: this.hasManualLanguageTarget && this.manualLanguageTarget.value || this.selectedLanguage,
      tone: this.hasManualToneTarget && this.manualToneTarget.value || this.selectedTone
    }
  }

  manualPreferenceKey() {
    return JSON.stringify([this.selectedPresetId, this.selectedLanguage, this.selectedTone,
      this.manualEffectiveOptions()])
  }

  manualPreviewKey(translation = false) {
    return JSON.stringify([this.bodyTarget.value, this.editorTarget.value,
      this.sourceText, translation ? ["translation", this.targetLocaleTarget.value] :
        ["manual", this.manualPreferenceKey()], this.element.dataset.personalAiEnabled])
  }

  ownDraftPreviewTargets(translation) {
    const prefix = translation ? "translationPreview" : "manualPreview"
    return {
      panel: this[`${prefix}Target`],
      status: this[`${prefix}StatusTarget`],
      draft: this[`${prefix}DraftTarget`],
      facts: this[`${prefix}FactsTarget`],
      rules: this[`${prefix}RulesTarget`]
    }
  }

  invalidateManualPreview() {
    ++this.manualPreviewEpoch
    this.manualPreviewSnapshot = null
    for (const translation of [false, true]) {
      if (translation ? !this.hasTranslationPreviewTarget : !this.hasManualPreviewTarget) continue
      const view = this.ownDraftPreviewTargets(translation)
      this.cancelPreviewEntrance(view.panel)
      view.panel.hidden = true
      view.status.textContent = ""
      view.draft.textContent = ""
      view.facts.textContent = ""
      view.rules.replaceChildren()
    }
  }

  manualRequestOptions() {
    const options = this.manualEffectiveOptions()
    return {preset_id: options.preset, writing_language: options.language, writing_tone: options.tone}
  }

  canPreviewManual(translation = false) {
    const available = translation ?
      this.hasTranslationPreviewButtonTarget && this.hasTargetLocaleTarget &&
        this.hasGenerateButtonTarget && SUPPORTED_LANGUAGES.includes(this.targetLocaleTarget.value) :
      this.hasManualPreviewButtonTarget
    return available &&
      this.element.dataset.personalAiEnabled === "true" && !this.generating &&
      !this.panelTarget.hidden && this.sourceText !== null &&
      this.bodyTarget.value === this.sourceText && this.valid(this.editorTarget.value)
  }

  inspectManualRequest() { return this.inspectOwnDraftRequest(false) }

  inspectTranslationRequest() { return this.inspectOwnDraftRequest(true) }

  async inspectOwnDraftRequest(translation) {
    if (!this.canPreviewManual(translation)) return
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content
    const url = this.element.dataset.aiDraftWorkingPreviewUrl
    if (!csrf || !url) return
    this.invalidateManualPreview()
    const epoch = this.manualPreviewEpoch
    const key = this.manualPreviewKey(translation)
    const startedAt = Date.now()
    this.manualPreviewSnapshot = {key, translation, pending: true}
    const draft = this.editorTarget.value
    const options = translation ?
      {preset_id: TRANSLATION_ID, target_locale: this.targetLocaleTarget.value} :
      this.manualRequestOptions()
    const view = this.ownDraftPreviewTargets(translation)
    // Stimulus value attributes include the -value suffix in dataset.
    const copy = JSON.parse(this.element.dataset.quickBeautifyCopyValue || "{}")
    view.status.textContent = copy.manualPreviewChecking
    try {
      const response = await fetch(url, {
        method: "POST", credentials: "same-origin", cache: "no-store",
        headers: {"Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": csrf},
        body: JSON.stringify({preview: {mode: "beautify", working_copy: true, draft_text: draft, ...options}})
      })
      const data = await response.json()
      if (epoch !== this.manualPreviewEpoch || !this.element.isConnected ||
          !this.canPreviewManual(translation) || key !== this.manualPreviewKey(translation)) return
      const plan = data.effective_plan
      const actual = plan?.one_shot_options
      if (!response.ok || data.mode !== "beautify" || plan?.schema_version !== 1 ||
          data.provider_called !== false || data.budget_reserved !== false ||
          data.message_sent !== false || data.automatic_send_active !== false ||
          plan.context?.policy !== "own_draft_only" || plan.context.included !== 0 ||
          !Array.isArray(data.source_ids) || data.source_ids.length ||
          !Array.isArray(data.sources) || data.sources.length ||
          typeof data.draft_preview !== "string" ||
          !Object.entries(options).every(([field, value]) => actual?.[field] === value) ||
          (translation && (actual.writing_language !== null || actual.writing_tone !== null)) ||
          !plan.provider_request?.request_metadata) throw new Error("invalid preview")
      const review = readPreparedSpendReview(data)
      const provider = plan.provider_request
      view.draft.textContent = data.draft_preview
      const labels = translation ?
        [this.targetLocaleTarget.selectedOptions[0]?.textContent.trim() || options.target_locale] :
        [options.writing_language, options.writing_tone]
      view.facts.textContent = [
        provider.model, options.preset_id, ...labels, provider.request_metadata.reasoning_effort
      ].join(" · ")
      renderPromptTree(view.rules, provider.request_metadata, copy)
      view.panel.hidden = false
      view.status.textContent = copy.manualPreviewReady
      this.manualPreviewSnapshot = {key, translation, review, expiresAt: startedAt + 540000}
      this.animatePreviewEntrance(view.panel)
    } catch (_) {
      if (epoch !== this.manualPreviewEpoch || !this.element.isConnected ||
          !this.canPreviewManual(translation) || key !== this.manualPreviewKey(translation)) return
      this.manualPreviewSnapshot = null
      view.status.textContent = copy.manualPreviewFailed
    }
  }

  renderManualOptions() {
    const snapshot = this.manualPreviewSnapshot
    if (snapshot !== null &&
        (!this.canPreviewManual(snapshot.translation) || snapshot.key !== this.manualPreviewKey(snapshot.translation))) {
      this.invalidateManualPreview()
    }
    if (this.hasManualPreviewButtonTarget) this.manualPreviewButtonTarget.disabled = !this.canPreviewManual()
    if (this.hasTranslationPreviewButtonTarget) this.translationPreviewButtonTarget.disabled = !this.canPreviewManual(true)
    const options = this.manualEffectiveOptions()
    if (this.hasGenerateLabelTarget && !this.generating) {
      this.generateLabelTarget.textContent =
        this.aiText({polish_clarity:"gen_polish",professional_client_reply:"gen_client",friendly:"gen_friendly",concise:"gen_concise",technical_summary:"gen_summary"}[options.preset] || "gen_polish")
    }
    if (!this.hasManualOptionsTarget) return
    const enabled = this.element.dataset.personalAiEnabled === "true" && !this.generating
    for (const input of [this.manualPresetTarget, this.manualLanguageTarget, this.manualToneTarget]) {
      input.disabled = !enabled
    }
    if (this.hasManualResetTarget) this.manualResetTarget.disabled = !enabled
    const saved = {preset: this.selectedPresetId, language: this.selectedLanguage, tone: this.selectedTone}
    const selects = {preset: this.manualPresetTarget, language: this.manualLanguageTarget, tone: this.manualToneTarget}
    for (const [key, input] of Object.entries(selects)) {
      const option = [...input.options].find(item => item.value === saved[key])
      // Display the inherited value inside the trigger without changing the
      // empty native value (which continues to mean no request-local override).
      const label = option?.textContent.trim() || saved[key] || ""
      const inheritedValue = saved[key] || ""
      if (input.dataset.inheritedLabel !== label || input.dataset.inheritedValue !== inheritedValue) {
        input.dataset.inheritedLabel = label
        input.dataset.inheritedValue = inheritedValue
        input.dispatchEvent(new Event("ui-select:sync"))
      }
    }
  }

  changeManualOptions() {
    ++this.manualEpoch
    this.invalidateManualPreview()
    this.renderManualOptions()
  }

  clearManualOverrides() {
    ++this.manualEpoch
    this.invalidateManualPreview()
    if (!this.hasManualOptionsTarget) return
    for (const input of [this.manualPresetTarget, this.manualLanguageTarget, this.manualToneTarget]) {
      input.value = ""
      input.dispatchEvent(new Event("ui-select:sync"))
    }
    this.manualOptionsTarget.open = false
    this.renderManualOptions()
  }

  resetManualOptions() {
    if (this.generating) return
    const expanded = this.hasManualOptionsTarget && this.manualOptionsTarget.open
    this.clearManualOverrides()
    if (expanded) this.manualOptionsTarget.open = true
  }

  generate() {
    return this.generateOwnDraft(this.manualEffectiveOptions().preset, this.hasGenerateButtonTarget ? this.generateButtonTarget : null)
  }

  translate() {
    return this.generateOwnDraft(TRANSLATION_ID, this.hasTranslateButtonTarget ? this.translateButtonTarget : null)
  }

  clearTranslationTarget() {
    if (!this.hasTargetLocaleTarget) return
    this.targetLocaleTarget.value = ""
    this.targetLocaleTarget.dispatchEvent(new Event("ui-select:sync"))
  }

  async generateOwnDraft(selectedPreset, trigger) {
    // An explicit operation, never a saved writing style or spend consent.
    if (this.element.dataset.personalAiEnabled !== "true" || !this.hasGenerateButtonTarget || this.generating ||
      !trigger || trigger.disabled) return
    const draft = this.editorTarget.value
    const priorBody = this.bodyTarget.value
    const priorStyle = this.selectedPresetId
    const options = this.manualRequestOptions()
    const preferenceKey = this.manualPreferenceKey()
    const selectedLocale = selectedPreset === TRANSLATION_ID ? this.targetLocaleTarget.value : null
    if (!Object.hasOwn(GENERATE_LABELS, selectedPreset)) return
    if (selectedPreset === TRANSLATION_ID && !SUPPORTED_LANGUAGES.includes(selectedLocale)) return
    if (!this.valid(draft) || priorBody !== this.sourceText ||
      !this.element.dataset.aiDraftGenerateUrl) return

    const csrf = document.querySelector('meta[name="csrf-token"]')?.content
    if (!csrf) {
      this.setStatus(this.aiText("draft_secure_missing"))
      return
    }
    const translation = selectedPreset === TRANSLATION_ID
    const key = this.manualPreviewKey(translation)
    const snapshot = this.manualPreviewSnapshot
    if (!snapshot?.review || snapshot.key !== key || snapshot.translation !== translation ||
        Date.now() >= snapshot.expiresAt) {
      // The first click with no current review is FREE. The same explicit
      // action on a visible, current preview is the paid confirmation.
      if (!translation && this.hasManualOptionsTarget) this.manualOptionsTarget.open = true
      if (!(snapshot?.pending && snapshot.key === key && snapshot.translation === translation)) {
        await this.inspectOwnDraftRequest(translation)
      }
      if (this.element.isConnected && this.manualPreviewSnapshot?.key === key &&
          this.manualPreviewSnapshot?.review && this.canPreviewManual(translation)) {
        this.ownDraftPreviewTargets(translation).panel.scrollIntoView({block: "nearest"})
      }
      return
    }

    const review = snapshot.review
    const epoch = ++this.manualEpoch
    this.generating = true
    this.invalidateManualPreview()
    if (this.hasProviderCostTarget) {
      this.providerCostTarget.hidden = true
      this.providerCostTarget.textContent = ""
    }
    this.updateButtons()
    if (this.hasGenerateLabelTarget) this.generateLabelTarget.textContent = this.aiText("manual_working")
    this.setStatus(this.aiText("manual_preparing"))
    try {
      const payload = {
        text: draft, preset_id: selectedPreset, consent: "1",
        request_id: review.requestId, prepared_review_token: review.token
      }
      if (selectedPreset === TRANSLATION_ID) {
        payload.target_locale = selectedLocale
      } else {
        payload.writing_language = options.writing_language
        payload.writing_tone = options.writing_tone
      }
      const response = await fetch(this.element.dataset.aiDraftGenerateUrl, {
        method: "POST",
        credentials: "same-origin",
        headers: { "Content-Type": "application/json", "Accept": "application/json", "X-CSRF-Token": csrf },
        body: JSON.stringify({ draft: payload })
      })
      if (!response.ok) throw new Error("HTTP " + response.status)
      const result = await response.json()
      if (typeof result.text !== "string" || !this.valid(result.text)) {
        throw new Error("Invalid provider result")
      }
      // Closing/reopening, working-copy edits, or preference changes
      // invalidate the old response even if the visible text returns to its prior value.
      if (epoch !== this.manualEpoch || !this.element.isConnected) return
      if (this.panelTarget.hidden || this.bodyTarget.value !== priorBody ||
        this.editorTarget.value !== draft ||
        this.selectedPresetId !== priorStyle ||
        (selectedPreset !== TRANSLATION_ID && this.manualPreferenceKey() !== preferenceKey) ||
        (selectedPreset === TRANSLATION_ID && this.targetLocaleTarget.value !== selectedLocale)) {
        this.setStatus(this.aiText("manual_late"))
        return
      }
      if (selectedPreset === TRANSLATION_ID) this.clearTranslationTarget()
      else this.clearManualOverrides()
      const reportedCost = String(result.cost_usd ?? "unknown")
      if (this.hasProviderCostTarget) {
        this.providerCostTarget.textContent = this.aiText("reported_cost") + reportedCost
        this.providerCostTarget.hidden = false
      }
      if (result.text === draft) {
        // A successful billable API call does not guarantee any edit.
        // The original draft is preserved; no meaningless Apply is offered.
        this.setStatus(this.aiText("manual_unchanged"))
        return
      }
      this.editorTarget.value = result.text
      this.editorTouched = true
      this.originalTextTarget.textContent = draft
      this.comparisonTarget.hidden = false
      this.editorLabelTarget.textContent = "Suggested"
      this.resizeEditor()
      this.preparePreview("manual", {})
      this.setStatus(this.aiText("manual_suggested"))
    } catch (_) {
      if (epoch === this.manualEpoch && this.element.isConnected) this.setStatus(this.aiText("manual_failed"))
    } finally {
      this.generating = false
      if (this.element.isConnected) this.updateButtons()
    }
  }

  chooseContextTask(event) {
    if (this.generating || !this.hasTaskSelectTarget || !this.hasTaskPickerTarget) return
    const selected = event.currentTarget.dataset.taskKind
    if (!Array.from(this.taskSelectTarget.options).some(option =>
      option.value === selected && selected !== "")) return
    this.taskSelectTarget.value = selected
    this.changeContextTask()
    this.taskPickerTarget.open = false
    this.taskPickerTarget.querySelector("summary")?.focus()
  }

  changeContextTask() {
    this.clearLegacyReview()
    if (this.hasBriefSpendConsentRowTarget && this.hasTaskSelectTarget) {
      const isBrief = this.taskSelectTarget.value === "client_brief"
      this.briefSpendConsentRowTarget.hidden = !isBrief
      if (this.hasBriefSpendConsentTarget) this.briefSpendConsentTarget.checked = false
    }
    if (this.hasTaskSummaryLabelTarget && this.hasTaskSelectTarget) {
      const selected = this.taskSelectTarget.selectedOptions[0]
      this.taskSummaryLabelTarget.textContent =
        selected?.textContent.trim() || this.taskSelectTarget.options[0]?.textContent.trim() || ""
    }
    if (this.hasTaskOptionTarget) {
      this.taskOptionTargets.forEach(button => {
        button.setAttribute("aria-pressed",
          String(button.dataset.taskKind === this.taskSelectTarget.value))
      })
    }
    this.updateButtons()
    this.updateBusinessPlanVisibility()
    this.setStatus("")
  }

  changeRoomInstructionToggle() {
    // Changing inclusion invalidates the signed source receipt; no paid call.
    if (this.generating || this.reviewingSources) {
      if (this.hasRoomInstructionToggleTarget) this.roomInstructionToggleTarget.checked = false
      return
    }
    this.clearSourceReview()
    this.updateButtons()
    this.setStatus("")
  }

  clearSourceReview() {
    this.clearLegacyReview()
    this.sourceReviewEpoch += 1
    this.roomInstructionReview = null
    if (this.hasRoomInstructionPreviewTarget) {
      this.roomInstructionPreviewTarget.dataset.open = "false"
      this.roomInstructionPreviewTarget.setAttribute("aria-hidden", "true")
      this.roomInstructionPreviewTarget.inert = true
      this.roomInstructionRevisionTarget.textContent = ""
      this.roomInstructionTextTarget.textContent = ""
    }
    this.sourceSelectionToken = null
    this.sourceSelectionIds = []
    this.sourceReviewRows = []
    if (!this.hasSourceReviewListTarget) return
    this.sourceReviewListTarget.replaceChildren()
    this.workflowNoticeTarget.replaceChildren()
    this.workflowNoticeTarget.hidden = true
    this.sourceReviewRulesTarget.hidden = true
    this.businessPlanKind = null
    this.businessPlanTarget.hidden = true
    this.sourceReviewStatusTarget.textContent = ""
  }

  changeSourceSelection() {
    if (!this.sourceSelectionToken || this.generating) return
    this.clearLegacyReview()
    const ids = Array.from(this.sourceReviewListTarget.querySelectorAll("input[type=checkbox]:checked"))
      .map(input => Number(input.dataset.sourceId))
    this.sourceSelectionIds = ids
    const hasIncoming = this.sourceReviewRows.some(row =>
      ids.includes(row.id) && row.speaker !== "you")
    this.sourceReviewStatusTarget.textContent =
      this.aiText("source_selection_count", {
        selected: ids.length, total: this.sourceReviewRows.length
      }) + " " + (hasIncoming ? this.aiText("source_confirm_only") :
        this.aiText("source_include_incoming"))
    this.updateButtons()
    this.updateBusinessPlanVisibility()
    if (this.businessPlanKind && this.hasBusinessPlanSourcesTarget) {
      this.businessPlanSourcesTarget.textContent =
        this.aiText("business_plan_sources", {count: ids.length})
    }
  }

  updateBusinessPlanVisibility() {
    if (!this.hasBusinessPlanTarget) return
    const hasIncoming = this.sourceReviewRows.some(row =>
      this.sourceSelectionIds.includes(row.id) && row.speaker !== "you")
    this.businessPlanTarget.hidden = !this.businessPlanKind ||
      !this.sourceSelectionToken || !hasIncoming ||
      !this.hasTaskSelectTarget || this.taskSelectTarget.value !== this.businessPlanKind
  }

  renderBusinessPlan(plan) {
    this.businessPlanKind = null
    this.businessPlanTarget.hidden = true
    const allowed = {
      "agency/client_brief": "client_brief",
      "agency/client_proposal": "client_proposal",
      "agency/client_summary": "conversation_summary"
    }
    const checks = ["scope", "acceptance", "budget", "deadline",
      "approval", "decisions", "owners"]
    if (!plan || plan.version !== 1 || plan.preset_version !== 1 ||
        plan.execution_state !== "suggestion_only" ||
        plan.requires_human_review !== true ||
        allowed[plan.preset_key] !== plan.kind ||
        !Number.isSafeInteger(plan.source_count) ||
        plan.source_count < 1 || plan.source_count > MAX_CONTEXT_SOURCES ||
        !Array.isArray(plan.review_checks) || plan.review_checks.length > 5 ||
        !plan.review_checks.every(key => checks.includes(key))) return

    if (!this.hasTaskSelectTarget) return
    const selected = Array.from(this.taskSelectTarget.options)
      .find(option => option.value === plan.kind)
    if (!selected) return
    this.businessPlanKind = plan.kind
    this.businessPlanHeadingTarget.textContent = this.aiText("business_plan_heading",
      {task: selected.textContent.trim(), version: plan.preset_version})
    this.businessPlanSourcesTarget.textContent = this.aiText("business_plan_sources",
      {count: this.sourceSelectionIds.length})
    this.businessPlanChecksTarget.textContent = this.aiText("business_plan_checks",
      {items: plan.review_checks.map(key => this.aiText("business_check_" + key)).join(", ")})
    this.updateBusinessPlanVisibility()
  }

  async reviewSources() {
    if (!this.hasSourceReviewButtonTarget || this.sourceReviewButtonTarget.disabled ||
        this.generating || !this.contextReady) return
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content
    const url = this.element.dataset.aiDraftContextPreviewUrl
    const note = this.hasCustomHintTarget ? this.customHintTarget.value.trim() : ""
    const hint = note || this.editorTarget.value.trim()
    const includeRoomInstructions = this.hasRoomInstructionToggleTarget &&
      this.roomInstructionToggleTarget.checked
    if (hint && !validAuthorNote(hint)) {
      this.sourceReviewStatusTarget.textContent = this.aiText("source_note_invalid")
      return
    }
    if (!csrf || !url) return
    this.clearLegacyReview()
    const epoch = ++this.sourceReviewEpoch
    const bodyBefore = this.bodyTarget.value, copyBefore = this.editorTarget.value
    this.reviewingSources = true
    this.sourceSelectionToken = null
    this.sourceSelectionIds = []
    this.sourceReviewRows = []
    this.sourceReviewListTarget.replaceChildren()
    this.workflowNoticeTarget.replaceChildren()
    this.workflowNoticeTarget.hidden = true
    this.sourceReviewRulesTarget.hidden = true
    this.businessPlanKind = null
    this.businessPlanTarget.hidden = true
    this.updateButtons()
    this.sourceReviewStatusTarget.textContent = this.aiText("source_reviewing")
    try {
      const response = await fetch(url, {
        method: "POST", credentials: "same-origin", cache: "no-store",
        headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": csrf },
        body: JSON.stringify({ preview: { hint,
          include_room_instructions: includeRoomInstructions ? "1" : "0" } })
      })
      if (!response.ok) throw new Error(response.status === 429
        ? this.aiText("source_rate_limit")
        : this.aiText("source_access_denied"))
      const data = await response.json()
      if (epoch !== this.sourceReviewEpoch || this.panelTarget.hidden || !this.contextReady ||
          this.bodyTarget.value !== bodyBefore || this.editorTarget.value !== copyBefore ||
          (this.hasCustomHintTarget && this.customHintTarget.value.trim() !== note) ||
           (this.hasRoomInstructionToggleTarget &&
             this.roomInstructionToggleTarget.checked !== includeRoomInstructions)) return
      if (!Array.isArray(data.sources) || !data.sources.length || data.sources.length > MAX_CONTEXT_SOURCES ||
          !data.sources.every(row => row && typeof row.text === "string" && row.text.length > 0) ||
          data.sources.reduce((sum, row) => sum + Array.from(row.text).length, 0) > MAX_CONTEXT_CHARS ||
          typeof data.source_token !== "string" || data.source_token.length < 1 ||
          data.source_token.length > 4096)
        throw new Error("Invalid source preview response.")
      if (includeRoomInstructions) {
        const instruction = data.room_instruction
        if (data.room_instruction_included !== true || !instruction ||
            !Number.isSafeInteger(instruction.revision_number) ||
            instruction.revision_number < 1 ||
            typeof instruction.text !== "string" ||
            instruction.text.length < 1 || instruction.text.length > 1200) {
          throw new Error(this.aiText("room_instruction_invalid"))
        }
        this.roomInstructionReview = {
          revision_number: instruction.revision_number, text: instruction.text
        }
        this.roomInstructionRevisionTarget.textContent =
          this.aiText("room_instruction_reviewed", {version: instruction.revision_number})
        this.roomInstructionTextTarget.textContent = instruction.text
        this.roomInstructionPreviewTarget.dataset.open = "true"
        this.roomInstructionPreviewTarget.setAttribute("aria-hidden", "false")
        this.roomInstructionPreviewTarget.inert = false
      } else if (data.room_instruction_included) {
        throw new Error(this.aiText("room_instruction_invalid"))
      }
      const labels = { latest_incoming: this.aiText("source_latest_incoming"), recent_turn: this.aiText("source_recent_turn"),
        keyword_match: this.aiText("source_keyword_match"), context_fallback: this.aiText("source_context_fallback") }
      const nodes = document.createDocumentFragment()
      for (const source of data.sources) {
        if (!Number.isSafeInteger(source.id) || source.id < 1 || typeof source.text !== "string" ||
            Array.from(source.text).length > MAX_CONTEXT_CHARS || !Object.prototype.hasOwnProperty.call(labels, source.reason))
          throw new Error("Invalid source preview response.")
        if (source.speaker !== "you" &&
            !(typeof source.speaker === "string" && /^participant_[1-9]\d*$/.test(source.speaker)))
          throw new Error("Invalid source preview speaker.")
        const li = document.createElement("li")
        const label = document.createElement("label")
        label.className = "sd-ai-source-review__choice"
        const checkbox = document.createElement("input")
        checkbox.type = "checkbox"
        checkbox.className = "sd-toggle"
        // Preserve native checkbox semantics for multi-source selection.
        checkbox.checked = source.reason !== "context_fallback"
        checkbox.dataset.sourceId = String(source.id)
        checkbox.setAttribute("aria-label", this.aiText("aria_source_include", {id: source.id}))
        checkbox.addEventListener("change", () => this.changeSourceSelection())
        const labelText = document.createElement("strong")
        labelText.textContent = "M" + source.id + " · " + labels[source.reason] +
          (source.truncated ? this.aiText("source_shortened") : "")
        label.append(checkbox, labelText)
        li.append(label)
        // Disclosure shows only the already-approved excerpt, in-place.
        const actions = document.createElement("div")
        actions.className = "sd-ai-source-review__actions"
        const details = document.createElement("details")
        details.className = "sd-ai-source-review__excerpt"
        const summary = document.createElement("summary")
        summary.className = "sd-ai-source-review__excerpt-toggle"
        const show = document.createElement("span")
        show.className = "sd-ai-source-review__when-closed"
        show.textContent = this.aiText("source_show_excerpt")
        const hide = document.createElement("span")
        hide.className = "sd-ai-source-review__when-open"
        hide.textContent = this.aiText("source_hide_excerpt")
        summary.append(show, hide)
        const excerpt = document.createElement("p")
        excerpt.className = "sd-ai-source-review__excerpt-text"
        excerpt.textContent = source.text
        details.append(summary, excerpt)
        actions.append(details)
        // Explicit secondary navigation always goes to a separate tab.
        const href = safeSourceLink(source.url, this.element.dataset.aiDraftRoomPath, String(source.id))
        if (href) {
          const link = document.createElement("a")
          link.className = "sd-ai-source-review__jump"
          link.href = href
          link.target = "_blank"
          link.rel = "noopener noreferrer"
          link.dataset.turbo = "false"
          link.textContent = this.aiText("source_jump")
          link.setAttribute("aria-label", this.aiText("aria_source_open", {id: source.id}))
          actions.append(link)
        }
        li.append(actions)
        nodes.append(li)
      }
      const ids = data.sources.map(row => row.id)
      if (new Set(ids).size !== ids.length)
        throw new Error("Duplicate source IDs in preview.")
      this.sourceSelectionToken = data.source_token
      this.sourceReviewRows = data.sources.map(row => ({ id: row.id, speaker: row.speaker }))
      this.sourceSelectionIds = data.sources.filter(row => row.reason !== "context_fallback")
        .map(row => row.id)
      this.sourceReviewListTarget.replaceChildren(nodes)
      this.changeSourceSelection()
      this.sourceReviewRulesTarget.hidden = false
      // Suggest a task only after explicit, member-consented local source review.
      // An existing manual choice wins; nothing generates or spends here.
      const workflow = data.smart_workflow
      if (this.hasTaskSelectTarget && !this.taskSelectTarget.value &&
          workflow?.version === 1 && typeof workflow.kind === "string") {
        const option = Array.from(this.taskSelectTarget.options).find(
          item => item.value && item.value === workflow.kind)
        if (option) {
          this.taskSelectTarget.value = option.value
          this.changeContextTask()
          const note = document.createElement("p")
          note.textContent = this.aiText("workflow_suggested", {task: option.textContent.trim()})
          this.workflowNoticeTarget.append(note)
        }
      }
      // Suggest an unsaved, reversible writing style only when no style was
      // previously chosen or stored by the owner. Neither save nor Generate.
      if (workflow?.version === 1 && !this.hasSavedPreset &&
          !this.manuallySelectedPreset && !this.generating) {
        const proposedStyle = this.presetTargets.find(
          item => item.dataset.presetId === workflow.style_id)
        if (proposedStyle && this.selectedPresetId === this.presetTargets[0]?.dataset.presetId) {
          this.selectedPresetId = proposedStyle.dataset.presetId
          this.selectVisualState()
          this.renderRoomState()
          this.updateButtons()
          const name = proposedStyle.querySelector(".sd-ai-preset-name")?.textContent.trim()
          if (name) {
            const note = document.createElement("p")
            note.textContent = this.aiText("workflow_style_suggested", {style: name})
            this.workflowNoticeTarget.append(note)
          }
        }
      }
      this.workflowNoticeTarget.hidden = !this.workflowNoticeTarget.childElementCount
      this.renderBusinessPlan(data.business_plan)
    } catch (error) {
      if (epoch === this.sourceReviewEpoch) {
        this.sourceReviewListTarget.replaceChildren()
        this.workflowNoticeTarget.replaceChildren()
        this.workflowNoticeTarget.hidden = true
        this.sourceReviewRulesTarget.hidden = true
        this.businessPlanKind = null
        this.businessPlanTarget.hidden = true
        this.clearSourceReview()
        this.sourceReviewStatusTarget.textContent = error.message || "Preview unavailable."
      }
    } finally {
      this.reviewingSources = false
      this.updateButtons()
    }
  }

  async suggestReply() {
    if (!this.hasReplyButtonTarget || this.replyButtonTarget.disabled) return
    await this.requestContextResult({ kind: null, label: this.aiText("context_selected_reply") })
  }

  async generateContextTask() {
    if (!this.hasTaskButtonTarget || this.taskButtonTarget.disabled) return
    const kind = this.taskSelectTarget.value
    const allowed = ["conversation_summary", "action_items", "client_brief",
      "client_proposal", "content_outline"]
    if (!allowed.includes(kind)) return
    if (kind === "client_brief" &&
        (!this.hasBriefSpendConsentTarget || !this.briefSpendConsentTarget.checked)) {
      this.setStatus(this.aiText("brief_authorize_not_sent"))
      return
    }
    await this.requestContextResult({ kind, label: this.aiText("context_selected_task") })
  }

  legacyReviewKey(kind) {
    return JSON.stringify([kind, this.bodyTarget.value, this.editorTarget.value, this.sourceText,
      this.hasCustomHintTarget ? this.customHintTarget.value : "",
      this.sourceReviewEpoch, this.sourceSelectionToken, this.sourceSelectionIds,
      this.hasRoomInstructionToggleTarget && this.roomInstructionToggleTarget.checked,
      this.roomInstructionReview, this.hasTaskSelectTarget ? this.taskSelectTarget.value : null,
      this.element.dataset.personalAiEnabled, this.contextReady])
  }

  clearLegacyReview() {
    ++this.legacyReviewEpoch
    this.legacyReviewSnapshot = null
    if (!this.hasLegacyReviewTarget) return
    this.cancelPreviewEntrance(this.legacyReviewTarget)
    this.legacyReviewTarget.hidden = true
    this.legacyReviewFactsTarget.textContent = ""
    this.legacyReviewSourcesTarget.textContent = ""
    this.legacyReviewRequestTarget.textContent = ""
    this.legacyReviewDetailsTarget.open = false
    if (!this.generating) {
      if (this.hasReplyLabelTarget) this.replyLabelTarget.textContent = this.aiText("context_suggest_label")
      if (this.hasTaskLabelTarget) this.taskLabelTarget.textContent = this.aiText("context_generate_label")
    }
  }

  async prepareLegacyReview(kind, selection, csrf) {
    const url = this.element.dataset.aiDraftContextPreviewUrl
    if (!url || !this.hasLegacyReviewTarget) {
      this.setStatus(this.aiText("context_secure_missing"))
      return
    }
    this.clearLegacyReview()
    const epoch = this.legacyReviewEpoch
    const key = this.legacyReviewKey(kind)
    const startedAt = Date.now()
    const current = () => this.element.isConnected && !this.panelTarget.hidden &&
      this.contextReady && this.element.dataset.personalAiEnabled === "true" &&
      epoch === this.legacyReviewEpoch && key === this.legacyReviewKey(kind)
    this.generating = true
    this.updateButtons()
    this.setStatus(this.aiText("source_reviewing"))
    try {
      const response = await fetch(url, {
        method: "POST", credentials: "same-origin", cache: "no-store",
        headers: {"Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": csrf},
        body: JSON.stringify({preview: {operation: kind ? "task" : "reply", ...selection}})
      })
      if (!current()) return
      if (!response.ok) throw new Error("invalid preview")
      const data = await response.json()
      if (!current()) return
      const review = readPreparedSpendReview(data)
      const request = data.provider_request
      const ids = data.sources?.map(row => row.id)
      if (data.operation !== (kind ? "task" : "reply") || data.kind !== kind ||
          data.purpose !== (kind ? "conversation_outcome" : "reply_proposal") ||
          data.reserved_ticks !== 1000000000 || data.expires_in_seconds !== 600 ||
          typeof data.model !== "string" || request?.model !== data.model ||
          request.store !== false || !Array.isArray(request.tools) || request.tools.length ||
          !Array.isArray(request.input) || request.input.length !== 2 ||
          request.input[0]?.role !== "system" || request.input[1]?.role !== "user" ||
          !request.input.every(item => typeof item.content === "string") ||
          !Array.isArray(ids) || !ids.length || ids.length > MAX_CONTEXT_SOURCES ||
          new Set(ids).size !== ids.length || !ids.every(id => Number.isSafeInteger(id) && id > 0) ||
          !data.sources.every(row => row && typeof row.text === "string" && row.text.length > 0) ||
          data.sources.reduce((sum, row) => sum + Array.from(row.text).length, 0) > MAX_CONTEXT_CHARS ||
          !data.sources.some(row => row.speaker !== "you") ||
          (selection.source_ids && (ids.length !== selection.source_ids.length ||
            !ids.every(id => selection.source_ids.includes(id)))) ||
          (selection.include_room_instructions === "1" ?
            data.room_instruction?.revision_number !== this.roomInstructionReview?.revision_number ||
              data.room_instruction?.text !== this.roomInstructionReview?.text :
            data.room_instruction !== null)) throw new Error("invalid preview")
      const taskLabel = kind ? this.taskSelectTarget.selectedOptions[0]?.textContent.trim() :
        this.aiText("context_suggest_label")
      this.legacyReviewFactsTarget.textContent =
        taskLabel + " · " + data.model + " · " + this.aiText("context_review_cap", {amount: "0.10"})
      this.legacyReviewSourcesTarget.textContent = data.sources.map(row =>
        "M" + row.id + ": " + row.text).join("\n\n")
      this.legacyReviewRequestTarget.textContent = JSON.stringify(request, null, 2)
      this.legacyReviewSnapshot = {kind, key, review, expiresAt: startedAt + 540000}
      this.legacyReviewTarget.hidden = false
      this.animatePreviewEntrance(this.legacyReviewTarget)
      this.setStatus(this.aiText("context_review_ready"))
      this.legacyReviewTarget.scrollIntoView({block: "nearest"})
    } catch (_) {
      if (current()) {
        this.clearLegacyReview()
        this.setStatus(this.aiText("context_review_failed"))
      }
    } finally {
      this.generating = false
      if (this.element.isConnected) this.updateButtons()
    }
  }

  async requestContextResult({ kind, label }) {
    // One real user click permits one billable request. Never publish chat
    // messages or retry automatically. The server checks each member's grant.
    if (this.element.dataset.personalAiEnabled !== "true" || !this.contextReady || this.generating ||
        this.panelTarget.hidden || this.sourceText === null ||
        this.bodyTarget.value !== this.sourceText ||
        (this.hasComparisonTarget && !this.comparisonTarget.hidden)) return
    const url = kind ? this.element.dataset.aiDraftContextTaskUrl :
      this.element.dataset.aiDraftContextReplyUrl
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content
    if (!url || !csrf) {
      this.setStatus(this.aiText("context_secure_missing"))
      return
    }

    const priorBody = this.bodyTarget.value
    const priorCopy = this.editorTarget.value
    const customNote = this.hasCustomHintTarget ? this.customHintTarget.value : ""
    const hint = customNote.trim() || priorCopy.trim()
    const selectedTask = kind && this.taskSelectTarget.value
    if (hint && !validAuthorNote(hint)) {
      this.setStatus(this.aiText("context_note_limit"))
      return
    }

    const selectionToken = this.sourceSelectionToken
    const selectionIds = [...this.sourceSelectionIds]
    const selectionEpoch = this.sourceReviewEpoch
    const includeRoomInstructions = this.hasRoomInstructionToggleTarget &&
      this.roomInstructionToggleTarget.checked
    const reviewedInstruction = this.roomInstructionReview
    if (includeRoomInstructions && (!selectionToken || !reviewedInstruction)) {
      this.setStatus(this.aiText("room_instruction_review_required"))
      return
    }
    if (selectionToken) {
      if (!selectionIds.length || !this.sourceReviewRows.some(row =>
          selectionIds.includes(row.id) && row.speaker !== "you")) {
        this.setStatus(this.aiText("context_select_incoming"))
        return
      }
    }
    const selection = {hint}
    if (selectionToken) {
      selection.source_token = selectionToken
      selection.source_ids = selectionIds
    }
    if (includeRoomInstructions) selection.include_room_instructions = "1"
    if (kind) selection.kind = kind
    const snapshot = this.legacyReviewSnapshot
    if (!snapshot || snapshot.kind !== kind || snapshot.key !== this.legacyReviewKey(kind) ||
        Date.now() >= snapshot.expiresAt) {
      await this.prepareLegacyReview(kind, selection, csrf)
      return
    }
    const payload = {...selection, consent: "1", request_id: snapshot.review.requestId,
      prepared_review_token: snapshot.review.token}
    // Consume on the second explicit click only. No auto retry or reuse.
    this.clearLegacyReview()
    // Each Client Brief authorization is strictly single-use, even if the
    // request fails, the room grant changes, or the editor is reopened.
    if (kind === "client_brief" && this.hasBriefSpendConsentTarget) {
      if (!this.briefSpendConsentTarget.checked) {
        this.setStatus(this.aiText("brief_authorize_once"))
        return
      }
      this.briefSpendConsentTarget.checked = false
    }
    this.generating = true
    this.updateButtons()
    if (kind) this.taskLabelTarget.textContent = this.aiText("manual_working")
    else this.replyLabelTarget.textContent = this.aiText("context_preparing_reply")
    this.setStatus(this.aiText("context_using"))
    if (this.hasProviderCostTarget) {
      this.providerCostTarget.hidden = true
      this.providerCostTarget.textContent = ""
    }
    try {
      const response = await fetch(url, {
        method: "POST", credentials: "same-origin",
        headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": csrf },
        body: JSON.stringify(kind ? { task: payload } : { reply: payload })
      })
      if (!response.ok) {
        if (response.status === 422) throw new Error(selectionToken
          ? this.aiText("context_source_expired")
          : this.aiText("context_check_consent"))
        if (response.status === 429) throw new Error(this.aiText("context_rate_limit"))
        if (response.status === 403) throw new Error(this.aiText("context_access_revoked"))
        if (response.status === 503) throw new Error(this.aiText("context_provider_unavailable"))
        throw new Error("AI request failed (HTTP " + response.status + ").")
      }
      const suggestion = await response.json()
      if (!this.valid(suggestion.text) ||
          (kind && suggestion.kind !== kind) ||
          !Array.isArray(suggestion.source_message_ids) ||
          !suggestion.source_message_ids.length ||
          !suggestion.source_message_ids.every(id => Number.isSafeInteger(id) && id > 0)) {
        throw new Error(this.aiText("context_invalid_result"))
      }
      if (includeRoomInstructions &&
          suggestion.room_instruction_revision !== reviewedInstruction.revision_number) {
        throw new Error(this.aiText("room_instruction_changed"))
      }
      if (this.panelTarget.hidden || priorBody !== this.bodyTarget.value ||
          priorCopy !== this.editorTarget.value ||
          (this.hasCustomHintTarget && customNote !== this.customHintTarget.value) ||
          selectionEpoch !== this.sourceReviewEpoch ||
          (this.hasRoomInstructionToggleTarget &&
            this.roomInstructionToggleTarget.checked !== includeRoomInstructions) ||
          !this.contextReady ||
          (kind && this.taskSelectTarget.value !== selectedTask)) {
        this.setStatus(this.aiText("context_late_result"))
        return
      }

      this.clearSourceReview()
      this.sourceText = priorBody
      this.editorTarget.value = suggestion.text
      this.editorTouched = true
      this.resultTarget.hidden = false
      this.originalTextTarget.textContent = priorCopy || this.aiText("context_no_previous")
      this.comparisonTarget.hidden = false
      this.editorLabelTarget.textContent = label
      this.resizeEditor()
      this.counterTarget.textContent = Array.from(suggestion.text).length + " / 5000"
      this.preparePreview(kind || "reply", suggestion.source_links || {})
      if (kind === "client_brief") {
        this.saveGeneratedBrief(suggestion)
      }
      this.renderEvidenceReview(suggestion.evidence_review, suggestion.source_message_ids)
      this.renderStructuredReview(suggestion.structured_review, kind)
      if (this.hasContextSourcesTarget) {
        this.contextSourcesTarget.textContent =
          this.aiText("context_room_sources") +
          suggestion.source_message_ids.map(id => "#" + id).join(", ") +
          this.aiText("context_omitted") +
          (Number(suggestion.omitted_context_messages) || 0) + "." +
           (includeRoomInstructions ?
             this.aiText("room_instruction_used", {version: reviewedInstruction.revision_number}) : "")
        this.contextSourcesTarget.hidden = false
      }
      if (this.hasProviderCostTarget) {
        this.providerCostTarget.textContent = this.aiText("reported_cost") +
          String(suggestion.cost_usd ?? "unknown")
        this.providerCostTarget.hidden = false
      }
      this.setStatus(kind && suggestion.structured_review?.complete === false ?
        label + this.aiText("context_review_needed") :
        label + this.aiText("context_result_review"))
    } catch (error) {
      this.setStatus(error.message || this.aiText("context_failure"))
      this.loadSmartReplyStatus()
    } finally {
      this.generating = false
      if (this.hasReplyLabelTarget) this.replyLabelTarget.textContent = this.aiText("context_suggest_label")
      if (this.hasTaskLabelTarget) this.taskLabelTarget.textContent = this.aiText("context_generate_label")
      this.updateButtons()
    }
  }

  clearEvidenceReview() {
    if (!this.hasEvidenceReviewTarget) return
    this.evidenceReviewTarget.hidden = true
    this.evidenceReviewTarget.open = false
    this.evidenceReviewIssuesTarget.replaceChildren()
  }

  renderEvidenceReview(review, sourceIds) {
    this.clearEvidenceReview()
    if (!this.hasEvidenceReviewTarget || !review ||
        review.version !== 1 ||
        review.assessment !== "structural_only_not_fact_checked" ||
        !Array.isArray(review.cited_source_ids) ||
        !Array.isArray(review.issues) || review.issues.length > 20) return
    const fields = ["checked_lines", "linked_lines", "uncited_lines",
      "weak_overlap_lines", "needs_confirmation_lines"]
    if (!fields.every(field => Number.isSafeInteger(review[field]) &&
        review[field] >= 0 && review[field] <= 160) ||
        !review.cited_source_ids.every(id => Number.isSafeInteger(id) &&
          Array.isArray(sourceIds) && sourceIds.includes(id))) return

    const signals = { no_citation: "No explicit source link",
      weak_lexical_overlap: "Weak lexical overlap — inspect source",
      needs_confirmation: "Not yet confirmed" }
    const nodes = document.createDocumentFragment()
    for (const issue of review.issues) {
      if (!Number.isSafeInteger(issue?.line) || issue.line < 1 ||
          issue.line > 500 ||
          !Object.prototype.hasOwnProperty.call(signals, issue.signal)) return
      const li = document.createElement("li")
      li.textContent = "Line " + issue.line + ": " + signals[issue.signal]
      nodes.append(li)
    }
    this.evidenceReviewSummaryTarget.textContent =
      "Evidence review · " + review.linked_lines + " linked, " +
      review.uncited_lines + " uncited, " + review.weak_overlap_lines + " low-overlap" +
      (review.truncated ? " · partial" : "")
    this.evidenceReviewIssuesTarget.replaceChildren(nodes)
    this.evidenceReviewTarget.hidden = false
  }

  // Entrance is purely visual: no delayed visibility or focus changes, so
  // a stale animation can never reopen an invalidated preview.
  cancelPreviewEntrance(panel) {
    panel.getAnimations?.().filter(animation => animation.id === "sd-preview-entrance")
      .forEach(animation => animation.cancel())
  }

  animatePreviewEntrance(panel, fromHeight = 0) {
    this.cancelPreviewEntrance(panel)
    if (window.matchMedia("(prefers-reduced-motion: reduce)").matches ||
        typeof panel.animate !== "function") return
    const height = panel.getBoundingClientRect().height
    if (height <= fromHeight + 0.5) return
    const animation = panel.animate([
      {height: fromHeight + "px", minHeight: "0px", boxSizing: "border-box",
        overflow: "hidden", opacity: fromHeight ? 1 : 0, transform: "translateY(5px)"},
      {height: height + "px", minHeight: "0px", boxSizing: "border-box",
        overflow: "hidden", opacity: 1, transform: "translateY(0px)"}
    ], {duration: 240, easing: "cubic-bezier(.2,.75,.2,1)"})
    animation.id = "sd-preview-entrance"
  }

  previewLocalDraft() {
    if (this.panelTarget.hidden || !this.valid(this.editorTarget.value)) return
    const entering = this.previewTarget.hidden || !this.previewTarget.open
    const fromHeight = this.previewTarget.hidden ? 0 : this.previewTarget.getBoundingClientRect().height
    if (this.previewKind) {
      this.previewTarget.open = true
      this.renderPreview()
    } else {
      this.preparePreview("draft", {})
    }
    if (entering) this.animatePreviewEntrance(this.previewTarget, fromHeight)
    this.setStatus("Local formatted preview · Not sent. Apply and Send are separate.")
  }

  renderStructuredReview(report, kind) {
    if (!this.hasStructuredReviewTarget) return
    const supported = ["client_brief", "client_proposal", "conversation_summary"].includes(kind)
    const box = this.structuredReviewTarget
    box.hidden = !supported
    box.replaceChildren()
    if (!supported) return
    const title = document.createElement("strong")
    const description = document.createElement("span")
    const warnings = report && Array.isArray(report.warnings) ?
      report.warnings.filter(s => typeof s === "string").slice(0, 10) : []
    if (report && report.complete === true) {
      title.textContent = "Structure ready for review · not approved"
      description.textContent = "Citations and section shape were checked. Verify meaning, scope and agreement yourself."
    } else {
      title.textContent = "Manual review required · not approved"
      description.textContent = warnings.length ?
        warnings.join(" · ").slice(0, 1100) :
        "The model output could not be validated as a complete structured document."
    }
    box.append(title, description)
  }

  saveGeneratedBrief(suggestion) {
    if (!this.contextReady || !this.briefRecoveryKey) return
    storeBrief(window.sessionStorage, this.briefRecoveryKey, {
      kind: "client_brief", text: suggestion.text,
      sourceIds: suggestion.source_message_ids,
      cost: suggestion.cost_usd
    })
  }

  forgetSavedBrief() {
    discardBrief(window.sessionStorage, this.briefRecoveryKey)
  }

  restoreSavedBrief() {
    if (this.briefRecoveryAttempted || !this.contextReady || !this.briefRecoveryKey ||
        !this.hasTaskSelectTarget || this.generating ||
        this.bodyTarget.value.trim() || this.editorTouched) return
    const saved = readBrief(window.sessionStorage, this.briefRecoveryKey)
    this.briefRecoveryAttempted = true
    if (!saved) return
    this.taskSelectTarget.value = "client_brief"
    this.changeContextTask()
    this.showEditor()
    this.editorTarget.value = saved.text
    this.sourceText = this.bodyTarget.value
    this.editorTouched = true
    this.restoredBriefVisible = true
    this.resultTarget.hidden = false
    if (this.hasOriginalTextTarget) this.originalTextTarget.textContent = "Recovered browser session"
    if (this.hasComparisonTarget) this.comparisonTarget.hidden = false
    if (this.hasEditorLabelTarget) this.editorLabelTarget.textContent = "Recovered"
    this.resizeEditor()
    this.counterTarget.textContent = Array.from(saved.text).length + " / 5000"
    // Recovered citations are displayed as text. No old authorization token
    // or source links survive; H4 Review performs fresh server-side checks.
    this.preparePreview("client_brief", {})
    if (this.hasContextSourcesTarget) {
      this.contextSourcesTarget.textContent =
        "Recovered source IDs: " + saved.sourceIds.map(id => "#" + id).join(", ") +
        " · links require fresh review."
      this.contextSourcesTarget.hidden = false
    }
    if (saved.cost && this.hasProviderCostTarget) {
      this.providerCostTarget.textContent = "Previously reported provider cost: $" + saved.cost
      this.providerCostTarget.hidden = false
    }
    this.setStatus("Recovered Client Brief from this browser tab. Not sent or approved. Review sources before use. Recovery expires 30 minutes after generation.")
    this.updateButtons()
  }

  clearPreview() {
    this.previewKind = null
    this.previewSourceLinks = {}
    if (this.hasStructuredReviewTarget) {
      this.structuredReviewTarget.hidden = true
      this.structuredReviewTarget.replaceChildren()
    }
    if (!this.hasPreviewTarget) return
    this.cancelPreviewEntrance(this.previewTarget)
    this.previewTarget.hidden = true
    this.previewTarget.open = false
    this.previewBodyTarget.replaceChildren()
    this.previewSourcesTarget.replaceChildren()
    this.previewSourcesTarget.hidden = true
    this.previewFeedbackTarget.textContent = ""
    this.syncPreviewActions()
  }

  preparePreview(kind, sourceLinks) {
    if (!this.hasPreviewTarget) return
    this.previewKind = kind
    this.previewSourceLinks = sourceLinks && typeof sourceLinks === "object" &&
      !Array.isArray(sourceLinks) ? sourceLinks : {}
    this.previewTarget.hidden = false
    this.previewTarget.open = true
    this.previewFeedbackTarget.textContent = ""
    this.renderPreview()
  }

  renderPreview() {
    if (!this.previewKind || !this.hasPreviewTarget) return
    // A revoked grant or lost membership must not leave actionable source URLs.
    const links = this.contextReady ? this.previewSourceLinks : {}
    renderDeliverablePreview(this.previewBodyTarget, this.previewSourcesTarget,
      this.editorTarget.value, links, this.element.dataset.aiDraftRoomPath)
    this.syncPreviewActions()
  }

  syncPreviewActions() {
    if (!this.hasCopyButtonTarget || !this.hasExportButtonTarget) return
    const documentKind = ["client_brief", "client_proposal"].includes(this.previewKind)
    const reviewKind = ["client_brief", "client_proposal", "conversation_summary"].includes(this.previewKind)
    const current = this.valid(this.editorTarget.value) &&
      this.sourceText !== null && this.bodyTarget.value === this.sourceText &&
      this.contextReady && !this.generating && !this.panelTarget.hidden
    this.copyButtonTarget.hidden = !documentKind
    this.exportButtonTarget.hidden = !documentKind
    this.copyButtonTarget.disabled = !documentKind || !current
    this.exportButtonTarget.disabled = !documentKind || !current
    if (this.hasReviewDocumentButtonTarget) {
      this.reviewDocumentButtonTarget.hidden = !reviewKind
      this.reviewDocumentButtonTarget.disabled = !reviewKind || !current ||
        !this.element.dataset.aiDraftReviewUrl
    }
  }

  async verifiedDocumentText() {
    const snapshot = this.editorTarget.value
    const currentRoom = this.element.dataset.aiDraftRoomId
    const kind = this.previewKind
    const statusUrl = this.element.dataset.aiDraftContextStatusUrl
    if (!["client_brief", "client_proposal", "conversation_summary"].includes(kind) ||
        !statusUrl || !this.contextReady || !this.valid(snapshot) ||
        this.bodyTarget.value !== this.sourceText || this.panelTarget.hidden) {
      throw new Error("Document is unavailable or draft changed. Nothing copied or exported.")
    }
    // Fresh server permission check: a removed member or revoked grant cannot
    // export a previously prepared private context result from this tab.
    const response = await fetch(statusUrl, {
      credentials: "same-origin", cache: "no-store",
      headers: { Accept: "application/json" }
    })
    if (!response.ok) throw new Error("Room access could not be verified. Nothing exported.")
    const status = await response.json()
    this.applySmartReplyStatus(status)
    if (!this.contextReady || this.element.dataset.aiDraftRoomId !== currentRoom ||
        this.previewKind !== kind || this.panelTarget.hidden ||
        this.editorTarget.value !== snapshot ||
        this.bodyTarget.value !== this.sourceText) {
      throw new Error("Permission or draft changed. Nothing copied or exported.")
    }
    return snapshot
  }

  async reviewDocument() {
    if (!this.hasReviewDocumentButtonTarget || this.reviewDocumentButtonTarget.disabled) return
    const kind = this.previewKind
    const room = this.element.dataset.aiDraftRoomId
    const endpoint = this.element.dataset.aiDraftReviewUrl
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content
    if (!endpoint || !csrf) {
      this.previewFeedbackTarget.textContent = "Secure review unavailable. Nothing sent."
      return
    }
    // Open a blank same-origin tab synchronously from the user's click:
    // browsers may block a popup opened only after the async ACL request.
    // This window never receives source content unless live consent passes.
    const reviewWindow = window.open("about:blank", "_blank")
    if (!reviewWindow) {
      this.previewFeedbackTarget.textContent =
        "Allow a new tab to review this document; your draft is unchanged."
      return
    }
    reviewWindow.opener = null
    reviewWindow.name = "sd_h4_review_" + room
    this.reviewDocumentButtonTarget.disabled = true
    try {
      const markdown = await this.verifiedDocumentText()
      if (kind !== this.previewKind || room !== this.element.dataset.aiDraftRoomId ||
          !this.contextReady || !this.valid(markdown)) {
        throw new Error("Document or permission changed. Review was not opened.")
      }
      // The server does not trust the kind, supplied text or citation IDs:
      // it rebuilds the authorized context and parses the document afresh.
      // A separate tab preserves the original unsent message working copy.
      const form = document.createElement("form")
      form.method = "post"
      form.action = endpoint
      form.target = reviewWindow.name
      form.hidden = true
      for (const [name, value] of [
        ["authenticity_token", csrf],
        ["deliverable[kind]", kind],
        ["deliverable[origin]", "editor"],
        ["deliverable[text]", markdown]
      ]) {
        const field = document.createElement("input")
        field.type = "hidden"
        field.name = name
        field.value = value
        form.append(field)
      }
      document.body.append(form)
      try {
        form.submit()
        this.previewFeedbackTarget.textContent =
          "Review requested in a new tab · working copy unchanged · not sent to chat."
      } finally {
        form.remove()
      }
    } catch (error) {
      reviewWindow.close()
      this.previewFeedbackTarget.textContent = error.message ||
        "Review unavailable; working copy preserved."
    } finally {
      this.syncPreviewActions()
    }
  }

  async copyDocument() {
    if (!this.hasCopyButtonTarget || this.copyButtonTarget.disabled) return
    this.copyButtonTarget.disabled = true
    try {
      const text = await this.verifiedDocumentText()
      if (!navigator.clipboard?.writeText) throw new Error("Clipboard unavailable.")
      await navigator.clipboard.writeText(text)
      this.previewFeedbackTarget.textContent = "Copied reviewed Markdown · Not sent."
    } catch (error) {
      this.previewFeedbackTarget.textContent = error.message || "Copy failed; draft preserved."
    } finally {
      this.syncPreviewActions()
    }
  }

  async exportDocument() {
    if (!this.hasExportButtonTarget || this.exportButtonTarget.disabled) return
    this.exportButtonTarget.disabled = true
    try {
      const text = await this.verifiedDocumentText()
      const name = this.previewKind === "client_brief" ? "client-brief.md" : "client-proposal.md"
      const blob = new Blob([text], { type: "text/markdown;charset=utf-8" })
      const objectUrl = URL.createObjectURL(blob)
      try {
        const anchor = document.createElement("a")
        anchor.href = objectUrl
        anchor.download = name
        anchor.style.display = "none"
        document.body.append(anchor)
        anchor.click()
        anchor.remove()
      } finally {
        window.setTimeout(() => URL.revokeObjectURL(objectUrl), 1000)
      }
      this.previewFeedbackTarget.textContent = "Local Markdown export started · Not sent."
    } catch (error) {
      this.previewFeedbackTarget.textContent = error.message || "Export failed; draft preserved."
    } finally {
      this.syncPreviewActions()
    }
  }

  apply() {
    const proposed = this.editorTarget.value
    if (this.panelTarget.hidden || !this.valid(proposed) ||
      this.sourceText === null || this.bodyTarget.value !== this.sourceText ||
      proposed === this.bodyTarget.value) return

    this.clearManualOverrides()
    const original = this.bodyTarget.value
    const fromGrok = this.hasComparisonTarget && !this.comparisonTarget.hidden
    this.undoRecord = { before: original, after: proposed }
    this.generatedApplied = fromGrok
    this.replaceMessageText(proposed)
    this.sourceText = proposed
    this.editorTouched = false
    if (fromGrok) {
      // Clear the overlay after a reviewed AI edit; compact Undo stays near Send.
      this.panelTarget.hidden = true
      this.syncSheet()
      this.toggleTarget.setAttribute("aria-expanded", "false")
      this.clearComparison()
    }
    this.updateButtons()
    this.setStatus(this.aiText("applied_not_sent"))
    this.bodyTarget.focus()
  }

  undo() {
    const record = this.undoRecord
    if (!record || this.bodyTarget.value !== record.after) return
    this.clearManualOverrides()
    this.undoRecord = null
    this.generatedApplied = false
    this.replaceMessageText(record.before)
    this.sourceText = record.before
    this.editorTarget.value = record.before
    this.editorTouched = false
    this.clearComparison()
    this.resizeEditor()
    this.describeWorkingCopy()
    this.updateButtons()
    this.setStatus(this.aiText("restored_not_sent"))
    this.bodyTarget.focus()
  }

  replaceMessageText(text) {
    this.internalUpdate = true
    this.bodyTarget.value = text
    // Keep existing typing indicator and other listeners in sync.
    this.bodyTarget.dispatchEvent(new Event("input", { bubbles: true }))
    this.internalUpdate = false
  }

  setStatus(message) { this.statusTarget.textContent = message }

  close(event) {
    if (event && ["keydown", "cancel"].includes(event.type)) event.preventDefault()
    // Close and restore focus in the user's click/keyboard event. These
    // sheets are non-modal (show()), so a delayed focus() can interrupt
    // typing in the still-accessible composer during the exit animation.
    // No scheduled callback may steal focus or discard a reopened editor.
    this.finishClose()
  }

  finishClose() {
    this.clearManualOverrides()
    this.clearTranslationTarget()
    this.restoredBriefVisible = false
    this.forgetSavedBrief()
    this.panelTarget.hidden = true
    this.settingsPanelTarget.hidden = true
    this.syncSheet()
    this.toggleTarget.setAttribute("aria-expanded", "false")
    this.editorTarget.value = ""
    this.sourceText = null
    this.editorTouched = false
    this.resultTarget.hidden = true
    this.counterTarget.textContent = ""
    this.clearComparison()
    this.setStatus("")
    if (this.hasProviderCostTarget) {
      this.providerCostTarget.textContent = ""
      this.providerCostTarget.hidden = true
    }
    this.updateButtons()
    const returnTo = this.lastSheetTrigger?.isConnected
      ? this.lastSheetTrigger : this.toggleTarget
    returnTo.focus({preventScroll:true})
    this.lastSheetTrigger = null
  }

  submitEnd(event) {
    if (!event.detail.success) return
    this.clearManualOverrides()
    this.clearTranslationTarget()
    this.restoredBriefVisible = false
    this.forgetSavedBrief()
    this.undoRecord = null
    this.generatedApplied = false
    this.panelTarget.hidden = true
    this.settingsPanelTarget.hidden = true
    this.syncSheet()
    this.toggleTarget.setAttribute("aria-expanded", "false")
    this.editorTarget.value = ""
    this.sourceText = null
    this.editorTouched = false
    this.resultTarget.hidden = true
    this.counterTarget.textContent = ""
    this.clearComparison()
    this.setStatus("")
    this.updateButtons()
    // Canonical message-composer owns focus and all send-side mutations.
  }
}
