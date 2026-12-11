import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/confirmation_dialog"
import { readPreparedSpendReview } from "../lib/prepared_spend_review"
import { renderPromptTree } from "../lib/generation_prompt_tree"
import { prependLanguageFlag } from "../lib/language_flag"

// Human-reviewed contextual AI Answer with budget/consent preflight; the user
// selects either independent Send. No automatic publication or repeat billing.
export default class extends Controller {
  static targets = ["trigger", "status", "consent", "consentStatus", "result", "resultText", "resultHeading", "candidateHead", "cost", "candidate", "candidateLabel", "composer", "sendAi", "body", "settings", "inspector", "staleNotice", "grip", "readiness", "readinessText", "readinessAction", "previewAction", "planButton", "planPanel", "planBody", "planStatus"]
  static values = { goalUrl: String, consentUrl: String, previewUrl: String, generateUrl: String, synthetic: Boolean, copy: Object, planCopy: Object, preferenceOptions: Object, instructionsUrl: String, inspectorCopy: Object }

  connect() {
    this.epoch = 0
    this.planEpoch = 0
    this.planOpen = false
    this.planKind = "prepared"
    this.planMotion = null
    this.planMotionId = 0
    this.planDrag = null
    this.planSaving = false
    this.planFullSources = null
    this.planSourceToken = null
    this.answerSelection = null
    // Only IDs and reviewed revisions; never cache the knowledge text here.
    this.answerKnowledge = Object.freeze([])
    this.answerOverrides = Object.freeze({})
    this.answerReview = null
    this.visibleAnswerPlan = null
    this.visibilityRestore = null
    this.openingAnswer = false
    this.contextRefresh = null
    this.pending = false
    this.goal = null
    this.access = null
    this.generated = null
    this.aiSubmission = null
    this.needsRegeneration = false
    this.customAiHeight = false
    this.form = this.element.querySelector("form.message-composer")
    this.boundFormData = event => this.formData(event)
    this.form?.addEventListener("formdata", this.boundFormData)
    this.boundResize = () => { this.alignTwin(); this.positionPlan() }
    window.addEventListener("resize", this.boundResize)
    this.boundPlanOutside = event => this.dismissPlanOutside(event)
    this.boundPlanKeydown = event => this.dismissPlanOnEscape(event)
    document.addEventListener("pointerdown", this.boundPlanOutside)
    document.addEventListener("keydown", this.boundPlanKeydown)
    this.sizeObserver = window.ResizeObserver ? new ResizeObserver(this.boundResize) : null
    for (const element of [
      this.element.querySelector(".composer-controls"),
      this.element.querySelector(".composer-controls .sd-composer-editor-field"),
      this.element.querySelector(".composer-controls button.composer-send")
    ]) {
      if (element) this.sizeObserver?.observe(element)
    }
    this.boundContextUpdated = event => {
      this.visibleAnswerPlan = null
      this.visibilityRestore = null
      // Local acknowledged Knowledge mutation: withdraw the applied K set
      // immediately. Other context changes retain the explicit stale-review
      // rejection path; history selection remains independent.
      const changedKnowledgeId = event?.detail?.changedKnowledgeId
      if (this.answerKnowledge.some(row => row.id === changedKnowledgeId)) {
        this.answerKnowledge = Object.freeze([])
      }
      this.planNotice = null
      this.planFullSources = null
      this.planSourceToken = null
      this.planBodyTarget.replaceChildren()
      if (this.planOpen) this.planStatusTarget.textContent = this.planCopyValue.invalid
      this.invalidateAnswerReview()
      if (this.generated) {
        this.needsRegeneration = true
        this.updateAiActions()
      }
      if (this.resultTarget.dataset.mode === "preview") {
        this.resultTextTarget.textContent = ""
        this.resultTarget.hidden = true
      }
      this.contextRefresh = this.refresh()
    }
    document.addEventListener("ai-room-context:updated", this.boundContextUpdated)
    this.boundKnowledgeVisibility = () => {
      if (!document.hidden) {
        void this.restoreVisibleAnswerPlan()
        return
      }
      if (!this.answerKnowledge.length && !this.generated?.details?.knowledge_refs?.length) return
      const previous = this.visibleAnswerPlan || this.visibilityRestore
      const resume = this.planOpen && this.planKind === "prepared" &&
        !this.pending && !this.generated && !this.editor().value.trim() && previous
        ? {...previous, scrollTop: this.visibleAnswerPlan ? this.planBodyTarget.scrollTop : previous.scrollTop}
        : null
      // Clear disclosed text and invalidate spend review synchronously.
      // Only the exact, in-memory selection metadata may survive this event.
      this.boundContextUpdated()
      this.visibilityRestore = resume
    }
    document.addEventListener("visibilitychange", this.boundKnowledgeVisibility)
    this.boundPlanCache = () => {
      this.visibleAnswerPlan = null
      this.visibilityRestore = null
      this.clearPlanSourceReview()
      this.planFullSources = null
      this.planSourceToken = null
      this.answerSelection = null
      this.answerKnowledge = Object.freeze([])
      this.invalidateAnswerReview()
    }
    document.addEventListener("turbo:before-cache", this.boundPlanCache)
    this.changed()
    this.refresh()
  }

  disconnect() {
    this.visibleAnswerPlan = null
    this.visibilityRestore = null
    this.confirmAbort?.abort()
    this.epoch += 1
    this.planEpoch += 1
    this.answerReview = null
    this.planMotionId += 1
    this.planMotion?.cancel()
    this.planMotion = null
    this.form?.removeEventListener("formdata", this.boundFormData)
    document.removeEventListener("ai-room-context:updated", this.boundContextUpdated)
    document.removeEventListener("visibilitychange", this.boundKnowledgeVisibility)
    document.removeEventListener("turbo:before-cache", this.boundPlanCache)
    this.clearPlanSourceReview()
    window.removeEventListener("resize", this.boundResize)
    document.removeEventListener("pointerdown", this.boundPlanOutside)
    document.removeEventListener("keydown", this.boundPlanKeydown)
    this.sizeObserver?.disconnect()
  }

  editor() { return this.bodyTarget }
  text(key, data = {}) {
    let msg = this.copyValue[key] || key
    for (const [k, v] of Object.entries(data)) msg = msg.replaceAll("{" + k + "}", String(v))
    return msg
  }

  changed() {
    // The human and AI editors are independent. Typing in the lower one
    // changes the next generation action to Beautify, but does NOT delete the
    // already reviewed AI candidate or steal its separate Send.
    if (this.pending) ++this.epoch
    this.invalidateAnswerReview()
    this.hidePlan()
    if (this.editor().value.trim()) {
      this.hideReadiness()
      if (!this.generated) this.answerOverrides = Object.freeze({})
    }
    this.element.dataset.aiComposerMode =
      this.editor().value.trim() ? "beautify" : "answer"
    this.render()
  }

  async refresh({preserveReview = false} = {}) {
    if (!preserveReview) this.invalidateAnswerReview()
    const epoch = ++this.epoch
    const previousRevision = this.goal?.current_revision
    this.goal = null
    this.access = null
    this.render()
    try {
      const [goalResponse, consentResponse] = await Promise.all([
        fetch(this.goalUrlValue, {credentials: "same-origin", cache: "no-store",
          headers: {Accept: "application/json"}}),
        fetch(this.consentUrlValue, {credentials: "same-origin", cache: "no-store",
          headers: {Accept: "application/json"}})
      ])
      if (!goalResponse.ok || !consentResponse.ok) throw new Error("unavailable")
      const [goal, access] = await Promise.all([goalResponse.json(), consentResponse.json()])
      if (epoch !== this.epoch || !this.element.isConnected) return
      if (typeof goal.configured !== "boolean" ||
          !Number.isSafeInteger(goal.current_revision) ||
          typeof access.ready !== "boolean" ||
          !Number.isSafeInteger(access.members) ||
          !Number.isSafeInteger(access.granted)) throw new Error("unavailable")
      this.goal = goal
      this.access = access
      if (this.generated && !access.ready) this.discard()
      if (!access.ready || (previousRevision != null && previousRevision !== goal.current_revision)) {
        this.invalidateAnswerReview()
        this.answerOverrides = Object.freeze({})
      }
      if (!access.ready || (this.answerSelection &&
          goal.current_revision !== this.answerSelection.goalRevision)) {
        this.answerSelection = null
        this.planFullSources = null
        this.planSourceToken = null
      }
      if (this.generated && goal.current_revision !== this.generated.goalRevision) {
        this.needsRegeneration = true
      }
      this.render()
    } catch (_) {
      if (epoch !== this.epoch || !this.element.isConnected) return
      this.statusTarget.textContent = this.text("unavailable")
      this.statusTarget.dataset.state = "error"
    }
  }

  render() {
    const personalOff = this.element.dataset.personalAiEnabled !== "true"
    this.triggerTarget.disabled = this.pending || this.planSaving || Boolean(this.generated && !this.editor().value.trim())
    this.updateAiActions()
    const draft = this.editor().value.trim()
    let label, state
    if (personalOff) {
      label = this.element.querySelector("[data-personal-ai-readiness-target='label']")?.textContent || this.element.dataset.personalAiOffLabel
      state = "personal"
    } else if (!this.goal || !this.access) {
      label = this.text("checking")
      state = "checking"
    } else if (draft) {
      label = this.text("emptyEditor")
      state = "draft"
    } else if (!this.goal.configured) {
      label = this.text("missingGoal")
      state = "goal"
    } else if (!this.access.ready) {
      label = this.text("missingConsent", {
        granted: this.access.granted, members: this.access.members
      })
      state = "consent"
    } else if (!this.hasGenerateUrlValue) {
      label = this.text("modelOff")
      state = "provider"
    } else {
      label = this.text(this.syntheticValue ? "syntheticReady" : "paidReady")
      state = "ready"
    }
    this.statusTarget.textContent = label
    this.statusTarget.dataset.state = state
    const hint = !this.hasGenerateUrlValue ? "buttonHint" :
      (this.syntheticValue ? "syntheticButtonHint" : "paidButtonHint")
    const temporary = this.answerOverrideSummary()
    const suffix = temporary ? " · " + temporary : ""
    this.triggerTarget.title = this.text(hint) + " · " + label + suffix
    this.triggerTarget.setAttribute("aria-label", this.text("button") + " · " + label + suffix)
    this.triggerTarget.dataset.state = state
    this.element.dataset.aiComposerMode =
      this.editor().value.trim() ? "beautify" : "answer"
    if (this.hasConsentStatusTarget) {
      this.consentStatusTarget.textContent = this.access
        ? this.text("consentCount", {
            granted: this.access.granted, members: this.access.members
          }) : this.text("checking")
    }
    if (this.hasConsentTarget && this.access) {
      this.consentTarget.textContent = this.access.enabled
        ? this.text("revokeConsent") : this.text("grantConsent")
      this.consentTarget.disabled = this.pending
    }
  }

  // Clicking Answer is an intent to generate, not consent to be taken into
  // a full unrelated settings wizard. Explain each blocking gate in place.
  showReadiness(state, message) {
    if (!this.hasReadinessTarget) return
    this.readinessTarget.dataset.state = state
    this.readinessTextTarget.textContent = message
    const configure = state === "goal" || state === "consent"
    this.readinessActionTarget.hidden = !configure
    this.readinessActionTarget.textContent = state === "goal"
      ? this.text("configureGoal") : this.text("configureConsent")
    this.previewActionTarget.hidden = state !== "provider"
    this.readinessTarget.hidden = false
  }

  hideReadiness() {
    if (!this.hasReadinessTarget) return
    this.readinessTarget.hidden = true
    delete this.readinessTarget.dataset.state
  }

  resolveReadiness() {
    if (!this.hasReadinessTarget || this.readinessTarget.hidden) return
    const kind = this.readinessTarget.dataset.state
    this.hideReadiness()
    if (kind === "goal") this.openSettings(".sd-room-ai-instructions",
      ".sd-room-ai-instructions__summary")
    if (kind === "consent") this.openSettings(".sd-ai-room-option--smart",
      "[data-ai-draft-target='smartReplyToggle']")
  }

  openSettings(selector, focusSelector) {
    const draft = this.application.getControllerForElementAndIdentifier(this.element, "ai-draft")
    if (!draft) {
      this.statusTarget.textContent = this.text("unavailable")
      return
    }
    // Room purpose must open the canonical versioned Instructions editor.
    // Consent and other settings still use the Room pane.
    if (selector === ".sd-room-ai-instructions") draft.openInstructions()
    else draft.showSettings()
    const section = this.element.querySelector(selector)
    const fold = section?.querySelector("details")
    if (fold) fold.open = true
    const target = section?.querySelector(focusSelector || "button, textarea, summary")
    target?.focus({preventScroll: false})
    section?.scrollIntoView({block: "nearest"})
  }

  async open() {
    if (this.pending || this.planSaving || this.generated || this.openingAnswer) return
    this.openingAnswer = true
    try {
      await this.reviewOrGenerateAnswer()
    } finally {
      this.openingAnswer = false
    }
  }

  async reviewOrGenerateAnswer() {
    if (this.pending || this.planSaving || this.generated) return
    if (this.element.dataset.personalAiEnabled !== "true") {
      this.application.getControllerForElementAndIdentifier(
        this.element, "personal-ai-readiness")?.explain("answer")
      return
    }
    if (this.editor().value.trim()) {
      this.statusTarget.textContent = this.text("emptyEditor")
      this.editor().focus()
      return
    }
    // Read the current goal and grants on EVERY user click, not only on mount.
    const clickEpoch = this.epoch + 1
    await this.refresh({preserveReview: true})
    const superseded = clickEpoch !== this.epoch
    if (superseded) {
      // A concurrent invalidation can supersede the click's metadata read.
      // Await the latest read solely to explain a blocking gate. A superseded
      // intent can never open a new review, spend confirmation or generation.
      await this.contextRefresh
    }
    if (!this.element.isConnected || !this.goal || !this.access ||
        this.editor().value.trim() || this.element.dataset.personalAiEnabled !== "true") return
    if (!this.goal.configured) {
      this.showReadiness("goal", this.text("missingGoal"))
      return
    }
    if (!this.access.ready) {
      this.showReadiness("consent", this.text("missingConsent",
        {granted: this.access.granted, members: this.access.members}))
      return
    }
    if (!this.hasGenerateUrlValue) {
      this.showReadiness("provider", this.text("modelOff"))
      return
    }
    if (superseded) return
    this.hideReadiness()
    if (!this.currentAnswerReview()) {
      // Never dispatch from the same click that creates a review.
      // Reuse the canonical Plan rather than a new prompt or dialog.
      if (this.planOpen && this.planKind === "prepared") await this.reloadPlan()
      else {
        if (this.planOpen) this.hidePlan()
        await this.inspectPlan()
      }
      return
    }
    const temporary = this.answerOverrideSummary()
    const confirmation = this.text(this.syntheticValue ? "confirmSynthetic" : "confirmSpend") +
      (temporary ? "\n\n" + temporary : "")
    const review = this.currentAnswerReview()
    const abort = new AbortController()
    this.confirmAbort = abort
    try {
      const accepted = await requestConfirmation({message: confirmation, kind: "generate", signal: abort.signal})
      if (!accepted || abort.signal.aborted || !this.element.isConnected ||
          this.currentAnswerReview() !== review) return
      await this.generate()
    } finally {
      if (this.confirmAbort === abort) this.confirmAbort = null
    }
  }

  async toggleConsent() {
    if (this.pending || !this.access) return
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content
    if (!csrf) return
    const enabled = this.access.enabled ? "0" : "1"
    this.pending = true
    this.render()
    try {
      const response = await fetch(this.consentUrlValue, {
        method: "PATCH", credentials: "same-origin", cache: "no-store",
        headers: {"Content-Type": "application/json", Accept: "application/json",
          "X-CSRF-Token": csrf},
        body: JSON.stringify({consent: {enabled}})
      })
      if (!response.ok) throw new Error("unavailable")
      this.discard()
      this.access = null
    } catch (_) {
      this.consentStatusTarget.textContent = this.text("unavailable")
    } finally {
      this.pending = false
      await this.refresh()
    }
  }

  // B17: same physical room anchor as Context/Message/Room, but the Plan
  // keeps its existing preview owner, accessible resize grip and exit motion.
  // Read-only DOM geometry; never changes room data or sends a message.
  positionPlan() {
    if (!this.hasPlanPanelTarget) return
    const room = document.querySelector("#room_container")
    if (!room) return
    const bounds = room.getBoundingClientRect()
    const gutter = window.innerWidth <= 620 ? 0 : 16
    this.planPanelTarget.style.setProperty("--sd-g1-plan-left",
      Math.round(Math.max(gutter, bounds.left + gutter)) + "px")
    this.planPanelTarget.style.setProperty("--sd-g1-plan-right",
      Math.round(Math.max(gutter, window.innerWidth - bounds.right + gutter)) + "px")
  }

  // T1: inspect only the server-owned compiled contract; never call a model,
  // reserve budget, mutate the conversation, or trust user text as HTML.
  // Keep space in the composer flowing during open/close. WAAPI also lets
  // a new click reverse an unfinished animation without racing an old 'finish'.
  animatePlan(open) {
    const panel = this.planPanelTarget
    const wasHidden = panel.hidden
    const fromHeight = wasHidden ? 0 : panel.getBoundingClientRect().height
    const previousOpacity = wasHidden ? 0 : Number.parseFloat(
      window.getComputedStyle(panel).opacity) || 0
    const previousTransform = wasHidden ? "translateY(8px)" :
      window.getComputedStyle(panel).transform
    const sequence = ++this.planMotionId
    this.planMotion?.cancel()
    this.planMotion = null
    if (open) panel.hidden = false
    const toHeight = open ? panel.getBoundingClientRect().height : 0
    const reduced = window.matchMedia?.("(prefers-reduced-motion: reduce)")?.matches
    if (reduced || typeof panel.animate !== "function" ||
        Math.abs(toHeight - fromHeight) < 0.5) {
      panel.hidden = !open
      panel.dataset.motion = open ? "open" : "closed"
      return
    }
    panel.dataset.motion = open ? "opening" : "closing"
    const from = {height: fromHeight + "px", minHeight: "0px",
      paddingTop: fromHeight ? "17px" : "0px",
      paddingBottom: fromHeight ? "10px" : "0px",
      marginBottom: fromHeight ? "7px" : "0px",
      opacity: previousOpacity, transform: previousTransform}
    const to = {height: toHeight + "px", minHeight: "0px",
      paddingTop: open ? "17px" : "0px",
      paddingBottom: open ? "10px" : "0px",
      marginBottom: open ? "7px" : "0px",
      opacity: open ? 1 : 0,
      transform: open ? "translateY(0px)" : "translateY(6px)"}
    const animation = panel.animate([from, to], {
      duration: open ? 250 : 195,
      easing: open ? "cubic-bezier(.2,.75,.2,1)" : "cubic-bezier(.4,0,1,1)",
      fill: "forwards"
    })
    this.planMotion = animation
    animation.finished.then(() => {
      if (sequence !== this.planMotionId) return
      if (!open) panel.hidden = true
      animation.cancel()
      this.planMotion = null
      panel.dataset.motion = open ? "open" : "closed"
    }, () => {})
  }

  // Drag/keyboard resize must never fight with a still-running entrance.
  finishPlanEntrance() {
    if (!this.planMotion || !this.planOpen) return
    this.planMotionId += 1
    this.planMotion.cancel()
    this.planMotion = null
    this.planPanelTarget.dataset.motion = "open"
  }

  hidePlan() {
    this.visibleAnswerPlan = null
    this.visibilityRestore = null
    if (!this.planOpen) return
    this.planOpen = false
    this.planEpoch += 1
    // Review text is transient; keep the signed identity for the explicit
    // next click, not a hidden copy of the reviewed historical excerpts.
    this.clearPlanSourceReview()
    this.element.querySelector('[data-quick-beautify-target="settingsToggle"]')
      ?.setAttribute("aria-expanded", "false")
    if (this.hasPlanPanelTarget) this.animatePlan(false)
    if (this.hasPlanButtonTarget) {
      this.planButtonTarget.setAttribute("aria-expanded", "false")
      this.planButtonTarget.classList.remove("is-active")
    }
  }

  dismissPlanOutside(event) {
    if (!this.planOpen || !this.hasPlanPanelTarget) return
    if (this.planPanelTarget.contains(event.target) ||
        this.planButtonTarget.contains(event.target) ||
        event.target.closest?.('.sd-ai-context-launch, .sd-g1-workspace-launch, [data-quick-beautify-target="settingsToggle"]')) return
    this.hidePlan()
  }

  dismissPlanOnEscape(event) {
    if (event.key !== "Escape" || !this.planOpen ||
        !this.hasPlanPanelTarget) return
    event.preventDefault()
    const trigger = this.planKind === "beautify_receipt"
      ? this.element.querySelector('[data-quick-beautify-target="settingsToggle"]')
      : this.element.querySelector('.sd-g1-workspace-launch') || this.planButtonTarget
    this.hidePlan()
    trigger?.focus({preventScroll: true})
  }

  planElement(tag, className = "", value = null) {
    const el = document.createElement(tag)
    if (className) el.className = className
    if (value !== null && value !== undefined) el.textContent = String(value)
    return el
  }

  planIcon(name) {
    const template = this.planPanelTarget.querySelector("template[data-ai-plan-icons]")
    const source = template?.content.querySelector('[data-plan-icon="' + name + '"] svg')
    return source ? source.cloneNode(true) : this.planElement("span", "sd-ai-plan-icon-fallback")
  }

  planCard(grid, name, title, accent = "neutral", wide = false) {
    const card = this.planElement("section", "sd-ai-plan-card sd-ai-plan-card--" + accent +
      (wide ? " sd-ai-plan-card--wide" : ""))
    const heading = this.planElement("h3", "sd-ai-plan-card__heading")
    const icon = this.planElement("span", "sd-ai-plan-card__icon")
    icon.append(this.planIcon(name))
    heading.append(icon, this.planElement("span", "", title))
    const body = this.planElement("div", "sd-ai-plan-card__content")
    card.append(heading, body)
    grid.append(card)
    return body
  }

  planPair(parent, label, value, mono = false, language = null) {
    const row = this.planElement("div", "sd-ai-plan-pair")
    const valueNode = this.planElement(mono ? "code" : "span", "sd-ai-plan-pair__value", value ?? "—")
    prependLanguageFlag(valueNode, language)
    row.append(this.planElement("span", "sd-ai-plan-pair__label", label), valueNode)
    parent.append(row)
  }

  // Only a deliberately small Markdown subset is formatted. All data still
  // enters the DOM through text nodes (no innerHTML / arbitrary links).
  planInline(parent, text) {
    const input = String(text ?? "")
    const rx = /\*\*([^*\n]{1,240})\*\*/g
    let cursor = 0
    for (const match of input.matchAll(rx)) {
      if (match.index > cursor) parent.append(document.createTextNode(input.slice(cursor, match.index)))
      parent.append(this.planElement("strong", "", match[1]))
      cursor = match.index + match[0].length
    }
    if (cursor < input.length) parent.append(document.createTextNode(input.slice(cursor)))
  }

  planMarkdown(parent, text) {
    const lines = String(text ?? "").replace(/\r\n?/g, "\n").split("\n")
    for (const raw of lines) {
      const line = raw.trim()
      if (!line) continue
      const heading = line.match(/^\*\*([^*]+)\*\*\s*$/)
      if (heading) {
        parent.append(this.planElement("h4", "sd-ai-plan-markdown__heading", heading[1]))
        continue
      }
      const bullet = line.match(/^(\d+[.)]|[-*])\s+(.+)$/)
      const item = this.planElement("p", bullet ? "sd-ai-plan-markdown__item" :
        "sd-ai-plan-markdown__paragraph")
      if (bullet) {
        item.append(this.planElement("span", "sd-ai-plan-markdown__marker", bullet[1] === "-"
          || bullet[1] === "*" ? "•" : bullet[1]))
        const body = this.planElement("span", "sd-ai-plan-markdown__body")
        this.planInline(body, bullet[2])
        item.append(body)
      } else {
        this.planInline(item, line)
      }
      parent.append(item)
    }
  }

  // The Plan is a READ-ONLY projection. Canonical edits live in the existing
  // room settings controller; never add duplicate forms or database owners.
  planCanonicalLink(parent, label, selector, focusSelector) {
    const button = this.planElement("button", "sd-ai-plan-open-canonical", label)
    button.type = "button"
    button.addEventListener("click", () => {
      this.hidePlan()
      this.openSettings(selector, focusSelector)
    })
    parent.append(button)
  }

  // A read-only Plan links to existing, canonical room and draft owners.
  planInstructionsLink(parent, label) {
    const button = this.planElement("button", "sd-ai-plan-open-canonical", label)
    button.type = "button"
    button.addEventListener("click", () => {
      this.hidePlan()
      this.element.querySelector(".sd-room-instructions-launch")?.click()
    })
    parent.append(button)
  }

  planMessageSettingsLink(parent, label) {
    const button = this.planElement("button", "sd-ai-plan-open-canonical", label)
    button.type = "button"
    button.addEventListener("click", () => {
      this.hidePlan()
      this.application.getControllerForElementAndIdentifier(
        this.element, "ai-draft")?.showEditor()
    })
    parent.append(button)
  }

  answerOverrideSummary() {
    const entries = Object.entries(this.answerOverrides || {})
    if (!entries.length || this.editor().value.trim()) return ""
    const groups = {writing_style: "styles", language: "languages", tone: "tones"}
    return this.inspectorCopyValue.answerOneShotTitle + ": " +
      entries.map(([key, value]) => this.planOptionLabel(groups[key], value)).join(" · ")
  }

  answerOverridePayload() {
    return Object.keys(this.answerOverrides).length ?
      {writing_overrides: this.answerOverrides} : {}
  }

  invalidateAnswerReview() {
    this.confirmAbort?.abort()
    this.answerReview = null
    ++this.planEpoch
  }

  answerReviewInput(selection = this.answerSelection, knowledge = this.answerKnowledge) {
    const goalRevision = this.goal?.current_revision
    const selected = selection?.goalRevision === goalRevision ? selection : null
    return {mode: "answer", draft_text: "", goal_source: "room_instructions",
      expected_goal_revision: goalRevision, ...this.answerOverridePayload(),
      ...(knowledge.length ? {knowledge_ids: knowledge.map(row => row.id)} : {}),
      ...(selected ? {selected_ids: selected.ids,
        ...(selected.sourceToken ? {source_token: selected.sourceToken} : {}),
        ...(selected.targetId ? {reply_target_id: selected.targetId} : {})} : {})}
  }

  canSelectKnowledge() {
    return this.canChangeAnswerOverrides() && !this.planOpen
  }

  clearKnowledgeSelection() {
    if (this.pending || this.planSaving) return false
    this.answerKnowledge = Object.freeze([])
    this.invalidateAnswerReview()
    this.clearPlanSourceReview()
    if (this.generated) {
      this.needsRegeneration = true
      this.updateAiActions()
    }
    return true
  }

  async applyKnowledgeSelection(rows, accept = () => true, onCapacityExceeded = () => {}) {
    if (!this.canSelectKnowledge() || !Array.isArray(rows) || rows.length < 1 ||
        rows.length > 16 || new Set(rows.map(row => row?.id)).size !== rows.length ||
        !rows.every(row => row && Number.isSafeInteger(row.id) && row.id > 0 &&
          Number.isSafeInteger(row.revision) && row.revision >= 0)) return false
    const knowledge = Object.freeze(rows.map(row => Object.freeze({id: row.id, revision: row.revision})))
    return await this.reloadPlan(null, {allowClosed: true, proposedKnowledge: knowledge, accept, onCapacityExceeded})
  }

  validKnowledgeReview(data, expected) {
    if (!expected.length) return data.knowledge_ids === undefined && data.knowledge_sources === undefined
    const ids = data.knowledge_ids, rows = data.knowledge_sources
    if (!Array.isArray(ids) || !Array.isArray(rows) ||
        ids.length !== expected.length || rows.length !== expected.length ||
        !expected.every((entry, i) => ids[i] === entry.id &&
          rows[i]?.ref === "K" + entry.id && rows[i]?.revision === entry.revision &&
          typeof rows[i].text === "string" && rows[i].text.trim().length > 0)) return false
    const count = data.source_ids.length + rows.length
    const chars = [...data.sources, ...rows].reduce((sum, row) => sum + Array.from(row.text).length, 0)
    if (count > 16 || chars > 2400) return false
    if (data.mode === "beautify") return data.knowledge_limits?.combined_max_sources === 16 &&
      data.knowledge_limits?.combined_max_characters === 2400
    return data.effective_plan?.knowledge?.selected === expected.length &&
      data.effective_plan?.knowledge?.included === expected.length &&
      data.effective_plan?.knowledge?.combined_max_sources === 16 &&
      data.effective_plan?.knowledge?.combined_max_characters === 2400
  }

  currentAnswerReview() {
    const review = this.answerReview
    if (!review || !this.goal?.configured || !this.access?.ready ||
        this.element.dataset.personalAiEnabled !== "true" || this.editor().value.trim() ||
        Date.now() >= review.expiresAt ||
        review.key !== JSON.stringify(this.answerReviewInput())) return null
    return review
  }

  canChangeAnswerOverrides() {
    return this.element.dataset.personalAiEnabled === "true" &&
      !this.pending && !this.planSaving && !this.generated &&
      !this.editor().value.trim() && this.goal?.configured && this.access?.ready
  }

  setAnswerOverrides(delta) {
    if (!this.canChangeAnswerOverrides() || !delta || typeof delta !== "object") return false
    const groups = {writing_style: "styles", language: "languages", tone: "tones"}
    if (!Object.entries(delta).every(([key, value]) =>
        Object.hasOwn(groups, key) && this.preferenceOptionsValue[groups[key]]?.some(item => item.id === value))) return false
    this.invalidateAnswerReview()
    this.answerOverrides = Object.freeze({...delta})
    this.render()
    return true
  }

  // Reuse one renderer for the two independent in-memory request owners.
  planBeautifyOverrides(parent, quick, copy) {
    if (!quick?.canChangeRequestOverrides()) return
    this.planRequestOverrides(parent, {mode: "beautify", labels: quick.copyValue,
      title: quick.copyValue.oneShotTitle, help: quick.copyValue.oneShotHelp,
      delta: quick.requestOverrides, saved: quick.savedOptions(),
      fields: [["preset", "styles", copy.preset], ["language", "languages", copy.language], ["tone", "tones", copy.tone]],
      commit: delta => quick.setRequestOverrides(delta)})
  }

  planAnswerOverrides(parent, plan, copy) {
    if (!this.canChangeAnswerOverrides()) return
    const labels = this.inspectorCopyValue
    this.planRequestOverrides(parent, {mode: "answer", labels,
      title: labels.answerOneShotTitle, help: labels.answerOneShotHelp,
      delta: this.answerOverrides, saved: plan.saved_writing_preferences || plan.writing_preferences,
      fields: [["writing_style", "styles", copy.style], ["language", "languages", copy.language], ["tone", "tones", copy.tone]],
      commit: delta => this.setAnswerOverrides(delta)})
  }

  planRequestOverrides(parent, {mode, labels, title, help, delta, saved, fields, commit}) {
    const details = this.planElement("details", "sd-ai-plan-task-details sd-ai-plan-one-shot")
    details.dataset.requestMode = mode
    details.open = Object.keys(delta).length > 0
    details.append(this.planElement("summary", "", title),
      this.planElement("p", "sd-ai-plan-tip", help))
    const inputs = {}
    const grid = this.planElement("div", "sd-ai-plan-one-shot__grid")
    for (const [key, group, label] of fields) {
      const row = this.planElement("div", "sd-ai-plan-one-shot__row")
      const select = this.planElement("select", "")
      select.id = "sd-next-" + mode + "-" + key
      select.setAttribute("aria-label", label)
      select.dataset.controller = "ui-select"
      if (key === "language") select.setAttribute("data-language-select", "")
      const inherited = this.planElement("option", "", labels.oneShotInherit)
      inherited.value = ""
      select.append(inherited)
      for (const item of this.preferenceOptionsValue[group] || []) {
        const option = this.planElement("option", "", item.label)
        option.value = item.id
        select.append(option)
      }
      select.value = delta[key] || ""
      inputs[key] = select
      const caption = this.planElement("label", "", label)
      caption.htmlFor = select.id
      const hint = this.planElement("small", "sd-ai-plan-tip",
        labels.oneShotSaved + ": " + this.planOptionLabel(group, saved[key]))
      if (key === "language") {
        hint.textContent = labels.oneShotSaved + ": "
        const value = this.planElement("span", "", this.planOptionLabel(group, saved[key]))
        prependLanguageFlag(value, saved[key])
        hint.append(value)
      }
      row.append(caption, select, hint)
      grid.append(row)
    }
    details.append(grid)
    const actionButton = (icon, label, caption) => {
      const button = this.planElement("button", "sd-ai-plan-open-canonical")
      button.type = "button"
      button.setAttribute("aria-label", label)
      button.title = label
      const short = this.planElement("span", "sd-mobile-action-caption", caption)
      short.setAttribute("aria-hidden", "true")
      button.append(this.planIcon(icon),
        this.planElement("span", "sd-mobile-action-full", label), short)
      return button
    }
    const apply = actionButton("check", labels.oneShotApply, labels.oneShotMobileApply)
    apply.classList.add("sd-ai-one-shot-primary")
    const reset = actionButton("refresh-cw", labels.oneShotReset, labels.oneShotMobileSaved)
    const applyDelta = value => {
      if (!commit(value)) return
      // The previous preview is no longer valid. Don't display old compiled
      // settings if the new free preview fails or a response arrives late.
      this.planBodyTarget.replaceChildren()
      void this.reloadPlan()
    }
    apply.addEventListener("click", () => applyDelta(Object.fromEntries(
      Object.entries(inputs).filter(([, input]) => input.value).map(([key, input]) => [key, input.value]))))
    reset.addEventListener("click", () => applyDelta({}))
    const actions = this.planElement("div", "sd-ai-plan-one-shot__actions")
    actions.append(apply, reset)
    details.append(actions)
    parent.append(details)
  }

  planInstructionsPreview(parent, mode, plan, copy) {
    const section = this.element.querySelector(".sd-room-ai-instructions")
    const revision = mode === "answer" ? plan.room_goal_revision :
      section?.dataset.roomAiInstructionsRevisionValue
    this.planPair(parent, copy.goalRevision, revision || "—", true)
    if (mode !== "answer") {
      parent.append(this.planElement("p", "sd-ai-plan-tip", copy.instructionsNotApplied))
    }
    // Read the canonical SAVED revision, not an unsaved editor buffer.
    const saved = section?.querySelector(
      '[data-room-ai-instructions-target="currentText"]')?.textContent?.trim()
    parent.append(this.planElement("pre", "sd-ai-plan-instruction-text",
      saved || copy.instructionsEmpty))
    this.planInstructionsLink(parent, copy.openInstructionEditor)
  }

  planTaskDetails(parent, task, mode, copy, contextual = false) {
    const details = this.planElement("details", "sd-ai-plan-task-details")
    const summary = this.planElement("summary", "", copy.taskDetails)
    const explanation = this.planElement("p", "",
      mode === "answer" ? copy.taskAnswerDescription :
        contextual ? copy.taskContextualDescription : copy.taskBeautifyDescription)
    const id = this.planElement("code", "", task || "")
    details.append(summary, explanation, id)
    parent.append(details)
  }

  planSpeakerLabel(speaker, copy) {
    return speaker === "you" ? copy.yourOutgoing : copy.peerIncoming
  }

  // Rails supplies enum option labels in the active locale. Never overwrite
  // stored IDs or translate user-authored custom text.
  planOptionLabel(group, raw) {
    if (raw == null || raw === "") return "—"
    const id = String(raw)
    const match = (this.preferenceOptionsValue?.[group] || [])
      .find(item => String(item.id) === id)
    return match?.label || id
  }

  planPreferenceOrigin(raw, copy) {
    const labels = {room: copy.originRoom, account: copy.originAccount,
      system: copy.originSystem}
    return labels[raw] || (raw == null ? "—" : String(raw))
  }

  clearPlanSourceReview() {
    if (!this.hasPlanBodyTarget) return
    this.planBodyTarget.querySelectorAll("[data-plan-reviewed-sources], [data-plan-reviewed-knowledge], [data-plan-reviewed-instruction], [data-plan-instruction-choice], [data-plan-capacity]").forEach(node => node.remove())
  }

  // Only the actual free server response is rendered here. This is a
  // read-only projection, not another selection editor or DOM retrieval.
  planReviewedSources(parent, data, copy) {
    const section = this.planElement("div", "")
    section.dataset.planReviewedSources = ""
    section.append(this.planElement("h4", "sd-ai-plan-markdown__heading", copy.sources))
    for (const row of data.sources) {
      const target = row.ref === data.effective_plan.context.reply_to_ref
      const details = this.planElement("details", "sd-ai-plan-source" +
        (target ? " sd-ai-plan-source--target" : ""))
      details.dataset.sourceRef = row.ref
      // Keep the default automatic history compact. Explicit selections
      // open by default so the operator can see the actual excerpts.
      details.open = data.mode === "beautify" || Boolean(this.answerSelection)
      const summary = this.planElement("summary", "sd-ai-plan-source__summary")
      summary.append(this.planElement("span", "sd-ai-plan-source__ref", row.ref),
        this.planElement("span", "sd-ai-plan-source__speaker", this.planSpeakerLabel(row.speaker, copy)))
      if (target) summary.append(this.planElement("span", "sd-ai-plan-source__target", copy.currentTarget))
      const body = this.planElement("div", "sd-ai-plan-source__text")
      if (row.truncated === true) {
        body.append(this.planElement("p", "sd-ai-plan-tip", copy.sourceExcerptShortened))
      }
      body.append(this.planElement("p", "sd-ai-plan-source__exact", row.text))
      details.append(summary, body)
      section.append(details)
    }
    parent.append(section)
  }

  planReviewedKnowledge(parent, data, copy) {
    if (!data.knowledge_sources?.length) return
    const section = this.planElement("div", "")
    section.dataset.planReviewedKnowledge = ""
    section.append(this.planElement("h4", "sd-ai-plan-markdown__heading", copy.knowledgeSources))
    section.append(this.planElement("p", "sd-ai-plan-tip", copy.knowledgeCaution))
    for (const row of data.knowledge_sources) {
      const details = this.planElement("details", "sd-ai-plan-source")
      details.dataset.sourceRef = row.ref
      details.open = true
      const summary = this.planElement("summary", "sd-ai-plan-source__summary")
      summary.append(this.planElement("span", "sd-ai-plan-source__ref", row.ref),
        this.planElement("span", "sd-ai-plan-source__speaker", copy.knowledgeVersion.replace("{revision}", String(row.revision))))
      const body = this.planElement("div", "sd-ai-plan-source__text")
      body.append(this.planElement("p", "sd-ai-plan-source__exact", row.text))
      details.append(summary, body)
      section.append(details)
    }
    parent.append(section)
  }

  // Current room text is obtained from the canonical member-scoped endpoint,
  // never from the unsaved Instructions editor or another local cache.
  async currentInstructionForPlan() {
    try {
      const response = await fetch(this.instructionsUrlValue, {
        credentials: "same-origin", cache: "no-store", headers: {Accept: "application/json"}
      })
      if (!response.ok) return null
      const data = await response.json()
      const revision = data.current_revision
      if (!Number.isSafeInteger(revision) || revision < 0 || revision > 1000000000) return null
      if (revision === 0) return {revision, text: ""}
      if (data.current?.revision_number !== revision || typeof data.current.content !== "string") return null
      return {revision, text: data.current.content}
    } catch (_) { return null }
  }

  planReviewedInstruction(parent, row, copy) {
    const section = this.planElement("div", "")
    section.dataset.planReviewedInstruction = ""
    section.append(this.planElement("h4", "sd-ai-plan-markdown__heading", copy.instructionsIncluded))
    this.planPair(section, copy.goalRevision, row.revision_number, true)
    section.append(this.planElement("pre", "sd-ai-plan-instruction-text", row.text),
      this.planElement("p", "sd-ai-plan-tip", copy.instructionsScope))
    parent.append(section)
  }

  planInstructionChoice(grid, quick, saved, reviewed, copy) {
    if (!quick?.usesContext()) return
    const card = this.planCard(grid, "messages", copy.instructionsTitle, "blue")
    card.dataset.planInstructionChoice = ""
    const selected = quick.beautifyInstructionRevision
    if (reviewed) this.planReviewedInstruction(card, reviewed, copy)
    else if (selected !== null) {
      this.planPair(card, copy.goalRevision, selected, true)
      card.append(this.planElement("p", "sd-ai-plan-warning", copy.instructionsStale))
    } else card.append(this.planElement("p", "sd-ai-plan-tip", copy.instructionsExcluded))
    if (!saved) card.append(this.planElement("p", "sd-ai-plan-tip", copy.instructionsUnavailable))
    else if (!saved.text.trim()) card.append(this.planElement("p", "sd-ai-plan-tip", copy.instructionsEmpty))
    else if (!reviewed || saved.revision !== reviewed.revision_number) {
      this.planPair(card, copy.goalRevision, saved.revision, true)
      card.append(this.planElement("pre", "sd-ai-plan-instruction-text", saved.text))
      const withinLimit = Array.from(saved.text).length <= 1200 &&
        new TextEncoder().encode(saved.text).length <= 4800
      if (!withinLimit) card.append(this.planElement("p", "sd-ai-plan-warning", copy.instructionsLimit))
      else if (quick.usesContext() && saved.revision !== selected) {
        const apply = this.planElement("button", "sd-ai-plan-open-canonical", copy.instructionsInclude)
        apply.type = "button"
        apply.dataset.planInstructionApply = ""
        apply.addEventListener("click", () => {
          if (!quick.setInstructionRevision(saved.revision)) return
          this.planBodyTarget.replaceChildren()
          void this.reloadPlan().then(() => {
            if (this.planOpen) this.planBodyTarget.querySelector("[data-plan-instruction-clear]")?.focus()
          })
        })
        card.append(apply)
      }
    }
    if (selected !== null) {
      const clear = this.planElement("button", "sd-ai-plan-open-canonical", copy.instructionsClear)
      clear.type = "button"
      clear.dataset.planInstructionClear = ""
      clear.addEventListener("click", () => {
        if (!quick.setInstructionRevision(null)) return
        this.planBodyTarget.replaceChildren()
        void this.reloadPlan().then(() => {
          if (this.planOpen) this.planBodyTarget.querySelector("[data-plan-instruction-apply]")?.focus()
        })
      })
      card.append(clear)
    }
    this.planInstructionsLink(card, copy.openInstructionEditor)
  }

  validPlanSources(data) {
    const ids = data.source_ids
    const rows = data.sources
    if (ids.length < 1 || ids.length > 16 || rows.length !== ids.length ||
        new Set(ids).size !== ids.length ||
        !ids.every(id => Number.isSafeInteger(id) && id > 0)) return false
    if (!rows.every((row, index) => row && row.ref === "M" + ids[index] &&
        typeof row.speaker === "string" && /^(you|participant_[1-9]\d*)$/.test(row.speaker) &&
        typeof row.text === "string" && row.text.length > 0)) return false
    return rows.reduce((sum, row) => sum + Array.from(row.text).length, 0) <= 2400 &&
      rows.some(row => row.ref === data.effective_plan.context?.reply_to_ref && row.speaker !== "you")
  }

  planBeautifyScope(parent, quick, copy) {
    if (!quick?.canChangeRequestOverrides() || !quick.element.dataset.quickBeautifyContextPreviewUrl) return
    const contextual = quick.usesContext()
    parent.append(this.planElement("p", "sd-ai-plan-tip",
      contextual ? copy.scopeContext : copy.scopeOwn))
    if (!quick.supportsContext() && !quick.ownDraftOnly) {
      parent.append(this.planElement("p", "sd-ai-plan-tip", copy.scopePresetOwn))
    }
    if (!quick.supportsContext() && quick.ownDraftOnly) return
    const action = this.planElement("button", "sd-ai-plan-open-canonical",
      contextual || !quick.ownDraftOnly ? copy.scopeChooseOwn : copy.scopeChooseContext)
    action.type = "button"
    action.dataset.planBeautifyScope = ""
    action.addEventListener("click", () => {
      if (!quick.setOwnDraftOnly(!quick.ownDraftOnly)) return
      this.planBodyTarget.replaceChildren()
      void this.reloadPlan().then(() => {
        if (this.planOpen) this.planBodyTarget.querySelector("[data-plan-beautify-scope]")?.focus()
      })
    })
    parent.append(action)
  }

  // Display only exact server projection consistent with the reviewed excerpts.
  // No cached estimate, extra request, or authorization decision here.
  planCapacity(parent, data, copy) {
    const capacity = data.effective_plan?.context?.capacity
    const messages = data.sources, knowledge = data.knowledge_sources || []
    if (capacity?.policy !== "bounded_m_k_v1" || !Array.isArray(messages) ||
        !Array.isArray(knowledge) ||
        ![...messages, ...knowledge].every(row => typeof row?.text === "string")) return
    const m = messages.reduce((sum, row) => sum + Array.from(row.text).length, 0)
    const k = knowledge.reduce((sum, row) => sum + Array.from(row.text).length, 0)
    const used = messages.length + knowledge.length
    const expected = {message_sources: messages.length, knowledge_sources: knowledge.length,
      message_characters: m, knowledge_characters: k, used_sources: used, used_characters: m + k,
      max_sources: 16, max_characters: 2400, remaining_sources: 16 - used,
      remaining_characters: 2400 - m - k}
    if (!Object.entries(expected).every(([key, value]) => value >= 0 && capacity[key] === value)) return
    const section = this.planElement("div", "")
    section.dataset.planCapacity = ""
    section.append(this.planElement("h4", "sd-ai-plan-markdown__heading", copy.capacityTitle))
    this.planPair(section, copy.capacitySources, capacity.used_sources + " / " + capacity.max_sources)
    this.planPair(section, copy.capacityCharacters, capacity.used_characters + " / " + capacity.max_characters)
    this.planPair(section, copy.capacityMessages, capacity.message_sources + " · " + capacity.message_characters)
    this.planPair(section, copy.capacityKnowledge, capacity.knowledge_sources + " · " + capacity.knowledge_characters)
    this.planPair(section, copy.capacityRemaining, capacity.remaining_sources + " · " + capacity.remaining_characters)
    parent.append(section)
  }

  renderPlanCards(data, quickOptions = null, savedInstruction = null) {
    const copy = this.planCopyValue
    const plan = data.effective_plan
    const ctx = plan.context || {}
    const prefs = plan.writing_preferences || {}
    const mode = data.mode
    const grid = this.planElement("div", "sd-ai-plan-grid" +
      (mode === "beautify" ? " sd-ai-plan-grid--beautify" : ""))

    const overview = this.planCard(grid, "file-text", copy.mode, "blue")
    this.planPair(overview, copy.mode, mode === "answer" ? copy.modeAnswer : copy.modeBeautify)
    const contextual = mode === "beautify" && ctx.policy === "draft_reference_context"
    const emptyContext = contextual && data.context_status === "no_relevant_context"
    this.planPair(overview, copy.task,
      mode === "answer" ? copy.taskReadableAnswer :
        contextual ? copy.taskReadableContextual : copy.taskReadableBeautify)
    if (!emptyContext) this.planTaskDetails(overview, plan.task, mode, copy, contextual)
    if (mode === "answer") {
      this.planPair(overview, copy.preferenceSource,
        this.planPreferenceOrigin(plan.preference_origin, copy))
      const settings = this.planCard(grid, "sliders-horizontal", copy.preferences, "violet")
      this.planPair(settings, copy.profile, prefs.profile_id
        ? this.planOptionLabel("profiles", prefs.profile_id) : copy.customProfile)
      this.planPair(settings, copy.style, this.planOptionLabel("styles", prefs.writing_style))
      this.planPair(settings, copy.language, this.planOptionLabel("languages", prefs.language), false, prefs.language)
      this.planPair(settings, copy.tone, this.planOptionLabel("tones", prefs.tone))
      this.planMessageSettingsLink(settings, copy.openMessageSettings)
      this.planAnswerOverrides(settings, plan, copy)

      const goal = this.planCard(grid, "messages", copy.instructionsTitle, "blue")
      this.planInstructionsPreview(goal, mode, plan, copy)

      const coverage = this.planCard(grid, "filter", copy.coverage, "amber")
      this.planPair(coverage, copy.replyTarget, ctx.reply_to_ref, true)
      this.planPair(coverage, copy.included, ctx.included + " / " + ctx.scanned)
      if (ctx.candidate_limit != null) this.planPair(coverage, copy.candidateLimit, ctx.candidate_limit)
      this.planPair(coverage, copy.omitted, ctx.omitted_within_scan)
      this.planPair(coverage, copy.truncated, ctx.truncated)
      coverage.append(this.planElement("p", "sd-ai-plan-warning", copy.fullHistoryWarning))
      this.planCapacity(coverage, data, copy)
      this.planReviewedSources(coverage, data, copy)
      this.planReviewedKnowledge(coverage, data, copy)

    } else {
      const options = plan.one_shot_options || (quickOptions ? {
        preset_id: quickOptions.preset, writing_language: quickOptions.language,
        writing_tone: quickOptions.tone} : {})
      if (!data.room_instruction && ctx.policy === "own_draft_only")
        overview.append(this.planElement("p", "sd-ai-plan-tip", copy.instructionsNotApplied))
      const current = this.planCard(grid, "palette", copy.preferences, "violet")
      this.planPair(current, copy.preset, this.planOptionLabel("styles", options.preset_id))
      this.planPair(current, copy.language,
        this.planOptionLabel("languages", options.writing_language), false, options.writing_language)
      this.planPair(current, copy.tone,
        this.planOptionLabel("tones", options.writing_tone))
      const draft = this.planCard(grid, "pencil", copy.draft, "blue")
      this.planMarkdown(draft, data.draft_preview)
      this.planMessageSettingsLink(current, copy.openMessageSettings)
      const quick = this.application.getControllerForElementAndIdentifier(this.element, "quick-beautify")
      this.planBeautifyScope(overview, quick, copy)
      this.planBeautifyOverrides(current, quick, copy)
      this.planInstructionChoice(grid, quick, savedInstruction, data.room_instruction, copy)
      if (contextual) {
        const coverage = this.planCard(grid, "filter", copy.coverage, "amber")
        this.planPair(coverage, copy.included, ctx.included + " / " + ctx.scanned)
        coverage.append(this.planElement("p", "sd-ai-plan-warning", copy.fullHistoryWarning))
        if (emptyContext) coverage.append(this.planElement("p", "sd-ai-plan-warning", copy.scopeEmpty))
        this.planCapacity(coverage, data, copy)
        if (data.sources.length) this.planReviewedSources(coverage, data, copy)
        this.planReviewedKnowledge(coverage, data, copy)
      }
      const provider = plan.provider_request
      if (provider?.request_metadata) {
        const labels = this.inspectorCopyValue.inspectorLabels || {}
        const values = this.inspectorCopyValue.inspectorValues || {}
        const request = provider.request_metadata
        const model = this.planCard(grid, "sliders-horizontal", labels.model, "blue")
        this.planPair(model, labels.model, provider.model)
        for (const field of ["reasoning_effort", "max_output_tokens", "prompt_version", "provider_storage", "external_tools", "room_instructions_included"]) {
          const value = request[field]
          this.planPair(model, labels["request_" + field],
            value == null ? "—" : (values[String(value)] || String(value)))
        }
        const rules = this.planCard(grid, "file-text", labels.editorial, "violet", true)
        renderPromptTree(rules, request, this.inspectorCopyValue, name => this.planIcon(name))
      }
    }

    if (!emptyContext) {
      const cost = this.planCard(grid, "wallet", copy.budget, "amber")
      this.planPair(cost, copy.reservation, plan.on_paid_request_reservation_usd + " USD", true)
      cost.append(this.planElement("p", "sd-ai-plan-tip", copy.noEstimate))
    }

    const safety = this.planCard(grid, "shield-check", copy.safety, "green")
    safety.append(this.planElement("p", "sd-ai-plan-tip", copy.noSend))
    this.planPair(safety, copy.provider, copy.no)
    this.planPair(safety, copy.autoSend, copy.no)

    if (mode === "beautify") {
      const treeCard = grid.querySelector(".sd-ai-plan-card--wide")
      if (treeCard) grid.append(treeCard)
    }
    this.planBodyTarget.replaceChildren(grid)
  }

  setPlanHeading(title) {
    const heading = this.planPanelTarget.querySelector("[data-generation-heading]")
    if (heading) heading.textContent = title
    this.planPanelTarget.setAttribute("aria-label", title)
  }

  // Same workspace as the free plan. Only the accepted result's server
  // receipt is used here; never recompile using today's room preferences.
  openBeautifyReceipt(quick) {
    if (!this.hasPlanPanelTarget || !this.hasPlanBodyTarget ||
        !quick.lastGenerated || quick.pending || quick.sending) return
    if (this.planOpen && this.planKind === "beautify_receipt") {
      this.hidePlan()
      return
    }
    const hub = this.application.getControllerForElementAndIdentifier(
      this.element, "mobile-composer-hub")
    hub?.closeExisting()
    ++this.planEpoch
    this.planKind = "beautify_receipt"
    const copy = this.inspectorCopyValue
    const labels = copy.inspectorLabels || {}
    const values = copy.inspectorValues || {}
    const details = quick.generationDetails
    const request = details?.request_metadata
    const display = value => value == null ? copy.unknown :
      (values[String(value)] || String(value))
    const grid = this.planElement("div", "sd-ai-plan-grid sd-ai-plan-grid--beautify")
    const overview = this.planCard(grid, "file-text", labels.title, "blue")
    this.planPair(overview, labels.mode, display(details?.mode))
    this.planPair(overview, labels.model, display(details?.model))
    this.planPair(overview, labels.source_count, display(details?.source_count))
    if (details?.instruction_revision != null)
      this.planPair(overview, this.planCopyValue.goalRevision, details.instruction_revision, true)
    const prefs = this.planCard(grid, "palette", this.planCopyValue.preferences, "violet")
    for (const field of ["preset_id", "writing_language", "writing_tone"]) {
      this.planPair(prefs, labels[field], display(details?.[field]), false,
        field === "writing_language" ? details?.[field] : null)
    }
    const usage = this.planCard(grid, "wallet", copy.cost, "amber")
    this.planPair(usage, labels.input_tokens, display(details?.input_tokens))
    this.planPair(usage, labels.output_tokens, display(details?.output_tokens))
    usage.append(this.planElement("p", "sd-ai-plan-tip", quick.costTarget.textContent))
    const model = this.planCard(grid, "sliders-horizontal", labels.model, "blue")
    for (const field of ["reasoning_effort", "max_output_tokens", "prompt_version",
      "provider_storage", "external_tools", "room_instructions_included"]) {
      this.planPair(model, labels["request_" + field], display(request?.[field]))
    }
    if (Array.isArray(details?.source_refs) && details.source_refs.length) {
      const sources = this.planCard(grid, "messages", labels.source_count, "blue")
      sources.append(this.planElement("p", "", details.source_refs.join(", ")))
    }
    const rules = this.planCard(grid, "file-text", labels.editorial, "violet", true)
    renderPromptTree(rules, request, copy, name => this.planIcon(name))
    this.planBodyTarget.replaceChildren(grid)
    this.planBodyTarget.scrollTop = 0
    this.setPlanHeading(labels.title)
    this.planStatusTarget.textContent = quick.modelText === null ? copy.unchanged : copy.ready
    this.planOpen = true
    this.positionPlan()
    this.animatePlan(true)
    this.planButtonTarget.setAttribute("aria-expanded", "true")
    this.planButtonTarget.classList.add("is-active")
    quick.settingsToggleTarget.setAttribute("aria-expanded", "true")
    hub?.markActive("plan")
  }

  async inspectPlan() {
    if (!this.hasPlanButtonTarget || !this.hasPlanPanelTarget ||
        !this.hasPlanBodyTarget || this.pending || this.planSaving) return
    // A settings dialog is the current focus owner. Never open a second UI.
    if (this.element.querySelector("#sd-ai-context-studio[open]")) return
    if (this.planOpen) {
      this.hidePlan()
      return
    }
    this.planKind = "prepared"
    this.setPlanHeading(this.planCopyValue.title)
    this.planBodyTarget.replaceChildren()
    this.planOpen = true
    this.positionPlan()
    this.animatePlan(true)
    this.planButtonTarget.setAttribute("aria-expanded", "true")
    this.planButtonTarget.classList.add("is-active")
    await this.reloadPlan()
  }

  async restoreVisibleAnswerPlan() {
    const resume = this.visibilityRestore
    if (!resume || document.hidden || !this.planOpen || this.planKind !== "prepared" ||
        this.pending || this.planSaving || this.generated || this.editor().value.trim()) return
    const epoch = this.planEpoch
    const current = () => this.visibilityRestore === resume && !document.hidden &&
      this.element.isConnected && this.planOpen && this.planKind === "prepared" &&
      !this.pending && !this.generated && !this.editor().value.trim() &&
      this.answerSelection === resume.selection && this.answerKnowledge === resume.knowledge &&
      this.answerOverrides === resume.overrides
    this.planStatusTarget.textContent = this.planCopyValue.checking
    await this.refresh({preserveReview: true})
    if (!current() || epoch !== this.planEpoch || !this.access?.ready ||
        this.goal?.current_revision !== resume.goalRevision) {
      if (this.visibilityRestore === resume && !document.hidden) {
        this.visibilityRestore = null
        if (this.planOpen) this.planStatusTarget.textContent = this.planCopyValue.invalid
      }
      return
    }
    const ok = await this.reloadPlan(null, {expectedPlan: resume, accept: current})
    if (this.visibilityRestore !== resume) return
    this.visibilityRestore = null
    if (ok && this.planOpen) this.planBodyTarget.scrollTop = resume.scrollTop
  }

  async reloadPlan(proposedSelection = null, {allowClosed = false, defaultContext = false,
    resetSelection = false, proposedKnowledge = null, expectedPlan = null, accept = () => true,
    onCapacityExceeded = () => {}} = {}) {
    if ((!this.planOpen && !allowClosed) || this.pending ||
        (this.planOpen && this.planKind === "beautify_receipt")) return false
    this.answerReview = null
    this.visibleAnswerPlan = null
    if (!expectedPlan) this.visibilityRestore = null
    const nonce = ++this.planEpoch
    const startedAt = Date.now()
    const draft = this.editor().value
    const mode = draft.trim() ? "beautify" : "answer"
    if (proposedKnowledge && mode !== "answer") return false
    const knowledge = proposedKnowledge || this.answerKnowledge
    const copy = this.planCopyValue
    // Preserve the current working controls while checking the next plan.
    // Replacing them with an empty panel caused a disruptive visible flash.
    const scrollTop = this.planBodyTarget.scrollTop
    const previousNotice = this.planNotice
    // On a fresh check, never continue showing stale source text.
    this.clearPlanSourceReview()
    this.planStatusTarget.textContent = proposedSelection ?
      copy.sourcesSaving : copy.checking
    let quick = null
    let savedInstruction = null
    try {
      let quickKey = null
      let quickOptions = null
      let quickKnowledge = null
      let quickKnowledgeKey = null
      let contextualBeautify = false
      let preview = {mode, draft_text: draft}
      if (mode === "answer") {
        if (!this.goal || !this.access) await this.refresh({preserveReview: true})
        if (nonce !== this.planEpoch || this.editor().value !== draft) return
        if (!this.goal?.configured) throw new Error("goalMissing")
        if (!this.access?.ready) throw new Error("consentMissing")
        const selected = defaultContext ? null : proposedSelection || this.answerSelection
        if (selected && selected.goalRevision !== this.goal.current_revision) throw new Error("invalid")
        preview = this.answerReviewInput(selected, knowledge)
      } else {
        quick = this.application.getControllerForElementAndIdentifier(
          this.element, "quick-beautify")
        const options = quick?.currentOptions() || {}
        quickOptions = options
        quickKey = quick?.optionsKey(options)
        preview = {...preview, preset_id: options.preset || "polish_clarity",
          writing_language: options.language || "auto",
          writing_tone: options.tone || "neutral"}
        quickKnowledgeKey = quick?.knowledgeKey()
        contextualBeautify = Boolean(quick?.usesContext(options))
        if (contextualBeautify) {
          quickKnowledge = quick.beautifyKnowledge
          if (this.planOpen) {
            savedInstruction = await this.currentInstructionForPlan()
            if (nonce !== this.planEpoch || this.editor().value !== draft ||
                quick.optionsKey() !== quickKey || quick.knowledgeKey() !== quickKnowledgeKey) return false
          }
          preview = {...preview, contextual: true, ...quick.knowledgePayload(quickKnowledge),
            ...quick.historyPayload(), ...quick.instructionPayload()}
        } else {
          if (!quick?.ownDraftOnly && (quick?.beautifyKnowledge?.length || quick?.beautifyHistory ||
              quick?.beautifyInstructionRevision != null)) throw new Error("invalid")
          if (quick?.element.dataset.aiDraftWorkingPreviewUrl) preview.working_copy = true
        }
      }
      const csrf = document.querySelector('meta[name="csrf-token"]')?.content
      if (!csrf) throw new Error("unavailable")
      const response = await fetch(this.previewUrlValue, {
        method: "POST", credentials: "same-origin", cache: "no-store",
        headers: {"Content-Type": "application/json", Accept: "application/json",
          "X-CSRF-Token": csrf},
        body: JSON.stringify({preview})
      })
      const data = await response.json().catch(() => ({}))
      if (nonce !== this.planEpoch || !this.element.isConnected ||
          this.editor().value !== draft || (quick && quick.optionsKey() !== quickKey) ||
          (quick && quick.knowledgeKey() !== quickKnowledgeKey) ||
          (mode === "answer" && knowledge.length && document.hidden) || !accept()) return false
      if (!response.ok) {
        if (response.status === 422 && data.error === "context_capacity_exceeded") {
          onCapacityExceeded()
          throw new Error("capacityExceeded")
        }
        throw new Error(data.error === "context_consent_required" ?
          "consentMissing" : data.error === "invalid_or_stale_input" ? "invalid" : "unavailable")
      }
      const plan = data.effective_plan
      if (data.mode !== mode || !plan || plan.schema_version !== 1 ||
          plan.provider_called !== false || plan.budget_reserved !== false ||
          data.message_sent !== false || data.automatic_send_active !== false ||
          !Array.isArray(data.sources) || !Array.isArray(data.source_ids)) {
        throw new Error("unavailable")
      }
      if (contextualBeautify) {
        if (data.context_status === "no_relevant_context") {
          if (!quick.validEmptyContextPreview(data, draft, quickOptions)) throw new Error("invalid")
        } else {
          if (!quick.validKnowledgePreview(data, draft, quickKnowledge)) throw new Error("invalid")
          readPreparedSpendReview(data)
        }
      } else if (mode === "beautify" && quick?.element.dataset.aiDraftWorkingPreviewUrl) {
        quick.ownReview(data, draft, quickOptions, startedAt)
      }
      let review = null
      if (mode === "answer") {
        review = readPreparedSpendReview(data)
        if (data.goal_revision !== preview.expected_goal_revision ||
            !this.validPlanSources(data) || !this.validKnowledgeReview(data, knowledge) ||
            typeof data.source_token !== "string" || !data.source_token || !review) {
          throw new Error("invalid")
        }
        if (expectedPlan && (data.goal_revision !== expectedPlan.goalRevision ||
            data.effective_plan.context?.reply_to_ref !== expectedPlan.target ||
            data.source_ids.length !== expectedPlan.ids.length ||
            data.source_ids.some((id, index) => id !== expectedPlan.ids[index]))) {
          throw new Error("invalid")
        }
        // A new exact selection gets its own server receipt. Keep the
        // automatic subset cache separate; never reuse an exact token as
        // permission to enlarge a later selection.
        if (proposedSelection) {
          const ids = data.source_ids
          const targetRef = plan.context?.reply_to_ref
          const target = data.sources.find(row => row.ref === targetRef && row.speaker !== "you")
          const targetId = Number(targetRef?.slice(1))
          if (!review || ids.length !== proposedSelection.ids.length ||
              new Set(ids).size !== ids.length ||
              ids.some(id => !Number.isSafeInteger(id) || !proposedSelection.ids.includes(id)) ||
              !target || !ids.includes(targetId) ||
              (proposedSelection.targetId && proposedSelection.targetId !== targetId)) {
            throw new Error("invalid")
          }
          this.answerSelection = {sourceToken: data.source_token, ids: [...ids],
            targetId, goalRevision: data.goal_revision}
        }
        if (proposedKnowledge) this.answerKnowledge = proposedKnowledge
        if (!preview.selected_ids) {
          this.planFullSources = data.sources.map(row => ({...row}))
          this.planSourceToken = data.source_token
          if (resetSelection) this.answerSelection = null
        }
      }
      if (proposedSelection) {
        this.planNotice = {kind: "sources", text: copy.sourcesSaved
          .replace("{count}", String(data.source_ids.length))
          .replace("{target}", data.effective_plan.context.reply_to_ref)}
      }
      if (this.planOpen) {
        this.renderPlanCards(data, quickOptions, savedInstruction)
        if (mode === "answer" && knowledge.length && !defaultContext) {
          this.visibleAnswerPlan = {ids: [...data.source_ids], target: plan.context.reply_to_ref,
            goalRevision: data.goal_revision, selection: this.answerSelection,
            knowledge: this.answerKnowledge, overrides: this.answerOverrides}
        }
        if (mode === "beautify" && !contextualBeautify) quick?.cacheOwnPlan(data, draft, quickOptions, startedAt)
        // A background Context Studio validation is not a displayed spend
        // review. Only the canonical Plan can arm the explicit next click.
        if (review && !defaultContext && JSON.stringify(preview) === JSON.stringify(this.answerReviewInput())) {
          this.answerReview = {identity: review, key: JSON.stringify(preview),
            expiresAt: startedAt + 540000}
        }
      }
      this.planBodyTarget.scrollTop = scrollTop
      this.planStatusTarget.textContent = copy.ready
      return true
    } catch (error) {
      if (nonce !== this.planEpoch || !this.element.isConnected) return false
      const key = ["goalMissing", "consentMissing", "invalid", "capacityExceeded"].includes(error.message) ?
        error.message : "unavailable"
      this.planStatusTarget.textContent = key === "capacityExceeded" ? copy.capacityExceeded :
        proposedSelection ? copy.sourceApplyFailed : copy[key]
      // On failure preserve the old selection, the existing checkboxes and
      // the exact user choices; the server has not accepted any new contract.
      this.planNotice = previousNotice
      // A stale selected revision is never replaced or silently omitted.
      // Retain a path to explicit clear/reselect even if the preview failed.
      if (this.planOpen && quick?.element.dataset.quickBeautifyContextPreviewUrl) {
        const grid = this.planElement("div", "sd-ai-plan-grid sd-ai-plan-grid--beautify")
        const scope = this.planCard(grid, "file-text", copy.mode, "blue")
        this.planBeautifyScope(scope, quick, copy)
        this.planInstructionChoice(grid, quick, savedInstruction, null, copy)
        this.planBodyTarget.replaceChildren(grid)
      }
      return false
    }
  }

  // Context Studio is the ONLY source-selection editor. This controller
  // remains the single owner of the signed, revalidated Answer contract.
  async clearContextSelection(accept = () => true, onCapacityExceeded = () => {}) {
    if (this.pending || this.editor().value.trim()) return false
    return await this.reloadPlan(null, {allowClosed: true, defaultContext: true,
      resetSelection: true, accept, onCapacityExceeded})
  }

  async applyContextSelection(selection, accept = () => true, onCapacityExceeded = () => {}) {
    if (!selection || this.pending || this.editor().value.trim()) return false
    return await this.reloadPlan(selection, {allowClosed: true, accept, onCapacityExceeded})
  }

  // Same top-edge drag direction as both independent message editor grips.
  planHeight(height) {
    const min = 210
    const max = Math.max(min, Math.min(720, window.innerHeight * .78))
    this.planPanelTarget.style.height = Math.round(Math.min(max, Math.max(min, height))) + "px"
  }

  beginPlanResize(event) {
    if (event.button !== 0 || !this.planOpen) return
    event.preventDefault()
    this.finishPlanEntrance()
    this.planDrag = {id: event.pointerId, y: event.clientY,
      height: this.planPanelTarget.getBoundingClientRect().height}
    event.currentTarget.setPointerCapture(event.pointerId)
  }

  dragPlanResize(event) {
    if (!this.planDrag || this.planDrag.id !== event.pointerId) return
    this.planHeight(this.planDrag.height + this.planDrag.y - event.clientY)
  }

  endPlanResize(event) {
    if (!this.planDrag || this.planDrag.id !== event.pointerId) return
    const grip = event.currentTarget
    if (grip.hasPointerCapture(event.pointerId)) grip.releasePointerCapture(event.pointerId)
    this.planDrag = null
  }

  resizePlanWithKeyboard(event) {
    if (!["ArrowUp", "ArrowDown", "Home", "End"].includes(event.key) ||
        !this.planOpen) return
    event.preventDefault()
    this.finishPlanEntrance()
    const height = this.planPanelTarget.getBoundingClientRect().height
    this.planHeight(event.key === "Home" ? 210 :
      event.key === "End" ? window.innerHeight * .78 :
      height + (event.key === "ArrowUp" ? 24 : -24))
  }

  async preview() {
    this.hideReadiness()
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content
    if (!csrf || !this.goal?.configured || !this.access?.ready ||
        this.editor().value.trim()) return
    const epoch = ++this.epoch
    const original = this.editor().value
    this.pending = true
    this.render()
    this.discard({preserveOverrides: true})
    this.resultHeadingTarget.textContent = this.text("privacy")
    this.statusTarget.textContent = this.text("preparing")
    try {
      const res = await fetch(this.previewUrlValue, {
        method: "POST", credentials: "same-origin", cache: "no-store",
        headers: {"Content-Type": "application/json", Accept: "application/json",
          "X-CSRF-Token": csrf},
        body: JSON.stringify({preview: this.answerReviewInput()})
      })
      const data = await res.json().catch(() => ({}))
      if (!res.ok) throw new Error(data.error || "unavailable")
      if (epoch !== this.epoch || !this.element.isConnected ||
          this.editor().value !== original) return
      if (data.mode !== "answer" || data.provider_called !== false ||
          data.budget_reserved !== false || data.message_sent !== false ||
          data.automatic_send_active !== false || !Array.isArray(data.sources) ||
          !Array.isArray(data.source_ids)) throw new Error("unavailable")
      if (!this.validPlanSources(data) || !this.validKnowledgeReview(data, this.answerKnowledge)) {
        throw new Error("invalid_or_stale_input")
      }
      const lines = [this.text("goal") + ": " + data.goal_purpose,
        this.text("sources") + ": " + data.source_ids.length]
      for (const item of data.sources) {
        lines.push(item.ref + " · " + item.speaker + "\n" + item.text)
      }
      for (const row of data.knowledge_sources || []) {
        lines.push(row.ref + " · " + this.planCopyValue.knowledgeVersion.replace("{revision}", String(row.revision)) + "\n" + row.text)
      }
      this.resultTextTarget.textContent = lines.join("\n\n")
      this.resultTarget.dataset.mode = "preview"
      this.resultTarget.hidden = false
      this.statusTarget.textContent = this.text("previewReady")
    } catch (e) {
      if (epoch !== this.epoch || !this.element.isConnected) return
      const key = e.message === "context_consent_required" ? "missingConsent" :
        e.message === "invalid_or_stale_input" ? "stale" : "unavailable"
      this.statusTarget.textContent = key === "missingConsent"
        ? this.text(key, {granted: this.access?.granted ?? 0,
          members: this.access?.members ?? 0}) : this.text(key)
    } finally {
      this.pending = false
      const finalStatus = this.statusTarget.textContent
      this.render()
      // Keep the specific denial reason, not a generic 'stale' response.
      if (epoch === this.epoch) this.statusTarget.textContent =
        this.resultTarget.hidden ? finalStatus : this.text("previewReady")
    }
  }

  canSend() {
    const candidate = this.hasCandidateTarget ? this.candidateTarget.value : ""
    return this.element.dataset.personalAiEnabled === "true" &&
      !this.pending && !this.needsRegeneration &&
      this.generated !== null && candidate.trim().length > 0 &&
      candidate.length <= 5000 && new TextEncoder().encode(candidate).length <= 20000
  }

  candidateChanged() {
    this.resizeCandidate()
    this.sendAiTarget.disabled = !this.canSend()
  }

  updateAiActions() {
    if (this.hasStaleNoticeTarget) this.staleNoticeTarget.hidden = !this.generated || !this.needsRegeneration
    if (this.hasSendAiTarget) this.sendAiTarget.disabled = !this.canSend()
  }

  // Persisted preference changes invalidate Send, not the historical snapshot.
  settingsChanged() {
    this.invalidateAnswerReview()
    if (this.planOpen && this.planKind === "prepared" && !this.planSaving) void this.reloadPlan()
    if (this.generated) {
      this.needsRegeneration = true
      this.updateAiActions()
    }
  }

  toggleInspector() {
    if (!this.generated || !this.hasInspectorTarget) return
    const panel = this.inspectorTarget
    const opening = panel.hidden
    if (opening) {
      const details = this.generated.details
      const labels = this.inspectorCopyValue.inspectorValues || {}
      panel.querySelectorAll("[data-answer-generation-field]").forEach(node => {
        const field = node.dataset.answerGenerationField
        const value = field.startsWith("request.") ? details?.request_metadata?.[field.slice(8)] : details?.[field]
        node.textContent = Array.isArray(value) ? (value.length ? value.join(", ") : (labels.none || "—")) :
          value == null ? this.inspectorCopyValue.unknown : (labels[String(value)] || String(value))
        if (field === "writing_language") prependLanguageFlag(node, value)
      })
    }
    panel.hidden = !opening
    this.settingsTarget.setAttribute("aria-expanded", String(opening))
  }

  // Mirror the lower human composer: Enter sends the explicitly selected AI
  // candidate, while Shift+Enter inserts a newline. Never invoke native Send.
  submitOnEnter(event) {
    if (event.key !== "Enter" || event.shiftKey || event.ctrlKey ||
        event.altKey || event.metaKey || event.isComposing || event.repeat ||
        window.matchMedia("(pointer: coarse)").matches || !this.canSend()) return
    event.preventDefault()
    this.form?.requestSubmit(this.sendAiTarget)
  }

  resizeCandidate() {
    if (!this.hasCandidateTarget || this.candidateTarget.hidden ||
        this.customAiHeight) return
    const editor = this.candidateTarget
    editor.style.height = "auto"
    const max = Math.max(90, window.innerHeight * .32)
    editor.style.height = Math.min(Math.max(editor.scrollHeight, 60), max) + "px"
  }

  alignTwin() {
    if (!this.hasComposerTarget || this.composerTarget.hidden ||
        this.candidateTarget.hidden) return
    const humanField = this.element.querySelector(
      ".composer-controls .sd-composer-editor-field")
    const humanSend = this.element.querySelector(
      ".composer-controls button.composer-send")
    if (!humanField || !humanSend) return
    const row = this.composerTarget
    const a = row.getBoundingClientRect()
    const field = humanField.getBoundingClientRect()
    const send = humanSend.getBoundingClientRect()
    const gap = Math.max(0, send.left - field.right)
    const right = Math.max(0, a.right - send.right)
    const minEditor = 35
    const maxLeft = Math.max(0, a.width - right - send.width - 2 * gap - minEditor)
    const left = Math.min(Math.max(0, field.left - a.left - gap), maxLeft)
    row.style.setProperty("--sd-ai-twin-left", left + "px")
    row.style.setProperty("--sd-ai-twin-gap", gap + "px")
    row.style.setProperty("--sd-ai-twin-right", right + "px")
    row.style.setProperty("--sd-ai-twin-send-width", send.width + "px")
    row.style.setProperty("--sd-ai-twin-send-height", send.height + "px")
  }

  beginResize(event) {
    if (event.button !== 0 || this.candidateTarget.hidden) return
    event.preventDefault()
    this.drag = {id: event.pointerId, y: event.clientY,
      height: this.candidateTarget.getBoundingClientRect().height}
    event.currentTarget.setPointerCapture(event.pointerId)
  }

  setAiHeight(height) {
    const max = Math.max(90, window.innerHeight * .46)
    this.candidateTarget.style.height =
      Math.min(max, Math.max(60, height)) + "px"
    this.customAiHeight = true
  }

  dragResize(event) {
    if (!this.drag || this.drag.id !== event.pointerId) return
    this.setAiHeight(this.drag.height + this.drag.y - event.clientY)
  }

  endResize(event) {
    if (!this.drag || this.drag.id !== event.pointerId) return
    const grip = event.currentTarget
    if (grip.hasPointerCapture(event.pointerId)) grip.releasePointerCapture(event.pointerId)
    this.drag = null
  }

  resizeWithKeyboard(event) {
    if (!["ArrowUp", "ArrowDown", "Home", "End"].includes(event.key) ||
        this.candidateTarget.hidden) return
    event.preventDefault()
    const h = this.candidateTarget.getBoundingClientRect().height
    const next = event.key === "Home" ? 60 : event.key === "End"
      ? window.innerHeight * .46 : h + (event.key === "ArrowUp" ? 24 : -24)
    this.setAiHeight(next)
  }

  discard({preserveOverrides = false} = {}) {
    if (!preserveOverrides) {
      this.invalidateAnswerReview()
      this.answerOverrides = Object.freeze({})
      if (this.planOpen && this.planKind === "prepared") this.hidePlan()
    }
    this.generated = null
    if (this.hasInspectorTarget) {
      this.inspectorTarget.hidden = true
      this.inspectorTarget.querySelectorAll("[data-answer-generation-field]").forEach(node => { node.textContent = "—" })
      this.inspectorTarget.querySelectorAll("details").forEach(node => { node.open = false })
    }
    if (this.hasSettingsTarget) this.settingsTarget.setAttribute("aria-expanded", "false")
    this.needsRegeneration = false
    this.customAiHeight = false
    this.aiSubmission = null
    if (this.hasCandidateTarget) {
      this.candidateTarget.value = ""
      this.candidateTarget.hidden = true
    }
    if (this.hasSendAiTarget) this.sendAiTarget.hidden = true
    if (this.hasCandidateHeadTarget) this.candidateHeadTarget.hidden = true
    if (this.hasCostTarget) {
      this.costTarget.hidden = true
      this.costTarget.textContent = ""
    }
    if (this.hasCandidateLabelTarget) this.candidateLabelTarget.hidden = true
    if (this.hasComposerTarget) this.composerTarget.hidden = true
    if (this.hasCandidateTarget) this.candidateTarget.style.height = ""
    this.updateAiActions()
    if (this.hasResultTarget) {
      this.resultTarget.hidden = true
      delete this.resultTarget.dataset.mode
    }
    if (!preserveOverrides) this.render()
  }

  async generate() {
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content
    if (this.element.dataset.personalAiEnabled !== "true" || !csrf || !this.hasGenerateUrlValue ||
        this.pending || this.planSaving || !this.goal?.configured || !this.access?.ready) return
    const review = this.currentAnswerReview()
    if (!review) return
    this.answerReview = null
    const goalRevision = this.goal.current_revision
    const selection = this.answerSelection?.goalRevision === goalRevision ?
      {...this.answerSelection} : null
    const overrides = this.answerOverridePayload()
    const knowledgeIds = this.answerKnowledge.map(row => row.id)
    const epoch = ++this.epoch
    this.pending = true
    this.discard({preserveOverrides: true})
    this.hidePlan()
    this.render()
    this.statusTarget.textContent = this.text("generating")
    try {
      const response = await fetch(this.generateUrlValue, {
        method: "POST", credentials: "same-origin", cache: "no-store",
        headers: {"Content-Type": "application/json", Accept: "application/json",
          "X-CSRF-Token": csrf},
        body: JSON.stringify({answer: {
          confirmed: "1", draft_text: "", goal_source: "room_instructions",
          expected_goal_revision: goalRevision, request_id: review.identity.requestId,
          prepared_review_token: review.identity.token,
          ...overrides,
          ...(knowledgeIds.length ? {knowledge_ids: knowledgeIds} : {}),
          ...(selection ? {source_token: selection.sourceToken,
            selected_ids: selection.ids, reply_target_id: selection.targetId} : {})
        }})
      })
      const data = await response.json().catch(() => ({}))
      if (!response.ok) throw new Error(data.error || "provider_unavailable")
      if (epoch !== this.epoch || !this.element.isConnected) return
      if (data.mode !== "answer" || data.message_sent !== false ||
          data.automatic_send_active !== false || data.goal_revision !== goalRevision ||
          typeof data.text !== "string" || !data.text.trim() || data.text.length > 5000 ||
          typeof data.provenance_token !== "string" || data.provenance_token.length < 20 ||
          !Array.isArray(data.source_ids) || !data.source_ids.length ||
          typeof data.cost_usd !== "string" ||
          data.synthetic !== this.syntheticValue) throw new Error("provider_unavailable")
      if (this.syntheticValue &&
          (data.provider_called !== false || data.budget_reserved !== false ||
           data.cost_usd !== "0.000000" || data.model !== "synthetic-local-no-ai")) {
        throw new Error("provider_unavailable")
      }
      if (!this.syntheticValue &&
          (data.provider_called !== true || data.budget_reserved !== true)) {
        throw new Error("provider_unavailable")
      }
      const knowledgeRefs = data.generation_details?.knowledge_refs
      if (knowledgeIds.length ? (!Array.isArray(knowledgeRefs) ||
          knowledgeRefs.length !== knowledgeIds.length ||
          !knowledgeIds.every((id, i) => knowledgeRefs[i] === "K" + id)) :
          knowledgeRefs !== undefined) throw new Error("invalid_or_stale_input")
      if (overrides.writing_overrides) {
        const returned = data.generation_details?.writing_overrides
        if (!returned || Object.keys(returned).length !== Object.keys(overrides.writing_overrides).length ||
            !Object.entries(overrides.writing_overrides).every(([key, value]) => returned[key] === value)) {
          throw new Error("invalid_or_stale_input")
        }
      }
      this.generated = {source: data.text, proof: data.provenance_token,
        goalRevision, sourceIds: data.source_ids,
        details: data.generation_details ? Object.freeze({...data.generation_details}) : null}
      this.resultHeadingTarget.textContent =
        this.text(this.syntheticValue ? "syntheticResultTitle" : "aiResultTitle")
      this.resultTextTarget.textContent =
        this.text(this.syntheticValue ? "syntheticResultMeta" : "aiResultMeta", {
          model: data.model || "xAI", cost: data.cost_usd,
          count: data.source_ids.length
        })
      // The diagnostics remain available on hover, not above the editor.
      if (this.hasSettingsTarget) {
        this.settingsTarget.title = this.inspectorCopyValue.inspectorLabels.title + " · " +
          this.text("auditTooltip", {model: data.model, cost: data.cost_usd,
            count: data.source_ids.length})
      }
      // Same visible actual charge as Beautify, never for free preview.
      this.costTarget.textContent = "$" + data.cost_usd
      this.costTarget.hidden = false
      this.candidateHeadTarget.hidden = false
      this.resultTarget.dataset.costUsd = data.cost_usd
      this.resultTarget.dataset.sourceCount = String(data.source_ids.length)
      this.candidateTarget.value = data.text
      this.candidateTarget.hidden = false
      this.candidateLabelTarget.hidden = false
      this.composerTarget.hidden = false
      this.sendAiTarget.hidden = false
      this.sendAiTarget.disabled = !this.canSend()
      this.resultTarget.dataset.mode = "candidate"
      this.resultTarget.hidden = false
      this.resizeCandidate()
      this.alignTwin()
      this.statusTarget.textContent = this.text(this.syntheticValue ? "syntheticCandidateReady" : "candidateReady")
      this.updateAiActions()
    } catch (e) {
      if (epoch !== this.epoch || !this.element.isConnected) return
      const key = ["context_consent_required", "invalid_or_stale_input",
        "budget_unavailable", "provider_unavailable"].includes(e.message) ?
        e.message : "provider_unavailable"
      this.statusTarget.textContent = this.text(key)
    } finally {
      const finalMessage = this.statusTarget.textContent
      this.pending = false
      this.render()
      if (epoch === this.epoch) this.statusTarget.textContent =
        this.generated ? this.text(this.syntheticValue ? "syntheticCandidateReady" : "candidateReady") : finalMessage
      if (this.hasSendAiTarget) this.sendAiTarget.disabled = !this.canSend()
    }
  }

  beforeSubmit(event) {
    this.aiSubmission = null
    if (event.submitter !== this.sendAiTarget) return
    if (event.defaultPrevented || !this.canSend()) {
      event.preventDefault()
      return
    }
    this.aiSubmission = {
      body: this.candidateTarget.value,
      source: this.generated.source,
      proof: this.generated.proof
    }
  }

  formData(event) {
    if (!this.aiSubmission) return
    // The top AI arrow sends ONLY its reviewed text. Files or a reply target
    // queued in the lower human composer must never be attached implicitly.
    event.formData.delete("message[attachments][]")
    event.formData.delete("message[reply_to_id]")
    event.formData.set("message[send_variant]", "ai")
    event.formData.set("message[ai_body]", this.aiSubmission.body)
    event.formData.set("message[ai_source]", this.aiSubmission.source)
    event.formData.set("message[ai_proof]", this.aiSubmission.proof)
  }

  submitEnd(event) {
    this.aiSubmission = null
    if (event.detail.success) this.discard()
  }
}
