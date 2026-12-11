import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/confirmation_dialog"
import { armComposerDraftDiscard, composerDraftNavigationFailed } from "../lib/composer_draft_browser"

// The directory is a read-only membership snapshot, not an authorization
// token. The chosen row is rechecked before Turbo visits the normal ACL route.
export default class extends Controller {
  static targets = ["trigger", "panel", "notice"]
  static values = { url: String, roomId: Number, copy: Object }

  connect() {
    this.room = this.element.closest("#single_room")
    this.groups = new Map()
    this.opened = false
    this.selection = null
    this.visiting = false
    this.visitUrl = null
    this.supportsPopover = typeof this.panelTarget.showPopover === "function"
    if (this.supportsPopover) this.panelTarget.popover = "manual"
    this.onRow = event => this.select(event)
    this.panelTarget.addEventListener("click", this.onRow)
    this.triggerTarget.disabled = !this.room
    this.close()
  }

  disconnect() {
    this.panelTarget.removeEventListener("click", this.onRow)
    this.close()
    this.releaseVisit()
  }

  toggle(event) {
    event.preventDefault()
    if (this.selection || this.visiting) return
    if (this.opened) { this.close(); return }
    this.notice("")
    this.opened = true
    this.panelTarget.hidden = false
    this.triggerTarget.setAttribute("aria-expanded", "true")
    if (this.supportsPopover) {
      try { this.panelTarget.showPopover() }
      catch (_) {
        this.supportsPopover = false
        this.panelTarget.removeAttribute("popover")
      }
    }
    this.position()
    for (const visibility of ["private", "public"]) {
      const group = this.panelTarget.querySelector('[data-room-switcher-group="' + visibility + '"]')
      if (!group) { this.close(); return }
      const state = {group, visibility, cursor: null, ids: new Set(), request: null}
      this.groups.set(visibility, state)
      void this.load(state)
    }
  }

  position() {
    if (!this.opened) return
    const rect = this.triggerTarget.getBoundingClientRect()
    const width = Math.min(320, window.innerWidth - 16)
    this.panelTarget.style.left = Math.max(8, Math.min(rect.left, window.innerWidth - width - 8)) + "px"
    this.panelTarget.style.top = (rect.bottom + 6) + "px"
    this.panelTarget.style.maxHeight = Math.max(80, Math.min(440, window.innerHeight - rect.bottom - 14)) + "px"
  }

  close() {
    this.opened = false
    this.selection?.abort()
    this.selection = null
    for (const state of this.groups.values()) state.request?.abort()
    this.groups.clear()
    if (!this.hasPanelTarget || !this.hasTriggerTarget) return
    if (this.supportsPopover && this.panelTarget.matches(":popover-open")) this.panelTarget.hidePopover()
    this.panelTarget.hidden = true
    this.triggerTarget.setAttribute("aria-expanded", "false")
    for (const group of this.panelTarget.querySelectorAll("[data-room-switcher-group]")) {
      group.querySelector("[data-room-switcher-list]").replaceChildren()
      const status = group.querySelector("[data-room-switcher-group-status]")
      status.textContent = ""
      status.hidden = true
      const more = group.querySelector("[data-room-switcher-more]")
      more.hidden = true
      more.disabled = false
    }
  }

  outside(event) {
    // Dismiss on pointerdown, not a bubbling click after a modal Cancel.
    // Modal settlement may clear selection before the click reaches window.
    if (event.target.closest?.("#sd-confirm-dialog")) return
    if (this.opened && !this.selection && !this.element.contains(event.target)) this.close()
  }

  escape(event) {
    if (!this.opened || this.selection) return
    event.preventDefault()
    event.stopPropagation()
    this.close()
    this.triggerTarget.focus({preventScroll: true})
  }

  invalidate() {
    if (!this.opened && !this.selection) return
    this.close()
    this.notice(this.copyValue.changed)
  }

  visibility() { if (document.hidden) this.close() }
  beforeCache() { this.close(); this.notice("") }

  async page(visibility, currentId, cursor, signal) {
    const url = new URL(this.urlValue, location.origin)
    if (url.origin !== location.origin) throw new Error("Invalid room directory")
    url.searchParams.set("visibility", visibility)
    url.searchParams.set("current_id", String(currentId))
    if (cursor !== null) url.searchParams.set("after_id", String(cursor))
    const response = await fetch(url, {
      credentials: "same-origin", cache: "no-store", redirect: "error",
      headers: {Accept: "application/json"}, signal
    })
    if (!response.ok || !response.headers.get("Content-Type")?.includes("application/json"))
      throw new Error("Room directory unavailable")
    const data = await response.json()
    if (data.visibility !== visibility || !Array.isArray(data.rooms) ||
        data.rooms.length > 50 || !(data.next_after_id === null ||
          (Number.isSafeInteger(data.next_after_id) && data.next_after_id > (cursor || 0))))
      throw new Error("Invalid room directory")
    if (data.current !== null && (!this.rowUrl(data.current) || data.current.id !== currentId))
      throw new Error("Invalid current room")
    if (data.rooms.some(row => !this.rowUrl(row) || row.id === currentId))
      throw new Error("Invalid room row")
    return data
  }

  rowUrl(row) {
    if (!row || !Number.isSafeInteger(row.id) || row.id < 1 ||
        typeof row.label !== "string" || !row.label.trim() || typeof row.path !== "string") return null
    let url
    try { url = new URL(row.path, location.origin) } catch (_) { return null }
    if (url.origin !== location.origin || url.pathname !== "/rooms/" + row.id ||
        url.search || url.hash || url.username || url.password) return null
    return url
  }

  status(state, text) {
    const status = state.group.querySelector("[data-room-switcher-group-status]")
    status.textContent = text
    status.hidden = !text
  }

  async load(state) {
    if (!this.opened || state.request) return
    const request = new AbortController()
    state.request = request
    const list = state.group.querySelector("[data-room-switcher-list]")
    const more = state.group.querySelector("[data-room-switcher-more]")
    more.disabled = true
    this.status(state, this.copyValue.loading)
    try {
      const data = await this.page(state.visibility, this.roomIdValue, state.cursor, request.signal)
      if (!this.opened || this.groups.get(state.visibility) !== state || request.signal.aborted) return
      const rows = state.cursor === null && data.current ? [data.current, ...data.rooms] : data.rooms
      for (const row of rows) {
        if (state.ids.has(row.id)) continue
        state.ids.add(row.id)
        const link = document.createElement("a")
        link.className = "sd-conversation-tools__row"
        link.href = this.rowUrl(row).href
        link.dataset.turbo = "false"
        link.dataset.roomSwitcherRow = String(row.id)
        link.dataset.roomSwitcherVisibility = state.visibility
        link.textContent = row.label
        if (row.id === this.roomIdValue) link.setAttribute("aria-current", "page")
        list.append(link)
      }
      state.cursor = data.next_after_id
      more.hidden = state.cursor === null
      more.textContent = this.copyValue.more
      this.status(state, state.ids.size ? "" : this.copyValue.empty)
    } catch (_) {
      if (request.signal.aborted || this.groups.get(state.visibility) !== state) return
      // Never retain a partially authorized old list on a failed refresh.
      list.replaceChildren()
      state.ids.clear()
      state.cursor = null
      more.hidden = false
      more.textContent = this.copyValue.retry
      this.status(state, this.copyValue.unavailable)
    } finally {
      if (this.groups.get(state.visibility) === state) {
        state.request = null
        more.disabled = false
      }
    }
  }

  more(event) {
    const visibility = event.currentTarget.closest("[data-room-switcher-group]")?.dataset.roomSwitcherGroup
    const state = this.groups.get(visibility)
    if (state && !this.selection) void this.load(state)
  }

  notice(text) {
    if (!this.hasNoticeTarget) return
    this.noticeTarget.textContent = text
    this.noticeTarget.hidden = !text
  }

  controller(name, root = this.room) {
    const selector = '[data-controller~="' + name + '"]'
    const element = root?.matches(selector) ? root : root?.querySelector(selector)
    return element ? this.application.getControllerForElementAndIdentifier(element, name) : null
  }

  // Snapshot is transient, never serialized to disk or sent to the server.
  // Complex open editors and writes must settle explicitly; ordinary unsent
  // text, reply, files and generated inline candidates use the shared confirm.
  guard() {
    try {
      const composer = this.controller("message-composer")
      const quick = this.controller("quick-beautify")
      const draft = this.controller("ai-draft")
      const answer = this.controller("ai-answer-entry")
      const context = this.controller("ai-context-studio")
      const review = this.controller("review-sheet", document.body)
      if (!this.room?.isConnected || !composer || !quick || !draft || !review) return {blocked: true}
      for (const name of ["ai-answer-entry", "ai-context-studio", "room-ai-instructions",
        "ai-knowledge-manager", "shared-writing-defaults", "ai-conversation-goal"]) {
        if (this.room.querySelector('[data-controller~="' + name + '"]') && !this.controller(name))
          return {blocked: true}
      }
      const instructions = this.controller("room-ai-instructions")
      const knowledge = this.controller("ai-knowledge-manager")
      const defaults = this.controller("shared-writing-defaults")
      const goal = this.controller("ai-conversation-goal")
      if (composer.sending || composer.cameraRequested || composer.cameraStream ||
          composer.voiceRequested || composer.voiceRecorder || composer.clipRecorder ||
          quick.pending || quick.sending || quick.aiSubmission ||
          draft.generating || draft.consentUpdating || draft.reviewingSources ||
          draft.preferenceSaveSerial !== draft.preferenceConfirmedSerial ||
          answer?.pending || answer?.openingAnswer || answer?.planSaving || answer?.aiSubmission ||
          context?.applying || context?.instructionBusy || knowledge?.busy || knowledge?.mutating ||
          knowledge?.confirmAbort || instructions?.pending || defaults?.request || goal?.pending ||
          review.request || document.querySelector("dialog[open]") ||
          instructions?.dirty() || instructions?.unsavedDraftName() || goal?.dirty || knowledge?.pending ||
          draft.editorTouched || draft.previewKind || answer?.planOpen || answer?.answerReview ||
          quick.contextApproval) return {blocked: true}
      const body = composer.bodyTarget.value
      const reply = composer.replyToTarget.value
      const files = [...composer.selected]
      const quickText = quick.candidateTarget.value || ""
      const answerText = answer?.hasCandidateTarget ? answer.candidateTarget.value : ""
      return {blocked: false, dirty: Boolean(body || reply || files.length ||
        quickText || answerText || quick.lastGenerated || answer?.generated),
        values: [body, reply, quickText, answerText], files,
        quickResult: quick.lastGenerated, answerResult: answer?.generated}
    } catch (_) { return {blocked: true} }
  }

  sameGuard(before, after) {
    return !after.blocked && before.values.every((value, index) => value === after.values[index]) &&
      before.files.length === after.files.length && before.files.every((file, index) => file === after.files[index]) &&
      before.quickResult === after.quickResult && before.answerResult === after.answerResult
  }

  async select(event) {
    const link = event.target.closest("a[data-room-switcher-row]")
    if (!link || !this.panelTarget.contains(link)) return
    event.preventDefault()
    if (this.selection || this.visiting || !this.opened) return
    const id = Number(link.dataset.roomSwitcherRow)
    const visibility = link.dataset.roomSwitcherVisibility
    const url = this.rowUrl({id, label: link.textContent, path: link.href})
    if (!url || id === this.roomIdValue || !this.groups.get(visibility)?.ids.has(id)) return
    const before = this.guard()
    if (before.blocked) { this.close(); this.notice(this.copyValue.busy); this.triggerTarget.focus(); return }
    const selection = new AbortController()
    this.selection = selection
    try {
      if (before.dirty) {
        const confirmed = await requestConfirmation({
          title: this.copyValue.discard_title, message: this.copyValue.discard_message,
          action: this.copyValue.discard_action, danger: true, signal: selection.signal
        })
        if (!confirmed) {
          // Keep the existing directory only if it was not invalidated while
          // the confirmation was open. Some browsers hide top-layer popovers
          // on modal transitions; restore the same live, authorized panel.
          if (this.opened && !selection.signal.aborted && this.selection === selection) {
            if (this.supportsPopover && !this.panelTarget.matches(":popover-open")) {
              try { this.panelTarget.showPopover() }
              catch (_) { this.close(); return }
            }
            this.position()
            if (link.isConnected) link.focus({preventScroll: true})
          }
          return
        }
      }
      if (!this.opened || selection.signal.aborted || this.selection !== selection ||
          !this.sameGuard(before, this.guard())) {
        this.notice(this.copyValue.changed)
        return
      }
      const data = await this.page(visibility, id, null, selection.signal)
      if (!this.opened || selection.signal.aborted || this.selection !== selection) return
      if (!data.current || this.rowUrl(data.current).href !== url.href ||
          !this.sameGuard(before, this.guard()) || typeof window.Turbo?.visit !== "function") {
        this.close()
        this.notice(this.copyValue.changed)
        return
      }
      this.selection = null
      this.close()
      // No user edits may race the asynchronous visit after consent. The
      // original DOM remains intact until Turbo renders the new document.
      this.visiting = true
      this.visitUrl = url.href
      this.room.inert = true
      const composer = this.controller("message-composer")
      if (before.dirty && composer?.draftContext()) {
        this.cancelDraftDiscard = armComposerDraftDiscard(composer.draftContext(), id, url.href)
      }
      window.Turbo.visit(url.href, {action: "advance"})
    } catch (_) {
      if (!selection.signal.aborted) {
        this.close()
        this.cancelDraftDiscard?.()
        this.releaseVisit()
        this.notice(this.copyValue.unavailable)
      }
    } finally {
      if (this.selection === selection) this.selection = null
    }
  }

  releaseVisit() {
    if (!this.visiting) return
    this.visiting = false
    this.visitUrl = null
    if (this.room?.isConnected) this.room.inert = false
  }
  visitResponse(event) {
    if (this.visiting && event.detail?.fetchResponse?.response?.ok === false) {
      this.cancelDraftDiscard?.()
      this.releaseVisit()
      this.notice(this.copyValue.unavailable)
    }
  }
  visitError(event) {
    // Only own the exact failed destination visit. Do not suppress errors
    // belonging to another navigation, frame, form, or background request.
    if (!this.visiting || event.detail?.request?.url?.href !== this.visitUrl) return
    // Turbo's default hard navigation would leave the intact source editor
    // for a browser network error page. Keep the existing localized notice
    // and let the user retry explicitly, without committing the discard.
    event.preventDefault()
    this.cancelDraftDiscard?.()
    this.releaseVisit()
    this.notice(this.copyValue.unavailable)
    composerDraftNavigationFailed()
  }
  visitLoaded() { this.cancelDraftDiscard?.(); this.releaseVisit() }
}
