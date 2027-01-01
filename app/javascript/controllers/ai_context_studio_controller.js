import { Controller } from "@hotwired/stimulus"
import { clearApplyFeedback, flashApplyFeedback } from "../lib/confirmed_apply_feedback"

// S8/D5 first vertical slice: one browser-side Context Studio for the room.
// Every source is fetched through the consent/DLP inventory, never from the
// ordinary chat DOM. Generated model context is independently validated by
// ai-answer-entry/GenerationOrchestrator; no provider or Send action lives here.
export default class extends Controller {
  static targets = [
    "dialog", "list", "status", "metrics", "scope", "scopeHelp", "saved",
    "name", "search", "author", "from", "to", "more", "apply", "inherit",
    "preset", "notice", "effective", "replyTarget", "board",
    "savedToggle", "savedPanel", "savedCount", "participantLegend",
    "libraryShortcut", "presetAuthor", "presetAuthorWrap",
    "conversationSection", "conversationToggle", "conversationPanel", "conversationCount",
    "summarySection", "summaryToggle", "summaryPanel", "summaryList",
    "summaryStatus", "summaryPrevious", "summaryNext", "summaryRetry",
    "instructionSection", "instructionToggle", "instructionPanel", "instructionStatus",
    "instructionText", "instructionApply", "instructionClear", "instructionRetry"
  ]
  static values = { url: String, summaryUrl: String, roomId: Number, userId: Number,
    roomName: String, copy: Object }

  connect() {
    this.activeScope = "shared"
    this.shared = this.defaultConfig()
    this.overrides = {}
    this.namedSets = []
    this.appliedAnswer = JSON.stringify(this.shared)
    this.appliedAnswerScope = "shared"
    this.appliedBeautify = null
    this.appliedBeautifyScope = null
    this.page = 0
    this.snapshot = null
    this.items = []
    this.loading = false
    this.applying = false
    this.serial = 0
    this.filterTimer = null
    this.summarySerial = 0
    this.summaryResult = null
    this.summaryLoading = false
    this.summaryQuery = ""
    this.summaryReopenAfterRealtime = false
    this.instructionSerial = 0
    this.instructionSnapshot = null
    this.instructionBusy = false
    this.loadLocal()
    this.onOutsidePointer = event => {
      if (!this.hasDialogTarget || !this.dialogTarget.open ||
          this.dialogTarget.contains(event.target) ||
          // The room switch guard must inspect unsaved state before leaving.
          // Exempt only this controller; other outside handlers still run.
          event.target.closest?.(".sd-ai-context-launch, .sd-room-switcher")) return
      this.close()
    }
    this.onEscape = event => {
      if (event.key !== "Escape" || !this.hasDialogTarget || !this.dialogTarget.open) return
      event.preventDefault()
      this.close()
    }
    this.onResize = () => { if (this.hasDialogTarget && this.dialogTarget.open) this.positionPanel() }
    // Native Tab may scroll only part of a grid tile into view. Reveal the
    // actual focused choice inside its own rail without moving the dialog.
    this.onChoiceFocus = event => {
      const choice = event.target.closest?.(".sd-ai-context-studio__scope,.sd-ai-context-studio__preset")
      const rail = choice?.closest(".sd-ai-context-studio__scopes,.sd-ai-context-studio__presets")
      if (!rail || !this.dialogTarget.open) return
      cancelAnimationFrame(this.choiceFocusFrame)
      this.choiceFocusFrame = requestAnimationFrame(() => {
        if (!this.dialogTarget.open || document.activeElement !== choice || !rail.isConnected) return
        const bounds = rail.getBoundingClientRect()
        const rect = choice.getBoundingClientRect()
        const left = bounds.left + rail.clientLeft
        const right = left + rail.clientWidth
        const delta = rect.left < left ? rect.left - left :
          rect.right > right ? rect.right - right : 0
        if (delta) rail.scrollBy({left: delta, behavior: "instant"})
      })
    }
    this.dialogTarget.addEventListener("focusin", this.onChoiceFocus)
    document.addEventListener("pointerdown", this.onOutsidePointer)
    document.addEventListener("keydown", this.onEscape)
    this.onContextChanged = event => {
      this.clearLocalSaveNotice()
      clearApplyFeedback(this.applyTarget)
      this.appliedAnswer = null
      this.appliedBeautify = null
      this.resetInstruction()
      if (!this.hasDialogTarget || !this.dialogTarget.open) return
      // An account signal closes the old review immediately. If the user
      // explicitly reopens before the consent metadata read reports its
      // changed signature, keep that new open intent, NOT its old receipt
      // or text. Re-read page one with the current server permissions.
      const origin = event.detail?.origin
      const wasOpen = this.summarySectionTarget.dataset.open === "true"
      const preserveReopen = origin === "consent-status" &&
        this.summaryReopenAfterRealtime && wasOpen
      this.summaryReopenAfterRealtime = origin === "realtime" &&
        (wasOpen || this.summaryReopenAfterRealtime)
      this.resetSummary()
      this.snapshot = null
      this.items = []
      ++this.serial
      this.loading = false
      this.render()
      if (event.detail?.recovery && navigator.onLine === false) {
        this.statusTarget.textContent = this.copyValue.unavailable
      } else {
        this.loadPage(1)
        if (preserveReopen && navigator.onLine !== false) this.openSummary()
      }
    }
    document.addEventListener("ai-room-context:updated", this.onContextChanged)
    window.addEventListener("resize", this.onResize)
    this.onSummaryCache = () => {
      this.summaryReopenAfterRealtime = false
      this.clearLocalSaveNotice()
      this.setConversationOpen(false)
      this.setSavedOpen(false)
      this.resetSummary()
      this.resetInstruction()
    }
    this.onInstructionSaved = () => this.resetInstruction()
    this.onInstructionVisibility = () => { if (document.hidden) this.resetInstruction() }
    this.element.addEventListener("room-ai-instructions:saved", this.onInstructionSaved)
    document.addEventListener("visibilitychange", this.onInstructionVisibility)
    document.addEventListener("turbo:before-cache", this.onSummaryCache)
  }

  disconnect() {
    this.clearLocalSaveNotice()
    if (this.hasApplyTarget) clearApplyFeedback(this.applyTarget)
    this.dialogTarget.removeEventListener("focusin", this.onChoiceFocus)
    cancelAnimationFrame(this.choiceFocusFrame)
    document.removeEventListener("pointerdown", this.onOutsidePointer)
    document.removeEventListener("keydown", this.onEscape)
    document.removeEventListener("ai-room-context:updated", this.onContextChanged)
    window.removeEventListener("resize", this.onResize)
    document.removeEventListener("turbo:before-cache", this.onSummaryCache)
    this.element.removeEventListener("room-ai-instructions:saved", this.onInstructionSaved)
    document.removeEventListener("visibilitychange", this.onInstructionVisibility)
    this.resetInstruction()
    this.resetSummary()
    clearTimeout(this.filterTimer)
    ++this.serial
    if (this.hasDialogTarget && this.dialogTarget.open) this.dialogTarget.close()
  }

  defaultConfig() {
    return {kind: "all", excluded: [], included: [], authorId: null}
  }

  get key() {
    return "turbo-chat:context-studio:v1:user:" + this.userIdValue +
      ":room:" + this.roomIdValue
  }

  validConfig(value) {
    if (!value || !["all", "last", "author", "single", "custom"].includes(value.kind)) return false
    for (const key of ["excluded", "included"]) {
      if (!Array.isArray(value[key]) || value[key].length > 10000 ||
          !value[key].every(id => Number.isSafeInteger(id) && id > 0)) return false
    }
    return value.authorId == null ||
      (Number.isSafeInteger(value.authorId) && value.authorId > 0)
  }

  loadLocal() {
    // Device drafts and named snapshots are NEVER active provider grants.
    // The initial Answer contract remains server default until explicit Apply.
    try {
      const local = JSON.parse(localStorage.getItem(this.key) || "{}")
      if (this.validConfig(local.drafts?.shared)) this.shared = local.drafts.shared
      if (local.drafts?.overrides && typeof local.drafts.overrides === "object") {
        for (const mode of ["answer", "beautify", "auto_reply", "finalize"]) {
          if (this.validConfig(local.drafts.overrides[mode])) {
            this.overrides[mode] = local.drafts.overrides[mode]
          }
        }
      }
      if (Array.isArray(local.namedSets)) {
        this.namedSets = local.namedSets.filter(row =>
          row && typeof row.name === "string" && row.name.length <= 80 &&
          this.validConfig(row.config)).slice(-30)
      }
      // Explicitly NO re-activation of a saved selection from localStorage.
    } catch (_) { /* Private browsing may not have usable storage. */ }
  }

  persistLocal() {
    try {
      localStorage.setItem(this.key, JSON.stringify({
        drafts: {shared: this.shared, overrides: this.overrides},
        namedSets: this.namedSets
      }))
      return true
    } catch (_) { return false }
  }

  current() {
    return this.activeScope === "shared" ? this.shared :
      (this.overrides[this.activeScope] || this.shared)
  }

  isInherited() {
    return this.activeScope !== "shared" && !this.overrides[this.activeScope]
  }

  editConfig() {
    if (this.activeScope === "shared") return this.shared
    if (!this.overrides[this.activeScope]) {
      this.overrides[this.activeScope] = JSON.parse(JSON.stringify(this.shared))
    }
    return this.overrides[this.activeScope]
  }

  async open(event, {scope, knowledge = false} = {}) {
    event?.preventDefault()
    if (!this.hasDialogTarget || this.dialogTarget.open) return
    // Finalizer uses the existing independent device-draft scope, not a
    // second editor or a live provider grant. Ordinary Context returns to
    // its preceding conversation scope instead of inheriting this navigation.
    if (scope === "finalize") {
      if (this.activeScope !== "finalize") this.previousConversationScope = this.activeScope
      this.activeScope = "finalize"
    } else if (this.activeScope === "finalize") {
      this.activeScope = this.previousConversationScope || "shared"
    }
    this.returnFocus = document.activeElement
    const answer = this.answer()
    if (answer?.planOpen) answer.hidePlan()
    // The user can switch while Plan is already *closing*, not only while
    // planOpen === true. Waiting for any existing motion avoids a race between
    // the disappearing panel and native dialog top-layer activation.
    const transition = answer?.planMotion
    if (transition) {
      try {
        await Promise.race([
          transition.finished.catch(() => {}),
          new Promise(resolve => window.setTimeout(resolve, 280))
        ])
      } catch (_) { /* motion was replaced or canceled */ }
    }
    if (!this.element.isConnected || this.dialogTarget.open) return
    this.setConversationOpen(false)
    this.positionPanel()
    this.dialogTarget.show()
    this.render()
    if (knowledge) {
      const toggle = this.dialogTarget.querySelector('[aria-controls="sd-ai-knowledge-panel"]')
      if (toggle?.getAttribute("aria-expanded") === "false") toggle.click()
      toggle?.focus()
      toggle?.scrollIntoView({block: "center"})
    }
    await this.loadPage(1)
  }

  positionPanel() {
    const room = document.querySelector("#room_container")
    if (!room) return
    const rect = room.getBoundingClientRect(), gutter = 16
    this.dialogTarget.style.setProperty("--sd-ai-room-left",
      Math.round(Math.max(gutter, rect.left + gutter)) + "px")
    this.dialogTarget.style.setProperty("--sd-ai-room-right",
      Math.round(Math.max(gutter, window.innerWidth - rect.right + gutter)) + "px")
  }

  close() {
    this.summaryReopenAfterRealtime = false
    this.resetInstruction()
    this.resetSummary()
    if (this.dialogTarget.open) this.dialogTarget.close()
  }

  closed() {
    this.summaryReopenAfterRealtime = false
    this.clearLocalSaveNotice()
    clearApplyFeedback(this.applyTarget)
    this.setConversationOpen(false)
    this.setSavedOpen(false)
    this.resetInstruction()
    this.resetSummary()
    ++this.serial
    clearTimeout(this.filterTimer)
    this.returnFocus?.focus?.({preventScroll: true})
  }

  setScope(event) {
    this.resetInstruction()
    this.activeScope = event.currentTarget.dataset.scope
    this.noticeTarget.textContent = ""
    this.render()
  }

  inherit() {
    if (this.activeScope === "shared") return
    delete this.overrides[this.activeScope]
    this.persistLocal()
    this.render()
    this.noticeTarget.textContent = this.copyValue.inherited
  }

  preset(event) {
    const name = event.currentTarget.dataset.preset
    // Resolve a requested preset without mutating the current draft or
    // creating an inherited-scope override until the request is valid.
    const next = this.defaultConfig()
    if (name === "last") {
      const id = this.snapshot?.latest_incoming_id ||
        (this.snapshot && this.items.find(row => row.incoming)?.id)
      if (!Number.isSafeInteger(id) || id <= 0) {
        this.noticeTarget.textContent = this.copyValue.noIncoming
        return
      }
      next.kind = "last"
      next.included = [id]
    } else if (name === "author") {
      const people = this.snapshot?.participants || []
      const chosen = [Number(this.presetAuthorTarget.value),
        Number(this.authorTarget.value), people.find(person => !person.own)?.id,
        people[0]?.id].find(id => people.some(person => person.id === id))
      if (!chosen) {
        this.noticeTarget.textContent = this.copyValue.chooseAuthor
        return
      }
      next.kind = "author"
      next.authorId = chosen
    } else if (name === "custom") {
      // Starting manual mode retains the visible selection instead of
      // unexpectedly clearing every switch. Later pages remain opt-in.
      next.kind = "custom"
      next.included = this.items.filter(row => this.selected(row)).map(row => row.id)
    } else if (name !== "all") {
      return
    }
    Object.assign(this.editConfig(), next)
    this.persistLocal()
    this.render()
  }

  presetAuthorChanged(event) {
    const chosen = Number(event.currentTarget.value)
    if (!this.snapshot?.participants?.some(person => person.id === chosen)) return
    const cfg = this.editConfig()
    cfg.kind = "author"
    cfg.authorId = chosen
    cfg.included = []
    cfg.excluded = []
    this.persistLocal()
    this.render()
  }

  sole(event) {
    const id = Number(event.currentTarget.dataset.id)
    const cfg = this.editConfig()
    cfg.kind = "single"
    cfg.included = [id]
    cfg.excluded = []
    this.persistLocal()
    this.render()
  }

  toggle(event) {
    const id = Number(event.currentTarget.dataset.id)
    const enabled = event.currentTarget.getAttribute("aria-checked") === "true"
    const cfg = this.editConfig()
    if (cfg.kind !== "all" && cfg.kind !== "custom") {
      cfg.included = cfg.kind === "single" || cfg.kind === "last" ?
        [...cfg.included] : this.items.filter(item => this.selected(item, cfg)).map(item => item.id)
      cfg.kind = "custom"
      cfg.excluded = []
    }
    if (cfg.kind === "all") {
      cfg.excluded = enabled ? [...new Set([...cfg.excluded, id])] :
        cfg.excluded.filter(value => value !== id)
    } else {
      cfg.included = enabled ? cfg.included.filter(value => value !== id) :
        [...new Set([...cfg.included, id])]
    }
    this.persistLocal()
    this.render()
  }

  selected(row, cfg = this.current()) {
    if (cfg.kind === "all") return !cfg.excluded.includes(row.id)
    if (cfg.kind === "author") return row.author_id === cfg.authorId
    if (cfg.kind === "last" || cfg.kind === "single") {
      return cfg.included.includes(row.id)
    }
    return cfg.included.includes(row.id)
  }

  filterChanged() {
    this.resetSummary()
    clearTimeout(this.filterTimer)
    this.filterTimer = setTimeout(() => void this.loadPage(1), 280)
  }

  async loadMore() {
    if (!this.loading && this.snapshot?.has_more) await this.loadPage(this.page + 1)
  }

  async loadPage(page) {
    if (!this.dialogTarget.open || this.loading && page > 1) return
    const serial = ++this.serial
    this.loading = true
    this.statusTarget.textContent = this.copyValue.loading
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content
    try {
      if (!csrf) throw new Error("csrf")
      const body = {page: String(page), q: this.searchTarget.value.trim(),
        author_id: this.authorTarget.value || null,
        from: this.fromTarget.value || null, to: this.toTarget.value || null}
      const res = await fetch(this.urlValue, {
        method: "POST", credentials: "same-origin", cache: "no-store",
        headers: {"Content-Type": "application/json", Accept: "application/json",
          "X-CSRF-Token": csrf}, body: JSON.stringify(body)
      })
      const data = await res.json().catch(() => ({}))
      if (serial !== this.serial || !this.dialogTarget.open) return
      if (!res.ok || data.version !== 1 || !Array.isArray(data.messages) ||
          data.model_receives_full_history !== false) throw new Error("denied")
      if (page > 1 && this.snapshot &&
          (this.snapshot.snapshot_fingerprint !== data.snapshot_fingerprint ||
           this.snapshot.room_id !== data.room_id)) throw new Error("changed")
      this.page = page
      this.snapshot = data
      if (page === 1) {
        this.items = []
        this.loadAuthors(data.participants)
      }
      this.items.push(...data.messages)
      this.render()
      this.statusTarget.textContent = this.copyValue.ready
    } catch (_) {
      if (serial !== this.serial || !this.dialogTarget.open) return
      // Never continue displaying a stale snapshot after consent or DLP failure.
      this.resetSummary()
      this.snapshot = null
      this.items = []
      this.render()
      this.statusTarget.textContent = this.copyValue.unavailable
    } finally {
      if (serial === this.serial) {
        this.loading = false
        this.applyTarget.disabled = !this.snapshot || this.applying
      }
    }
  }

  quickBeautify() {
    return this.application.getControllerForElementAndIdentifier(this.element, "quick-beautify")
  }

  get instructionOpened() {
    return this.hasInstructionSectionTarget && this.dialogTarget.open &&
      this.instructionSectionTarget.dataset.open === "true"
  }

  resetInstruction() {
    ++this.instructionSerial
    this.instructionSnapshot = null
    this.instructionBusy = false
    if (!this.hasInstructionSectionTarget) return
    this.instructionSectionTarget.dataset.open = "false"
    this.instructionToggleTarget.setAttribute("aria-expanded", "false")
    this.instructionPanelTarget.inert = true
    this.instructionTextTarget.textContent = ""
    this.instructionTextTarget.hidden = true
    this.instructionStatusTarget.textContent = ""
    this.instructionApplyTarget.disabled = true
    this.instructionClearTarget.disabled = true
    this.instructionRetryTarget.hidden = true
  }

  toggleInstruction() {
    if (this.instructionOpened) { this.resetInstruction(); return }
    if (!this.dialogTarget.open) return
    this.instructionSectionTarget.dataset.open = "true"
    this.instructionToggleTarget.setAttribute("aria-expanded", "true")
    this.instructionPanelTarget.inert = false
    void this.loadInstruction()
  }

  instructionCanApply(quick = this.quickBeautify()) {
    return Boolean(["shared", "beautify"].includes(this.activeScope) && quick?.canSelectKnowledge())
  }

  renderInstruction() {
    if (!this.instructionOpened) return
    const quick = this.quickBeautify(), saved = this.instructionSnapshot
    const selected = quick?.beautifyInstructionRevision
    const enabled = this.instructionCanApply(quick)
    const present = Boolean(saved?.text.trim())
    const withinLimit = present && Array.from(saved.text).length <= 1200 &&
      new TextEncoder().encode(saved.text).length <= 4800
    const copy = this.copyValue
    this.instructionTextTarget.hidden = !present
    this.instructionTextTarget.textContent = present ? saved.text : ""
    this.instructionApplyTarget.disabled = this.instructionBusy || !enabled ||
      !withinLimit || saved.revision === selected
    this.instructionClearTarget.disabled = this.instructionBusy ||
      !quick?.canChangeRequestOverrides() || !["shared", "beautify"].includes(this.activeScope) ||
      selected == null
    this.instructionRetryTarget.hidden = this.instructionBusy || Boolean(saved)
    if (this.instructionBusy) return
    const state = !saved ? copy.instructionUnavailable :
      !present ? copy.instructionEmpty :
      !withinLimit ? copy.instructionLimit :
      selected === saved.revision ? copy.instructionSelected :
      selected != null ? copy.instructionStale : copy.instructionAvailable
    const version = saved?.revision ? copy.instructionVersion.replace("{revision}", String(saved.revision)) + " · " : ""
    const selectedVersion = selected != null && selected !== saved?.revision ?
      " · " + copy.instructionPrevious.replace("{revision}", String(selected)) : ""
    this.instructionStatusTarget.textContent = version + state + selectedVersion +
      (!enabled ? " · " + copy.beautifyUnavailable : "")
  }

  async loadInstruction() {
    if (!this.instructionOpened || this.instructionBusy) return
    const serial = ++this.instructionSerial
    this.instructionSnapshot = null
    this.instructionBusy = true
    this.instructionStatusTarget.textContent = this.copyValue.instructionLoading
    this.renderInstruction()
    const saved = await this.answer()?.currentInstructionForPlan()
    if (!this.instructionOpened || serial !== this.instructionSerial || !this.element.isConnected) return
    this.instructionSnapshot = saved || null
    this.instructionBusy = false
    this.renderInstruction()
  }

  async applyInstruction() {
    const quick = this.quickBeautify(), saved = this.instructionSnapshot
    if (!this.instructionOpened || this.instructionBusy || !saved || !this.instructionCanApply(quick)) return
    const serial = ++this.instructionSerial
    const accept = () => this.instructionOpened && this.element.isConnected &&
      this.instructionSerial === serial && this.instructionSnapshot === saved &&
      this.instructionCanApply(quick)
    this.instructionBusy = true
    this.instructionStatusTarget.textContent = this.copyValue.instructionChecking
    this.renderInstruction()
    const ok = await quick.applyInstructionSelection(saved.revision, saved.text, accept)
    if (!this.instructionOpened || this.instructionSerial !== serial || !this.element.isConnected) return
    this.instructionBusy = false
    if (!ok) {
      this.instructionSnapshot = null
      this.renderInstruction()
      this.instructionStatusTarget.textContent = this.copyValue.instructionFailed
      this.instructionRetryTarget.focus()
      return
    }
    this.renderInstruction()
    this.instructionClearTarget.focus()
  }

  clearInstruction() {
    if (!this.instructionOpened || this.instructionBusy ||
        !["shared", "beautify"].includes(this.activeScope) ||
        !this.quickBeautify()?.setInstructionRevision(null)) return
    this.renderInstruction()
    if (!this.instructionApplyTarget.disabled) this.instructionApplyTarget.focus()
    else this.instructionToggleTarget.focus()
  }

  toggleConversation() {
    this.setConversationOpen(this.conversationSectionTarget.dataset.open !== "true")
  }

  setConversationOpen(open) {
    if (!this.hasConversationSectionTarget) return
    if (!open && this.dialogTarget.open &&
        this.conversationPanelTarget.contains(document.activeElement)) {
      this.conversationToggleTarget.focus({preventScroll: true})
    }
    this.conversationSectionTarget.dataset.open = String(open)
    this.conversationToggleTarget.setAttribute("aria-expanded", String(open))
    this.conversationPanelTarget.inert = !open
  }

  resetSummary() {
    ++this.summarySerial
    this.summaryAbort?.abort()
    this.summaryAbort = null
    this.summaryResult = null
    this.summaryLoading = false
    this.summaryQuery = ""
    if (!this.hasSummarySectionTarget) return
    this.summarySectionTarget.dataset.open = "false"
    this.summaryToggleTarget.setAttribute("aria-expanded", "false")
    this.summaryPanelTarget.inert = true
    this.summaryListTarget.replaceChildren()
    this.summaryStatusTarget.textContent = ""
    this.summaryPreviousTarget.disabled = true
    this.summaryNextTarget.disabled = true
    this.summaryRetryTarget.hidden = true
  }

  toggleSummary() {
    if (this.summarySectionTarget.dataset.open === "true") {
      this.summaryReopenAfterRealtime = false
      this.resetSummary()
      return
    }
    this.openSummary()
  }

  openSummary() {
    if (!this.dialogTarget.open) return
    this.summarySectionTarget.dataset.open = "true"
    this.summaryToggleTarget.setAttribute("aria-expanded", "true")
    this.summaryPanelTarget.inert = false
    this.summaryQuery = this.searchTarget.value.trim()
    void this.loadSummary(1)
  }

  summaryPrevious() {
    if (!this.summaryLoading && this.summaryResult?.page > 1) {
      void this.loadSummary(this.summaryResult.page - 1)
    }
  }

  summaryNext() {
    if (!this.summaryLoading && this.summaryResult?.has_more) {
      void this.loadSummary(this.summaryResult.page + 1)
    }
  }

  summaryRetry() {
    if (!this.summaryLoading) void this.loadSummary(1)
  }

  async loadSummary(page) {
    if (!this.dialogTarget.open || this.summarySectionTarget.dataset.open !== "true" ||
        this.summaryLoading) return
    const serial = ++this.summarySerial
    const token = page === 1 && !this.summaryResult ? null : this.summaryResult?.review_token
    this.summaryLoading = true
    this.summaryListTarget.replaceChildren()
    this.summaryPreviousTarget.disabled = true
    this.summaryNextTarget.disabled = true
    this.summaryRetryTarget.hidden = true
    this.summaryStatusTarget.textContent = this.copyValue.summaryLoading
    const abort = new AbortController()
    this.summaryAbort = abort
    try {
      const csrf = document.querySelector('meta[name="csrf-token"]')?.content
      if (!csrf) throw new Error("csrf")
      const preview = {page, query: this.summaryQuery}
      if (token) preview.token = token
      const res = await fetch(this.summaryUrlValue, {
        method: "POST", credentials: "same-origin", cache: "no-store",
        headers: {"Content-Type": "application/json", Accept: "application/json",
          "X-CSRF-Token": csrf}, body: JSON.stringify({preview}), signal: abort.signal
      })
      const data = await res.json().catch(() => ({}))
      if (serial !== this.summarySerial || !this.dialogTarget.open) return
      if (!res.ok || !this.validSummary(data, page, token)) throw new Error("denied")
      this.summaryResult = data
      this.renderSummary()
    } catch (_) {
      if (serial !== this.summarySerial || !this.dialogTarget.open) return
      this.summaryResult = null
      this.summaryListTarget.replaceChildren()
      this.summaryStatusTarget.textContent = this.copyValue.summaryUnavailable
      this.summaryRetryTarget.hidden = false
    } finally {
      if (serial === this.summarySerial) {
        this.summaryLoading = false
        this.summaryAbort = null
        this.summaryPreviousTarget.disabled = !(this.summaryResult?.page > 1)
        this.summaryNextTarget.disabled = !this.summaryResult?.has_more
      }
    }
  }

  validSummary(data, page, token) {
    if (!data || data.version !== 1 || data.state !== "local_extractive_review_not_ai" ||
        data.provider_called !== false || data.budget_reserved !== false ||
        data.message_sent !== false || data.coverage?.full_history_covered !== false ||
        data.page !== page || !Number.isSafeInteger(data.total_pages) ||
        data.total_pages < page || data.has_more !== (page < data.total_pages) ||
        typeof data.review_token !== "string" || !data.review_token.length ||
        data.review_token.length > 4096 || (token && token !== data.review_token) ||
        !Array.isArray(data.sources) || data.sources.length > 8) return false
    const counts = ["eligible_sources", "excluded_messages", "represented_sources",
      "omitted_eligible_sources", "truncated_sources", "rendered_characters"]
    if (!counts.every(key => Number.isSafeInteger(data.coverage[key]) &&
        data.coverage[key] >= 0) || data.coverage.rendered_characters > 2400 ||
        data.coverage.represented_sources !== data.sources.length) return false
    return data.sources.every(row => {
      if (!Number.isSafeInteger(row.id) || row.id <= 0 || row.ref !== "M" + row.id ||
          typeof row.speaker !== "string" || !/^(you|participant_[1-9]\d*)$/.test(row.speaker) ||
          typeof row.text !== "string" || Array.from(row.text).length > 2400 ||
          typeof row.truncated !== "boolean" ||
          !Number.isSafeInteger(row.source_characters) || row.source_characters <= 0 ||
          !Array.isArray(row.source_spans) || !row.source_spans.length ||
          !row.source_spans.every((span, index) => Array.isArray(span) &&
            span.length === 2 && span.every(Number.isSafeInteger) &&
            span[0] >= 0 && span[0] < span[1] && span[1] <= row.source_characters &&
            (!index || span[0] > row.source_spans[index - 1][1])) ||
          typeof row.url !== "string") return false
      return row.url === "/rooms/" + this.roomIdValue + "?focus=" + row.id
    })
  }

  renderSummary() {
    const data = this.summaryResult
    const c = data.coverage
    this.summaryStatusTarget.textContent = this.copyValue.summaryCounts
      .replace("{page}", String(data.page)).replace("{pages}", String(data.total_pages))
      .replace("{shown}", String(c.represented_sources))
      .replace("{omitted}", String(c.omitted_eligible_sources))
      .replace("{excluded}", String(c.excluded_messages))
      .replace("{truncated}", String(c.truncated_sources))
    for (const row of data.sources) {
      const card = this.el("article", "sd-ai-context-message" +
        (row.speaker === "you" ? " sd-ai-context-message--own" : ""))
      const head = this.el("div", "sd-ai-context-message__head")
      const number = Number(row.speaker?.split("_")[1])
      const person = this.snapshot?.participants?.find(p =>
        row.speaker === "you" ? p.own : p.participant_no === number)
      let avatar = this.el("span", "sd-ai-context-message__avatar",
        person?.name?.trim()?.charAt(0)?.toUpperCase() || "?")
      if (typeof person?.avatar_url === "string" && /^\/(?!\/)/.test(person.avatar_url)) {
        avatar = this.el("img", "sd-ai-context-message__avatar")
        avatar.src = person.avatar_url
        avatar.alt = ""
        avatar.loading = "lazy"
      }
      const link = this.el("a", "sd-ai-context-summary__link", row.ref)
      link.href = row.url
      link.target = "_blank"
      link.rel = "noopener noreferrer"
      link.setAttribute("aria-label", this.copyValue.summaryOriginal.replace("{id}", row.ref))
      head.append(avatar, this.el("strong", "", person?.name || this.copyValue.member), link)
      if (row.truncated) head.append(this.el("span", "", this.copyValue.summaryTruncated))
      // Same selection model as the ordinary inventory. Start with Only
      // this, then add/remove IDs across blocks without saving excerpt text.
      const solo = this.el("button", "sd-ai-context-message__solo", this.copyValue.solo)
      solo.type = "button"
      solo.dataset.id = row.id
      solo.setAttribute("aria-label", this.copyValue.onlyThis.replace("{id}", String(row.id)))
      solo.addEventListener("click", event => this.sole(event))
      const toggle = this.el("button", "sd-ai-context-message__switch")
      toggle.type = "button"
      toggle.dataset.id = row.id
      toggle.setAttribute("role", "switch")
      toggle.setAttribute("aria-label", this.copyValue.toggle.replace("{id}", String(row.id)))
      toggle.addEventListener("click", event => this.toggle(event))
      head.append(solo, toggle)
      card.append(head, this.el("p", "sd-ai-context-message__text", row.text))
      this.summaryListTarget.append(card)
    }
    if (!data.sources.length) {
      this.summaryListTarget.append(this.el("p", "sd-ai-context-empty", this.copyValue.summaryEmpty))
    }
    this.syncSummarySelection()
  }

  syncSummarySelection() {
    if (!this.hasSummaryListTarget) return
    const cfg = this.current()
    const explicit = ["single", "custom", "last"].includes(cfg.kind)
    for (const button of this.summaryListTarget.querySelectorAll(".sd-ai-context-message__switch")) {
      button.hidden = !explicit
      const on = explicit && cfg.included.includes(Number(button.dataset.id))
      button.setAttribute("aria-checked", String(on))
      button.textContent = on ? this.copyValue.on : this.copyValue.off
    }
  }

  loadAuthors(people) {
    if (!Array.isArray(people)) return
    const viewChosen = this.authorTarget.value
    const presetChosen = this.current().authorId ||
      Number(this.presetAuthorTarget.value) ||
      people.find(person => !person.own)?.id || people[0]?.id
    this.authorTarget.replaceChildren(new Option(this.copyValue.allAuthors, ""))
    this.presetAuthorTarget.replaceChildren(
      new Option(this.copyValue.chooseSelectedAuthor, ""))
    for (const person of people) {
      if (!Number.isSafeInteger(person.id)) continue
      const makeOption = () => {
        const option = new Option(person.name, String(person.id))
        if (typeof person.avatar_url === "string" &&
            /^\/(?!\/)/.test(person.avatar_url)) option.dataset.avatarUrl = person.avatar_url
        option.dataset.avatarInitial = person.name?.trim()?.charAt(0)?.toUpperCase() || "?"
        return option
      }
      this.authorTarget.add(makeOption())
      this.presetAuthorTarget.add(makeOption())
    }
    this.authorTarget.value = viewChosen
    this.presetAuthorTarget.value = presetChosen ? String(presetChosen) : ""
    // Rebuild options even when participant count is unchanged: names/avatars can change.
    this.authorTarget.dispatchEvent(new Event("ui-select:rebuild"))
    this.presetAuthorTarget.dispatchEvent(new Event("ui-select:rebuild"))
  }

  el(tag, cls = "", value = "") {
    const node = document.createElement(tag)
    if (cls) node.className = cls
    node.textContent = value
    return node
  }

  scopeLabel(mode) {
    return {
      shared: this.copyValue.allModes, answer: this.copyValue.modeAnswer,
      beautify: this.copyValue.modeBeautify,
      auto_reply: this.copyValue.modeAuto, finalize: this.copyValue.modeFinalize
    }[mode] || mode
  }

  scopeConfig(mode) {
    return mode === "shared" ? this.shared : (this.overrides[mode] || this.shared)
  }

  eligibleCount(cfg) {
    if (!this.snapshot) return 0
    if (cfg.kind === "all") {
      return Math.max(0, this.snapshot.eligible_total - cfg.excluded.length)
    }
    if (cfg.kind === "author") {
      return this.snapshot.participants.find(person =>
        person.id === cfg.authorId)?.eligible_count || 0
    }
    return cfg.included.length
  }

  sourceReference(row) {
    return row && Number.isSafeInteger(row.participant_no) &&
      Number.isSafeInteger(row.participant_message_no) ?
      "P" + row.participant_no + "." + row.participant_message_no :
      "M" + row?.id
  }

  participantLabel(id) {
    return this.snapshot?.participants?.find(person =>
      person.id === Number(id))?.name || this.copyValue.member
  }

  selectionText(cfg) {
    const number = this.eligibleCount(cfg)
    if (cfg.kind === "all" && !cfg.excluded.length) {
      return this.copyValue.defaultName + " · " + number
    }
    if (cfg.kind === "all") {
      return this.copyValue.exceptName.replace("{count}", String(cfg.excluded.length)) +
        " · " + number
    }
    if (cfg.kind === "author") {
      return this.participantLabel(cfg.authorId) + " · " + number
    }
    if (cfg.kind === "last") return this.copyValue.latestName
    return this.copyValue.messagesName.replace("{count}", String(number))
  }

  memberSummary(cfg) {
    if (cfg.kind === "author") return this.participantLabel(cfg.authorId)
    if (cfg.kind === "all") return this.copyValue.allAuthors
    const current = this.items.filter(row => this.selected(row, cfg))
    const names = [...new Set(current.map(row => this.participantLabel(row.author_id)))]
    return names.length ? names.join(", ") : this.copyValue.selectedUsersUnknown
  }

  answerApplied() {
    if (!this.snapshot) return false
    const actualMode = this.overrides.answer ? "answer" : "shared"
    return this.appliedAnswerScope === actualMode &&
      this.appliedAnswer === JSON.stringify(this.scopeConfig(actualMode))
  }

  beautifyApplied() {
    const scope = this.overrides.beautify ? "beautify" : "shared"
    const quick = this.application.getControllerForElementAndIdentifier(this.element, "quick-beautify")
    return Boolean(quick?.usesContext() && this.snapshot && this.appliedBeautifyScope === scope &&
      this.appliedBeautify === JSON.stringify(this.scopeConfig(scope)))
  }

  statusFor(mode) {
    if (mode === "beautify") return this.beautifyApplied() ? this.copyValue.applied : this.copyValue.needsApply
    if (mode === "auto_reply") return this.copyValue.scopeAutoNote
    if (mode === "finalize") return this.copyValue.scopeFinalizerNote
    const override = mode !== "shared" && Boolean(this.overrides[mode])
    if (mode === "answer" || (mode === "shared" && !this.overrides.answer)) {
      if (this.answerApplied()) return this.copyValue.applied
      return this.copyValue.needsApply
    }
    if (mode === "shared") return this.copyValue.localDraft
    return override ? this.copyValue.ownDraft : this.copyValue.inheritsDraft
  }

  renderBoard() {
    if (!this.hasBoardTarget) return
    this.boardTarget.replaceChildren()
    const modes = ["shared", "answer", "beautify", "auto_reply", "finalize"]
    for (const mode of modes) {
      const cfg = this.scopeConfig(mode)
      const isOverride = mode !== "shared" && Boolean(this.overrides[mode])
      const row = this.el("div", "sd-ai-context-board__row")
      row.dataset.mode = mode
      row.dataset.active = String(mode === this.activeScope)
      row.dataset.override = String(isOverride)
      const icon = this.scopeTargets.find(button =>
        button.dataset.scope === mode)?.querySelector("svg")?.cloneNode(true)
      if (icon) row.append(icon)
      const name = this.el("div", "sd-ai-context-board__name")
      name.append(this.el("strong", "", this.scopeLabel(mode)))
      name.append(this.el("small", "", mode === "shared" ?
        this.copyValue.baseScope : mode === "answer" ?
        (isOverride ? this.copyValue.own : this.copyValue.inheritedShort) :
        this.copyValue.localDraft))
      const description = this.el("div", "sd-ai-context-board__selection",
        mode === "auto_reply" || mode === "finalize" ? "—" : this.selectionText(cfg))
      const state = this.el("span", "sd-ai-context-board__state", this.statusFor(mode))
      state.dataset.state = mode === "beautify" ? (this.beautifyApplied() ? "applied" : "draft") : mode === "answer" ||
        (mode === "shared" && !this.overrides.answer) ?
          (this.answerApplied() ? "applied" : "draft") : "local"
      row.append(name, description, state)
      this.boardTarget.append(row)
    }
  }

  renderParticipantLegend() {
    this.participantLegendTarget.replaceChildren()
    for (const person of this.snapshot?.participants || []) {
      const badge = this.el("span", "sd-ai-context-participant")
      let avatar = this.el("span", "sd-ai-context-participant-avatar",
        person.name?.trim()?.charAt(0)?.toUpperCase() || "?")
      if (typeof person.avatar_url === "string" && /^\/(?!\/)/.test(person.avatar_url)) {
        avatar = this.el("img", "sd-ai-context-participant-avatar")
        avatar.src = person.avatar_url
        avatar.alt = ""
        avatar.loading = "lazy"
      }
      badge.append(avatar, document.createTextNode(
        "P" + person.participant_no + " · " + person.name +
        " · " + person.eligible_count))
      this.participantLegendTarget.append(badge)
    }
  }

  showSaved() {
    this.openSaved()
    // This jump exposes an immediately actionable accordion control.
    // Do not move that pointer target after the shortcut has returned.
    // The existing disclosure transition remains independent of navigation.
    const body = this.savedToggleTarget.closest(".sd-ai-context-studio__body")
    if (body) {
      const target = this.savedToggleTarget.getBoundingClientRect()
      const viewport = body.getBoundingClientRect()
      body.scrollTo({
        top: body.scrollTop + target.top - viewport.top -
          (body.clientHeight - target.height) / 2,
        behavior: "instant"
      })
    }
    this.savedToggleTarget.focus({preventScroll: true})
  }

  toggleSaved() {
    const section = this.savedToggleTarget.closest(".sd-ai-context-studio__saved")
    const opening = section.dataset.open !== "true"
    this.setSavedOpen(opening)
    if (!opening) this.libraryShortcutTarget.focus({preventScroll: true})
  }

  automaticName(scope, cfg) {
    return (this.roomNameValue + " · " + this.scopeLabel(scope) + " · " +
      this.selectionText(cfg)).slice(0, 80)
  }

  captureSet({automatic = true, applied = false} = {}) {
    if (!this.snapshot) return false
    const scope = this.activeScope
    const cfg = JSON.parse(JSON.stringify(this.current()))
    const stamp = new Date().toISOString()
    const name = automatic ?
      this.automaticName(scope, cfg) :
      (this.nameTarget.value.trim() || this.automaticName(scope, cfg)).slice(0, 80)
    const existing = automatic ? this.namedSets.find(row =>
      row.scope === scope && row.automatic &&
      JSON.stringify(row.config) === JSON.stringify(cfg)) : null
    if (existing) {
      Object.assign(existing, {name, date: stamp,
        snapshot_fingerprint: this.snapshot.snapshot_fingerprint,
        applied, count: this.eligibleCount(cfg), people: this.memberSummary(cfg)})
    } else {
      if (this.namedSets.length >= 30) {
        const oldestAuto = this.namedSets.findIndex(row => row.automatic)
        if (oldestAuto < 0) return false
        this.namedSets.splice(oldestAuto, 1)
      }
      this.namedSets.push({scope, name, config: cfg,
        date: stamp, automatic, applied,
        snapshot_fingerprint: this.snapshot.snapshot_fingerprint,
        count: this.eligibleCount(cfg), people: this.memberSummary(cfg)})
    }
    const persisted = this.persistLocal()
    this.renderSaved()
    return persisted
  }

  render() {
    this.clearLocalSaveNotice()
    clearApplyFeedback(this.applyTarget)
    if (!this.hasDialogTarget) return
    const cfg = this.current()
    for (const button of this.scopeTargets) {
      const mode = button.dataset.scope
      const override = mode !== "shared" && Boolean(this.overrides[mode])
      button.setAttribute("aria-pressed", String(this.activeScope === mode))
      button.dataset.custom = String(override)
      const label = button.querySelector("[data-scope-state]")
      if (label) label.textContent = mode === "shared" ?
        this.copyValue.baseScope : (override ?
          this.copyValue.own : this.copyValue.inheritedShort)
      const note = button.querySelector("[data-scope-note]")
      if (note) note.textContent = mode === "shared" ?
        this.copyValue.scopeSharedNote : mode === "answer" ?
          this.copyValue.scopeAnswerNote : mode === "beautify" ?
          this.copyValue.scopeBeautifyNote : mode === "auto_reply" ?
          this.copyValue.scopeAutoNote : this.copyValue.scopeFinalizerNote
    }
    for (const button of this.presetTargets) {
      const name = button.dataset.preset
      const selected = cfg.kind === name ||
        (name === "custom" && cfg.kind === "all" && cfg.excluded.length > 0) ||
        (name === "custom" && cfg.kind === "single")
      button.setAttribute("aria-pressed", String(selected))
    }
    this.inheritTarget.hidden = this.activeScope === "shared" || this.isInherited()
    this.presetAuthorWrapTarget.hidden = cfg.kind !== "author"
    if (cfg.kind === "author" && cfg.authorId) {
      this.presetAuthorTarget.value = String(cfg.authorId)
      this.presetAuthorTarget.dispatchEvent(new Event("ui-select:sync"))
    }
    this.scopeHelpTarget.textContent = this.activeScope === "shared" ?
      this.copyValue.sharedScope : (this.isInherited() ?
        this.copyValue.inheritedScope : this.copyValue.personalScope)
    const liveScope = ["shared", "answer", "beautify"].includes(this.activeScope)
    this.effectiveTarget.textContent = this.scopeLabel(this.activeScope) + " · " +
      (liveScope ? this.selectionText(cfg) + " · " + this.memberSummary(cfg) + " · " : "") +
      this.statusFor(this.activeScope)
    this.renderBoard()
    this.listTarget.replaceChildren()
    const people = new Map((this.snapshot?.participants || []).map(row =>
      [row.id, row]))
    const lastIncoming = this.items.find(row => row.incoming && this.selected(row, cfg))
    this.replyTargetTarget.textContent = this.activeScope === "beautify" ? this.copyValue.draftNoTarget : lastIncoming ?
      this.copyValue.targetPreview.replace("{id}", this.sourceReference(lastIncoming)) :
      this.copyValue.targetUnknown
    for (const row of this.items) {
      const on = this.selected(row, cfg)
      const card = this.el("article", "sd-ai-context-message" +
        (row.incoming ? "" : " sd-ai-context-message--own") +
        (on ? "" : " sd-ai-context-message--excluded"))
      const head = this.el("div", "sd-ai-context-message__head")
      const person = people.get(row.author_id)
      const initial = person?.name?.slice(0, 1)?.toUpperCase() || "?"
      let avatar = this.el("span", "sd-ai-context-message__avatar", initial)
      if (typeof person?.avatar_url === "string" && person.avatar_url.startsWith("/")) {
        avatar = this.el("img", "sd-ai-context-message__avatar")
        avatar.src = person.avatar_url
        avatar.alt = ""
        avatar.loading = "lazy"
      }
      head.append(avatar)
      head.append(this.el("strong", "", person?.name || this.copyValue.member))
      head.append(this.el("span", "sd-ai-context-message__ref", this.sourceReference(row)))
      head.append(this.el("time", "",
        new Date(row.created_at).toLocaleString(document.documentElement.lang || undefined,
          {dateStyle: "short", timeStyle: "short"})))
      const toggle = this.el("button", "sd-ai-context-message__switch",
        on ? this.copyValue.on : this.copyValue.off)
      toggle.type = "button"
      toggle.dataset.id = row.id
      toggle.setAttribute("role", "switch")
      toggle.setAttribute("aria-checked", String(on))
      toggle.setAttribute("aria-label",
        this.copyValue.toggle.replace("{id}", String(row.id)))
      toggle.addEventListener("click", event => this.toggle(event))
      const solo = this.el("button", "sd-ai-context-message__solo", this.copyValue.solo)
      solo.type = "button"
      solo.dataset.id = row.id
      solo.setAttribute("aria-label",
        this.copyValue.onlyThis.replace("{id}", String(row.id)))
      solo.addEventListener("click", event => this.sole(event))
      head.append(solo, toggle)
      card.append(head, this.el("p", "sd-ai-context-message__text", row.text))
      this.listTarget.append(card)
    }
    if (!this.items.length) {
      this.listTarget.append(this.el("p", "sd-ai-context-empty",
        this.snapshot ? this.copyValue.empty : this.copyValue.loading))
    }
    const values = {
      eligible: this.snapshot?.eligible_total ?? "—",
      found: this.snapshot?.filtered_total ?? "—",
      shown: this.items.length,
      selected: !liveScope ? "—" : this.snapshot ? this.eligibleCount(cfg) : "—"
    }
    for (const [name, value] of Object.entries(values)) {
      const target = this.metricsTarget.querySelector('[data-metric="' + name + '"]')
      if (target) target.textContent = String(value)
    }
    this.conversationCountTarget.textContent = String(values.selected)
    this.renderParticipantLegend()
    this.moreTarget.hidden = !this.snapshot?.has_more
    this.applyTarget.disabled = !this.snapshot || this.loading || this.applying
    this.syncSummarySelection()
    this.renderSaved()
  }

  defaultName() {
    return this.roomNameValue + " · " +
      new Date().toLocaleString(document.documentElement.lang || undefined,
        {dateStyle: "short", timeStyle: "short"})
  }

  clearLocalSaveNotice() {
    if (this.hasNoticeTarget && this.noticeTarget.querySelector(".sd-ai-context-local-save")) {
      this.noticeTarget.textContent = ""
    }
  }

  showLocalSaveNotice(label) {
    const chip = this.el("span", "sd-ai-context-local-save")
    const icon = this.applyTarget.querySelector(".sd-icon")?.cloneNode(true)
    if (icon) chip.append(icon)
    chip.append(document.createTextNode(label))
    this.noticeTarget.replaceChildren(chip)
  }

  saveSet() {
    if (!this.captureSet({automatic: false, applied: false})) {
      this.noticeTarget.textContent = this.copyValue.storageFailed
      return
    }
    this.nameTarget.value = ""
    this.showLocalSaveNotice(this.copyValue.localSaved)
  }

  openSaved() {
    this.setSavedOpen(true)
  }

  setSavedOpen(open) {
    const section = this.savedToggleTarget.closest(".sd-ai-context-studio__saved")
    const wrapper = section.closest("#sd-ai-context-saved-library")
    wrapper.hidden = !open
    wrapper.dataset.open = String(open)
    section.dataset.open = String(open)
    this.savedPanelTarget.inert = !open
    this.savedToggleTarget.setAttribute("aria-expanded", String(open))
    this.libraryShortcutTarget.setAttribute("aria-expanded", String(open))
  }

  loadSet(row) {
    const next = JSON.parse(JSON.stringify(row.config))
    const mode = ["shared","answer","beautify","auto_reply","finalize"]
      .includes(row.scope) ? row.scope : "shared"
    this.activeScope = mode
    if (mode === "shared") this.shared = next
    else this.overrides[mode] = next
    this.persistLocal()
    this.render()
    this.noticeTarget.textContent = this.copyValue.loaded
    if (this.savedToggleTarget.getClientRects().length) {
      this.savedToggleTarget.focus({preventScroll: true})
    }
  }

  deleteSet(row) {
    this.namedSets = this.namedSets.filter(entry => entry !== row)
    this.persistLocal()
    this.renderSaved()
    if (this.savedToggleTarget.getClientRects().length) {
      this.savedToggleTarget.focus({preventScroll: true})
    }
  }

  renderSaved() {
    this.savedTarget.replaceChildren()
    const section = this.savedToggleTarget.closest(".sd-ai-context-studio__saved")
    // The empty collapsed library looked like a stray blank card at the foot
    // of the context list. Keep the real Save UI accessible via the board
    // shortcut, and show the section when it opens or receives a saved set.
    section.dataset.empty = String(this.namedSets.length === 0)
    this.savedCountTarget.textContent = String(this.namedSets.length)
    this.libraryShortcutTarget.title = this.copyValue.saved + ": " + this.namedSets.length
    this.libraryShortcutTarget.dataset.count = String(this.namedSets.length)
    for (const row of [...this.namedSets].reverse()) {
      const mode = ["shared","answer","beautify","auto_reply","finalize"]
        .includes(row.scope) ? row.scope : "shared"
      const item = this.el("article", "sd-ai-context-saved__entry")
      item.dataset.open = "false"
      const header = this.el("button", "sd-ai-context-saved__header")
      header.type = "button"
      header.setAttribute("aria-expanded", "false")
      const icon = this.scopeTargets.find(button =>
        button.dataset.scope === mode)?.querySelector("svg")?.cloneNode(true)
      if (icon) header.append(icon)
      const title = this.el("span", "sd-ai-context-saved__title", row.name)
      const count = Number.isSafeInteger(row.count) ?
        row.count : this.eligibleCount(row.config)
      const indicator = this.el("small", "sd-ai-context-saved__count",
        String(count) + " · " + this.scopeLabel(mode))
      header.append(title, indicator)
      const reveal = this.el("div", "sd-ai-context-studio__reveal")
      reveal.inert = true
      header.addEventListener("click", () => {
        const opened = item.dataset.open !== "true"
        item.dataset.open = String(opened)
        header.setAttribute("aria-expanded", String(opened))
        reveal.inert = !opened
      })
      const inner = this.el("div", "sd-ai-context-studio__reveal-inner")
      const sameInventory = Boolean(this.snapshot &&
        row.snapshot_fingerprint === this.snapshot.snapshot_fingerprint)
      const label = row.automatic ? this.copyValue.autoSnapshot :
        this.copyValue.manualSnapshot
      inner.append(this.el("p", "sd-ai-context-saved__meta",
        label + " · " + (row.people || this.memberSummary(row.config)) +
        " · " + (row.date ? new Date(row.date).toLocaleString(
          document.documentElement.lang || undefined,
          {dateStyle: "short", timeStyle: "short"}) : "—")))
      inner.append(this.el("p", "sd-ai-context-saved__meta",
        this.copyValue.savedSelection + ": " + this.selectionText(row.config)))
      inner.append(this.el("p", "sd-ai-context-saved__meta",
        sameInventory ? this.copyValue.savedRevalidate :
          this.copyValue.savedStale))
      const actions = this.el("div", "sd-ai-context-saved__actions")
      const load = this.el("button", "", this.copyValue.loadSaved)
      load.type = "button"
      load.addEventListener("click", () => this.loadSet(row))
      const remove = this.el("button", "sd-ai-context-saved__delete",
        this.copyValue.deleteSaved)
      remove.type = "button"
      remove.addEventListener("click", () => this.deleteSet(row))
      // Reuse the first-party, server-rendered icon templates. No HTML
      // from localStorage or message content enters these buttons.
      for (const [button, name] of [[load, "select"], [remove, "delete"]]) {
        const template = this.dialogTarget.querySelector(`template[data-knowledge-icon="${name}"]`)
        if (template?.content) button.prepend(template.content.cloneNode(true))
      }
      actions.append(load, remove)
      inner.append(actions)
      reveal.append(inner)
      item.append(header, reveal)
      this.savedTarget.append(item)
    }
    if (!this.namedSets.length) {
      this.savedTarget.append(this.el("p", "sd-ai-context-empty",
        this.copyValue.noSets))
    }
  }

  answer() {
    return this.application.getControllerForElementAndIdentifier(
      this.element, "ai-answer-entry")
  }

  // The inventory resolves author/complement over the complete eligible
  // snapshot, not the rendered page or the automatic model subset.
  // Its IDs confer no model authorization; the caller must use exact Preview.
  async resolveExactSelection(cfg, snapshot, accept) {
    if (["last", "single", "custom"].includes(cfg.kind)) {
      if (!cfg.included.length) throw new Error("selectionEmpty")
      if (cfg.included.length > 16) throw new Error("notBounded")
      return {ids: [...cfg.included]}
    }
    const selection = {snapshot_fingerprint: snapshot.snapshot_fingerprint}
    if (cfg.kind === "author") {
      selection.kind = "author"
      selection.author_id = cfg.authorId
    } else if (cfg.kind === "all" && cfg.excluded.length) {
      selection.kind = "all_except"
      selection.excluded_ids = cfg.excluded
    } else throw new Error("stale")
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content
    if (!csrf || !accept()) throw new Error("stale")
    const response = await fetch(this.urlValue, {
      method: "POST", credentials: "same-origin", cache: "no-store",
      headers: {"Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": csrf},
      body: JSON.stringify({selection})
    })
    const data = await response.json().catch(() => ({}))
    if (!accept()) throw new Error("stale")
    if (!response.ok) throw new Error(data.error === "selection_exceeds_capacity" ?
      "notBounded" : data.error === "selection_empty" ? "selectionEmpty" : "stale")
    const ids = data.selected_ids
    if (data.version !== 1 || data.room_id !== this.roomIdValue ||
        data.state !== "local_selection_only" || data.snapshot_fingerprint !== selection.snapshot_fingerprint ||
        data.model_receives_full_history !== false || data.max_sources !== 16 ||
        !Array.isArray(ids) || !ids.length || ids.length > 16 ||
        data.selected_count !== ids.length || new Set(ids).size !== ids.length ||
        !ids.every(id => Number.isSafeInteger(id) && id > 0) ||
        typeof data.has_incoming !== "boolean" ||
        ["messages", "sources", "source_token", "context_token", "prepared_review_token", "prepared_request_id"]
          .some(key => Object.hasOwn(data, key))) throw new Error("stale")
    if (cfg.kind === "all" && ids.some(id => cfg.excluded.includes(id))) throw new Error("stale")
    return {ids, hasIncoming: data.has_incoming}
  }

  selectionFailure(error) {
    return error.message === "capacityExceeded" ? this.answer().planCopyValue.capacityExceeded :
      error.message === "notBounded" ? this.copyValue.boundedLimit :
      error.message === "selectionEmpty" ? this.copyValue.selectionEmpty :
      error.message === "noIncoming" ? this.copyValue.noIncoming : this.copyValue.unavailable
  }

  async applyBeautify(cfg, accept, snapshot) {
    const quick = this.application.getControllerForElementAndIdentifier(this.element, "quick-beautify")
    if (!quick?.canSelectKnowledge()) {
      this.noticeTarget.textContent = this.copyValue.beautifyUnavailable
      return
    }
    this.applying = true
    this.applyTarget.disabled = true
    this.noticeTarget.textContent = this.copyValue.applying
    try {
      let ok, capacityExceeded = false
      const onCapacityExceeded = () => { capacityExceeded = true }
      if (cfg.kind === "all" && !cfg.excluded.length) ok = quick.clearHistorySelection(accept)
      else {
        const key = quick.knowledgeKey(), options = quick.optionsKey()
        const draft = this.answer().editor().value
        const current = () => accept() && quick.canSelectKnowledge() &&
          quick.knowledgeKey() === key && quick.optionsKey() === options &&
          this.answer().editor().value === draft
        const {ids} = await this.resolveExactSelection(cfg, snapshot, current)
        if (!current()) return
        ok = await quick.applyHistorySelection(ids, current, onCapacityExceeded)
      }
      if (!accept()) return
      if (!ok) throw new Error(capacityExceeded ? "capacityExceeded" : "stale")
      this.appliedBeautify = JSON.stringify(cfg)
      this.appliedBeautifyScope = this.activeScope
      const stored = this.captureSet({automatic: true, applied: true})
      this.openSaved()
      this.render()
      this.noticeTarget.textContent = (cfg.kind === "all" && !cfg.excluded.length ?
        this.copyValue.beautifyAutomatic : this.copyValue.appliedBeautifyBounded) +
        (stored ? "" : " " + this.copyValue.storageFailed)
      flashApplyFeedback(this.applyTarget)
    } catch (error) {
      if (accept()) this.noticeTarget.textContent = this.selectionFailure(error)
    } finally {
      this.applying = false
      if (this.element.isConnected) this.applyTarget.disabled = !this.snapshot || this.loading
    }
  }

  async apply() {
    if (this.applying || this.loading || !this.snapshot) return
    this.clearLocalSaveNotice()
    clearApplyFeedback(this.applyTarget)
    const cfg = JSON.parse(JSON.stringify(this.current()))
    const scope = this.activeScope
    const snapshot = this.snapshot
    const serial = this.serial
    const configKey = JSON.stringify(cfg)
    const draft = this.answer()?.editor().value
    const mode = draft?.trim() ? "beautify" : "answer"
    const accept = () => this.element.isConnected && this.dialogTarget.open &&
      this.serial === serial && this.snapshot === snapshot &&
      this.activeScope === scope && JSON.stringify(this.current()) === configKey &&
      this.answer()?.editor().value === draft
    const target = this.activeScope === "shared" ?
      (!this.overrides[mode] ? mode : "none") : this.activeScope
    if (target === "beautify") {
      await this.applyBeautify(cfg, accept, snapshot)
      return
    }
    // Modes not yet wired to the common input contract are explicitly local
    // configuration drafts, never misrepresented as live provider behavior.
    if (target !== "answer") {
      const stored = this.captureSet({automatic: true, applied: false})
      this.openSaved()
      this.render()
      if (stored) this.showLocalSaveNotice(this.copyValue.savedButNotWired)
      else this.noticeTarget.textContent = this.copyValue.storageFailed
      return
    }
    const answer = this.answer()
    if (!answer || !answer.goal?.configured || !answer.access?.ready) {
      this.noticeTarget.textContent = this.copyValue.unavailable
      return
    }
    this.applying = true
    this.applyTarget.disabled = true
    this.noticeTarget.textContent = this.copyValue.applying
    try {
      let capacityExceeded = false
      const onCapacityExceeded = () => { capacityExceeded = true }
      if (cfg.kind === "all" && cfg.excluded.length === 0) {
        if (!await answer.clearContextSelection(accept, onCapacityExceeded)) throw new Error(capacityExceeded ? "capacityExceeded" : "stale")
      } else {
        const goalRevision = answer.goal.current_revision
        const current = () => accept() && answer.goal?.current_revision === goalRevision && answer.access?.ready
        const {ids, hasIncoming} = await this.resolveExactSelection(cfg, snapshot, current)
        if (!current()) return
        if (hasIncoming === false) throw new Error("noIncoming")
        // Server independently resolves the incoming target across the exact
        // IDs and returns a fresh signed preview. No automatic subset token.
        if (!await answer.applyContextSelection({ids, goalRevision}, current, onCapacityExceeded)) throw new Error(capacityExceeded ? "capacityExceeded" : "stale")
      }
      if (!accept()) return
      this.appliedAnswer = JSON.stringify(cfg)
      this.appliedAnswerScope = this.activeScope
      const stored = this.captureSet({automatic: true, applied: true})
      this.openSaved()
      this.render()
      this.noticeTarget.textContent = this.copyValue.appliedBounded +
        (stored ? "" : " " + this.copyValue.storageFailed)
      flashApplyFeedback(this.applyTarget)
    } catch (error) {
      if (!accept()) return
      this.noticeTarget.textContent = this.selectionFailure(error)
    } finally {
      this.applying = false
      if (this.element.isConnected) {
        this.applyTarget.disabled = !this.snapshot || this.loading
      }
    }
  }
}
