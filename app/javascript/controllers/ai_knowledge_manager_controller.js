import { Controller } from "@hotwired/stimulus"
import { clearApplyFeedback, flashApplyFeedback } from "../lib/confirmed_apply_feedback"
import { requestConfirmation } from "../lib/confirmation_dialog"

// Management and explicit mode-specific selection. Only the canonical free Preview
// can validate selected IDs/versions; never generate or Send from here.
export default class extends Controller {
  static targets = ["toggle", "panel", "status", "add", "refresh", "editor",
    "prices", "sheet", "priceFile", "priceRows", "priceStatus",
    "faq", "questionGroup", "question", "hint", "editorLabel", "text", "save", "cancel", "list", "more", "selectionStatus", "apply", "clear"]
  static values = { url: String, copy: Object }

  connect() {
    this.dialog = this.element.closest("dialog")
    this.serial = 0
    this.pending = null
    this.selected = new Map()
    this.selectionMode = "answer"
    this.items = []
    this.cursor = null
    this.busy = false
    this.onClose = () => this.reset(true)
    this.onCache = () => this.reset(false)
    this.onContext = event => {
      if (event.target === this.element) return
      if (event.detail?.origin !== "realtime" || event.detail?.recovery ||
          document.hidden || !this.opened) {
        this.reset(true)
        return
      }
      // Clear disclosed text immediately. A signal from the owner's own
      // committed write may beat its HTTP response; don't cancel that write
      // or silently retry it. Reload only after its authoritative response.
      if (this.mutating) {
        this.reserveListGeometry()
        this.items = []
        this.cursor = null
        this.listTarget.replaceChildren()
        this.moreTarget.hidden = true
        return
      }
      this.reset(true)
      this.toggle()
    }
    this.onVisibility = () => { if (document.hidden) this.reset(true) }
    this.dialog?.addEventListener("close", this.onClose)
    document.addEventListener("turbo:before-cache", this.onCache)
    document.addEventListener("ai-room-context:updated", this.onContext)
    document.addEventListener("visibilitychange", this.onVisibility)
    this.reset(false)
    // Width changes require a new wrap measurement; animated height does not.
    this.editorWidth = 0
    this.editorObserver = new ResizeObserver(() => {
      const width = this.textTarget.getBoundingClientRect().width
      if (width && width !== this.editorWidth) {
        this.editorWidth = width
        this.resizeEditor()
      }
    })
    this.editorObserver.observe(this.textTarget)
  }

  disconnect() {
    this.editorObserver?.disconnect()
    this.dialog?.removeEventListener("close", this.onClose)
    document.removeEventListener("turbo:before-cache", this.onCache)
    document.removeEventListener("ai-room-context:updated", this.onContext)
    document.removeEventListener("visibilitychange", this.onVisibility)
    this.reset(false)
  }

  get opened() {
    return this.dialog?.open && this.element.dataset.open === "true"
  }

  reset(preserve) {
    this.clearPrices()
    clearApplyFeedback(this.applyTarget)
    this.confirmAbort?.abort()
    if (preserve) this.remember()
    else this.pending = null
    ++this.serial
    this.abort?.abort()
    this.abort = null
    this.items = []
    this.selected = new Map()
    this.cursor = null
    this.busy = false
    this.mutating = false
    this.element.dataset.open = "false"
    this.toggleTarget.setAttribute("aria-expanded", "false")
    this.panelTarget.inert = true
    this.listTarget.replaceChildren()
    this.listTarget.style.removeProperty("min-height")
    this.statusTarget.textContent = ""
    this.questionTarget.value = ""
    this.questionTarget.style.removeProperty("height")
    this.textTarget.value = ""
    this.textTarget.style.removeProperty("height")
    this.editorTarget.hidden = true
    this.moreTarget.hidden = true
    this.syncControls()
  }

  toggle() {
    if (this.opened) { this.reset(true); return }
    if (!this.dialog?.open) return
    this.element.dataset.open = "true"
    this.toggleTarget.setAttribute("aria-expanded", "true")
    this.panelTarget.inert = false
    this.selectionMode = this.answer()?.editor().value.trim() ? "beautify" : "answer"
    this.selected = new Map(this.appliedKnowledge().map(row => [row.id, row.revision]))
    this.showEditor()
    void this.load()
  }

  remember() {
    if (this.pending && !this.editorTarget.hidden) {
      this.pending.text = this.textTarget.value
      if (this.pending.faq) this.pending.question = this.questionTarget.value
    }
    this.syncControls()
  }

  newAsset() {
    if (this.busy || this.pending) return
    this.pending = { id: null, revision: null, text: "" }
    this.showEditor(true)
  }

  showPrices(open) {
    this.sheetTarget.dataset.open = String(open)
    this.sheetTarget.firstElementChild.inert = !open
    this.pricesTarget.setAttribute("aria-expanded", String(open))
  }

  clearPrices() {
    this.priceRead = null
    if (this.pending) delete this.pending.priceRow
    this.priceFileTarget.value = ""
    this.priceRowsTarget.replaceChildren()
    this.priceStatusTarget.textContent = ""
    this.showPrices(false)
  }

  togglePrices() {
    if (this.busy || this.pending) return
    this.showPrices(this.sheetTarget.dataset.open !== "true")
  }

  choosePrices() {
    if (this.opened && !this.busy && !this.pending) this.priceFileTarget.click()
  }

  async readPrices() {
    const file = this.priceFileTarget.files[0]
    this.priceFileTarget.value = ""
    if (!file || !this.opened || this.pending || this.busy) return
    this.priceRowsTarget.replaceChildren()
    this.priceStatusTarget.textContent = this.copyValue.loading
    const read = this.priceRead = Symbol()
    try {
      if (!file.size || file.size > 65536) throw new Error("size")
      const source = new TextDecoder("utf-8", {fatal: true}).decode(await file.arrayBuffer())
      if (read !== this.priceRead || !this.opened) return
      const lines = source.split(/\r\n?|\n/)
      if (lines.at(-1) === "") lines.pop()
      if (!lines.length || lines.length > 100) throw new Error("rows")
      // A deliberately narrow dialect. Never infer currency, round a price,
      // interpret a formula or split quoted data into plausible-looking facts.
      const delimiter = lines[0].includes("\t") ? "\t" : ";"
      const rows = lines.map(line => line.split(delimiter).map(cell => cell.trim().normalize("NFC")))
      const keys = rows.map(([name]) => name.toLowerCase().replace(/\s+/gu, " "))
      const currencies = new Set(Intl.supportedValuesOf("currency"))
      const list = document.createDocumentFragment()
      rows.forEach(([name, amount, unit, ...extra], i) => {
        const button = document.createElement("button")
        button.type = "button"
        const duplicate = keys.indexOf(keys[i]) !== keys.lastIndexOf(keys[i])
        if (!name || name.length > 160 || /^[-+=@]/u.test(name) || /["\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/u.test(name) ||
            extra.length || !/^(0|[1-9]\d{0,11})([.,]\d{1,2})?$/u.test(amount) ||
            !currencies.has(unit) || duplicate) {
          button.disabled = true
          button.textContent = "#" + (i + 1) + " · " + (duplicate ? this.copyValue.priceDuplicate : this.copyValue.priceInvalid)
        } else {
          const text = name + " — " + amount + " " + unit
          button.textContent = "#" + (i + 1) + " · " + text
          button.addEventListener("click", () => {
            if (!this.opened || this.pending || this.busy || read !== this.priceRead) return
            this.pending = {faq: true, question: this.copyValue.priceQuestion.replace("{item}", () => name), text, priceRow: button}
            this.showEditor(true)
          })
        }
        list.append(button)
      })
      this.priceRowsTarget.replaceChildren(list)
      this.priceStatusTarget.textContent = this.copyValue.priceReview
    } catch (_) {
      if (read === this.priceRead) this.priceStatusTarget.textContent = this.copyValue.priceError
    }
  }

  newFaq() {
    if (this.busy || this.pending) return
    this.pending = { faq: true, question: "", text: "" }
    this.showEditor(true)
  }

  // Same single-entry wire format as DialogueLiveFaq. No new sharing rights.
  parseFaq(text) {
    const match = /^FAQ\/1\nQ: ([^\r\n]+)\nA: ([^\r\n]+)$/u.exec(text)
    if (!match || match[0] !== text || match.slice(1).some(s => !s.trim() || s !== s.trim() || /[\p{Cf}\p{Cc}]/u.test(s))) return
    return { faq: true, question: match[1], text: match[2] }
  }

  faqBody() {
    const { question, text } = this.pending
    return `FAQ/1\nQ: ${question.trim()}\nA: ${text.trim()}`.normalize("NFC")
  }

  edit(row) {
    if (this.busy || this.pending || !row.own) return
    this.pending = { id: row.id, revision: row.revision, text: row.text, ...this.parseFaq(row.text) }
    this.showEditor(true)
  }

  showEditor(focus = false) {
    this.editorTarget.hidden = !this.pending
    this.textTarget.value = this.pending?.text || ""
    const faq = Boolean(this.pending?.faq)
    this.questionGroupTarget.hidden = !faq
    this.questionTarget.value = this.pending?.question || ""
    this.hintTarget.textContent = this.copyValue.editorHint
    this.editorLabelTarget.textContent = faq ? this.copyValue.answer : this.pending?.id ?
      this.copyValue.editText : this.copyValue.text
    this.syncControls()
    this.resizeEditor()
    if (focus) {
      const field = faq ? this.questionTarget : this.textTarget
      field.focus()
      if (faq && this.editorTarget.offsetHeight <= this.editorTarget.closest(".sd-ai-context-studio__body")?.clientHeight) {
        this.editorTarget.scrollIntoView({ block: "center", behavior: "instant" })
      }
    }
  }

  // Reuse the working-copy scrollHeight technique; no mirrored private text.
  resizeEditor() {
    if (this.pending?.faq) this.resizeField(this.questionTarget)
    this.resizeField(this.textTarget)
  }

  resizeField(node) {
    if (this.editorTarget.hidden || !this.opened || !node.getClientRects().length) return
    const start = node.getBoundingClientRect().height
    if (!start) return
    const style = getComputedStyle(node)
    const min = parseFloat(style.minHeight) || 0
    const max = parseFloat(style.maxHeight) || Infinity
    const border = parseFloat(style.borderTopWidth) + parseFloat(style.borderBottomWidth)
    const transition = node.style.transition
    const overflow = node.style.overflowY
    node.style.transition = "none"
    node.style.overflowY = "hidden"
    node.style.height = "auto"
    const next = Math.min(max, Math.max(min, node.scrollHeight + border))
    node.style.height = start + "px"
    node.style.overflowY = overflow
    void node.offsetHeight
    node.style.transition = transition
    node.style.height = next + "px"
  }

  async confirmAction(title, message, danger = false) {
    if (!this.opened || this.busy || this.confirmAbort) return false
    const serial = this.serial
    const abort = new AbortController()
    this.confirmAbort = abort
    try {
      const accepted = await requestConfirmation({title, message, action: title, danger, signal: abort.signal})
      return accepted && this.opened && !this.busy && this.serial === serial && !abort.signal.aborted
    } finally {
      if (this.confirmAbort === abort) this.confirmAbort = null
    }
  }

  async cancel() {
    if (this.busy) return
    const pending = this.pending
    if ((pending?.text.trim() || pending?.question?.trim()) && !await this.confirmAction(this.copyValue.cancel, this.copyValue.confirmDiscard)) return
    if (this.pending !== pending || !this.opened) return
    this.pending = null
    this.showEditor()
    const trigger = pending?.faq ? this.faqTarget : this.addTarget
    trigger.focus()
  }

  answer() {
    const composer = this.element.closest(".msg-form")
    return composer && this.application.getControllerForElementAndIdentifier(composer, "ai-answer-entry")
  }

  selectionController() {
    if (this.selectionMode === "answer") return this.answer()
    const composer = this.element.closest(".msg-form")
    return composer && this.application.getControllerForElementAndIdentifier(composer, "quick-beautify")
  }

  appliedKnowledge() {
    const controller = this.selectionController()
    return (this.selectionMode === "answer" ? controller?.answerKnowledge : controller?.beautifyKnowledge) || []
  }

  selectionLabel(key) {
    return this.copyValue[this.selectionMode === "beautify" ? key + "Beautify" : key]
  }

  selectionRows() {
    return [...this.selected].map(([id, revision]) => ({id, revision}))
  }

  toggleSelection(row) {
    if (this.busy || !this.selectionController()?.canSelectKnowledge()) return
    clearApplyFeedback(this.applyTarget)
    if (this.selected.get(row.id) === row.revision) this.selected.delete(row.id)
    else {
      if (!row.selectable || (!this.selected.has(row.id) && this.selected.size >= 16)) return
      this.selected.set(row.id, row.revision)
    }
    this.syncControls()
  }

  clearSelection() {
    if (this.busy || !this.selectionController()?.clearKnowledgeSelection()) return
    clearApplyFeedback(this.applyTarget)
    this.selected.clear()
    this.statusTarget.textContent = this.selectionLabel("selectionCleared")
    this.syncControls()
  }

  async applySelection() {
    const controller = this.selectionController()
    if (this.busy || !controller?.canSelectKnowledge() || !this.selected.size) return
    clearApplyFeedback(this.applyTarget)
    const serial = ++this.serial
    const rows = this.selectionRows()
    const accept = () => this.opened && this.serial === serial && this.element.isConnected &&
      JSON.stringify(this.selectionRows()) === JSON.stringify(rows)
    this.busy = true
    this.statusTarget.textContent = this.copyValue.selectionChecking
    this.syncControls()
    try {
      let capacityExceeded = false
      const ok = await controller.applyKnowledgeSelection(rows, accept, () => { capacityExceeded = true })
      if (accept()) {
        this.statusTarget.textContent = ok ? this.selectionLabel("selectionApplied") :
          capacityExceeded ? this.answer().planCopyValue.capacityExceeded : this.copyValue.selectionFailed
        if (ok) flashApplyFeedback(this.applyTarget)
      }
    } finally {
      if (accept()) {
        this.busy = false
        this.syncControls()
      }
    }
  }

  syncControls() {
    this.element.dataset.editing = String(Boolean(this.pending))
    this.element.dataset.faqEditing = String(Boolean(this.pending?.faq))
    this.element.dataset.hasSelection = String(this.selected.size > 0)
    this.listTarget.setAttribute("aria-busy", String(this.busy))
    this.addTarget.disabled = this.busy || Boolean(this.pending)
    this.faqTarget.disabled = this.addTarget.disabled
    this.pricesTarget.disabled = this.addTarget.disabled
    if (this.pending) this.showPrices(false)
    this.sheetTarget.inert = this.busy || Boolean(this.pending)
    this.questionTarget.disabled = this.busy
    this.refreshTarget.disabled = this.busy
    this.textTarget.disabled = this.busy
    this.cancelTarget.disabled = this.busy
    this.saveTarget.disabled = this.busy || !this.pending?.text.trim()
    if (this.pending?.faq) {
      const body = this.faqBody()
      const size = Array.from(body).length
      const invalid = [this.pending.question, this.pending.text].some(s => /[\p{Cf}\p{Cc}\u2028\u2029]/u.test(s.trim()))
      this.saveTarget.disabled = this.busy || invalid || size > 2400 || !this.parseFaq(body)
      this.hintTarget.textContent = (invalid ? this.copyValue.faqInvalid : this.copyValue.faqHint) + " · " + size + "/2400"
    }
    this.moreTarget.disabled = this.busy
    const controller = this.selectionController()
    const canChoose = Boolean(controller?.canSelectKnowledge())
    const applied = this.appliedKnowledge()
    for (const [button, key] of [[this.applyTarget, "applySelection"], [this.clearTarget, "clearSelection"]]) {
      const label = this.selectionLabel(key)
      button.querySelector("[data-knowledge-label]").textContent = label
      button.setAttribute("aria-label", label)
    }
    this.applyTarget.disabled = this.busy || !canChoose || !this.selected.size
    this.clearTarget.disabled = this.busy || (!this.selected.size && !applied.length)
    this.selectionStatusTarget.textContent = this.selectionLabel("selectionCount")
      .replace("{count}", String(this.selected.size)).replace("{applied}", String(applied.length)) +
      (canChoose ? "" : " " + this.selectionLabel("selectionUnavailable"))
    this.listTarget.querySelectorAll("button").forEach(button => {
      button.disabled = this.busy || button.dataset.unavailable === "true" ||
        (button.dataset.edit === "true" && Boolean(this.pending))
      if (button.dataset.selectKnowledge) {
        const id = Number(button.dataset.selectKnowledge), revision = Number(button.dataset.revision)
        const chosen = this.selected.get(id) === revision
        button.setAttribute("aria-pressed", String(chosen))
        button.closest(".sd-ai-knowledge__entry").dataset.chosen = String(chosen)
        const label = this.selectionLabel(chosen ? "deselect" : "select")
        button.querySelector("[data-knowledge-label]").textContent = label
        button.querySelector(".sd-mobile-action-caption").textContent = this.copyValue.short[chosen ? "deselect" : "select"]
        button.setAttribute("aria-label", label + " K" + id)
        button.disabled = this.busy || !canChoose || (!chosen &&
          (button.dataset.selectable !== "true" || (!this.selected.has(id) && this.selected.size >= 16)))
      }
    })
  }

  refresh() { if (!this.busy) void this.load() }
  more() { if (!this.busy && this.cursor) void this.load(this.cursor) }

  validPage(data) {
    return data && Array.isArray(data.items) && data.items.length <= 20 &&
      data.provider_called === false && data.budget_reserved === false &&
      data.automatic_inclusion === false &&
      (data.next_cursor === null || (Number.isSafeInteger(data.next_cursor) && data.next_cursor > 0)) &&
      new Set(data.items.map(row => row.id)).size === data.items.length &&
      data.items.every(row => row && Number.isSafeInteger(row.id) && row.id > 0 &&
        row.ref === "K" + row.id && Number.isSafeInteger(row.revision) && row.revision >= 0 &&
        typeof row.text === "string" && Array.from(row.text).length <= 2400 &&
        ["own", "shared", "share_configured", "selectable", "can_share"].every(k => typeof row[k] === "boolean"))
  }

  reserveListGeometry() {
    const height = Math.ceil(this.listTarget.getBoundingClientRect().height)
    if (height > 0) this.listTarget.style.minHeight = `${height}px`
  }

  async load(cursor = null) {
    if (!this.opened || this.busy) return
    clearApplyFeedback(this.applyTarget)
    const serial = ++this.serial
    this.abort?.abort()
    this.abort = new AbortController()
    this.busy = true
    const scroll = this.listTarget.closest(".sd-ai-context-studio__body")
    const scrollTop = scroll?.scrollTop
    this.reserveListGeometry()
    this.statusTarget.textContent = this.copyValue.loading
    this.syncControls()
    try {
      // Each page replaces rather than accumulates private content. Earlier
      // pages cannot remain visible after their authorization has changed.
      this.items = []
      this.listTarget.replaceChildren()
      this.moreTarget.hidden = true
      const url = new URL(this.urlValue, window.location.origin)
      if (cursor) url.searchParams.set("after_id", String(cursor))
      const res = await fetch(url, { credentials: "same-origin", cache: "no-store",
        headers: { Accept: "application/json" }, signal: this.abort.signal })
      const data = await res.json()
      if (serial !== this.serial || !this.opened) return
      if (!res.ok || !this.validPage(data)) throw new Error("unavailable")
      this.items = data.items
      this.cursor = data.next_cursor
      this.renderRows()
      this.statusTarget.textContent = this.items.length ? "" : this.copyValue.empty
      return true
    } catch (_) {
      if (serial !== this.serial || !this.opened) return
      this.items = []
      this.cursor = null
      this.listTarget.replaceChildren()
      this.statusTarget.textContent = this.copyValue.unavailable
    } finally {
      if (serial === this.serial && this.opened) {
        this.busy = false
        this.moreTarget.hidden = !this.cursor
        this.listTarget.style.removeProperty("min-height")
        this.syncControls()
        if (scroll && scrollTop != null) scroll.scrollTop = scrollTop
      }
    }
  }

  renderRows() {
    const fragment = document.createDocumentFragment()
    for (const row of this.items) {
      const entry = document.createElement("article")
      entry.className = "sd-ai-knowledge__entry"
      entry.dataset.knowledgeId = String(row.id)
      const faq = this.parseFaq(row.text)
      const compact = faq ? this.items.length > 1 || row.text.length > 160 :
        this.items.length > 1 && (Array.from(row.text).length > 160 || row.text.includes("\n"))
      const header = document.createElement(compact ? "button" : "header")
      header.className = "sd-ai-knowledge__heading"
      const title = document.createElement("strong")
      title.textContent = row.ref + (faq ? " · FAQ · " : " · ") + (row.own ? this.copyValue.own : this.copyValue.peer)
      const state = document.createElement("small")
      state.className = "sd-ai-knowledge__state"
      state.dataset.state = row.shared ? "shared" : row.share_configured ? "withheld" : "private"
      state.textContent = row.shared ? this.copyValue.shared :
        row.share_configured ? this.copyValue.withheld : this.copyValue.private
      const check = this.element.querySelector('template[data-knowledge-icon="select"]')
        ?.content.cloneNode(true)
      if (check) {
        const ack = document.createElement("span")
        ack.className = "sd-ai-knowledge__ack"
        ack.append(check)
        state.prepend(ack)
      }
      const content = document.createElement("p")
      if (faq) {
        const question = document.createElement("strong")
        question.textContent = faq.question
        content.append(question, document.createElement("br"), faq.text)
      } else content.textContent = row.text
      header.append(title, state)
      const surface = document.createElement("div")
      surface.className = "sd-ai-knowledge__surface"
      surface.append(header)
      if (compact) {
        surface.classList.add("sd-ai-knowledge__surface--compact")
        header.type = "button"
        header.classList.add("sd-ai-knowledge__disclosure")
        const chevron = this.element.querySelector('template[data-knowledge-icon="disclose"]')?.content.cloneNode(true)
        if (chevron) header.append(chevron)
        const preview = document.createElement("p")
        preview.className = "sd-ai-knowledge__excerpt"
        const snippet = Array.from((faq?.question || row.text).replace(/\s+/g, " ").trim())
        preview.textContent = snippet.slice(0, 100).join("") + (snippet.length > 100 ? "…" : "")
        const reveal = document.createElement("div")
        reveal.className = "sd-ai-context-studio__reveal"
        reveal.id = "sd-ai-knowledge-body-" + row.id
        const inner = document.createElement("div")
        inner.className = "sd-ai-context-studio__reveal-inner"
        inner.append(content)
        reveal.append(inner)
        header.setAttribute("aria-controls", reveal.id)
        const setOpen = open => {
          surface.dataset.open = String(open)
          header.setAttribute("aria-expanded", String(open))
          reveal.inert = !open
          reveal.setAttribute("aria-hidden", String(!open))
          preview.hidden = open
        }
        setOpen(false)
        header.addEventListener("click", () => setOpen(surface.dataset.open !== "true"))
        surface.append(preview, reveal)
      } else {
        surface.append(content)
      }
      entry.append(surface)
      const actions = document.createElement("footer")
      actions.className = "sd-ai-context-saved__actions sd-ai-knowledge__row-actions"
      if (row.selectable || this.selected.has(row.id)) {
        const button = this.action(this.copyValue.select, () => this.toggleSelection(row), "select")
        button.dataset.selectKnowledge = String(row.id)
        button.dataset.revision = String(row.revision)
        button.dataset.selectable = String(row.selectable)
        button.setAttribute("aria-label", this.copyValue.select + " " + row.ref)
        actions.append(button)
      }
      if (row.own) {
        const edit = this.action(this.copyValue.edit, () => this.edit(row), "edit")
        edit.dataset.edit = "true"
        actions.append(edit)
        if (row.share_configured) {
          actions.append(this.action(this.copyValue.revoke, () => this.mutate("POST", row.id + "/revoke",
            { expected_revision: row.revision }), "revoke"))
        } else {
          const share = this.action(this.copyValue.share, async () => {
            if (await this.confirmAction(this.copyValue.share, this.copyValue.confirmShare) &&
                this.items.includes(row)) {
              void this.mutate("POST", row.id + "/share", { expected_revision: row.revision, confirmed: true })
            }
          }, "share")
          if (!row.can_share) {
            share.dataset.unavailable = "true"
            share.title = this.copyValue.grantRequired
            const reason = document.createElement("small")
            reason.textContent = this.copyValue.grantRequired
            entry.append(reason)
          }
          actions.append(share)
        }
        const remove = this.action(this.copyValue.remove, async () => {
          if (await this.confirmAction(this.copyValue.remove, this.copyValue.confirmDelete, true) &&
              this.items.includes(row)) {
            void this.mutate("DELETE", String(row.id), { expected_revision: row.revision })
          }
        }, "delete")
        remove.className = "sd-ai-knowledge__delete"
        actions.append(remove)
      }
      if (actions.childElementCount) entry.append(actions)
      fragment.append(entry)
    }
    this.listTarget.replaceChildren(fragment)
    this.syncControls()
  }

  action(label, callback, icon) {
    const button = document.createElement("button")
    button.type = "button"
    const template = this.element.querySelector(`template[data-knowledge-icon="${icon}"]`)
    if (template) button.append(template.content.cloneNode(true))
    const caption = document.createElement("span")
    caption.dataset.knowledgeLabel = ""
    caption.className = "sd-mobile-action-full"
    caption.textContent = label
    button.setAttribute("aria-label", label)
    const short = document.createElement("span")
    short.className = "sd-mobile-action-caption"
    short.setAttribute("aria-hidden", "true")
    short.textContent = this.copyValue.short[icon] || label
    button.append(caption, short)
    button.addEventListener("click", callback)
    return button
  }

  save() {
    this.remember()
    if (!this.pending || this.saveTarget.disabled) return
    const {id, revision} = this.pending
    const text = this.pending.faq ? this.faqBody() : this.pending.text
    void this.mutate(id ? "PATCH" : "POST", id ? String(id) : "",
      id ? { expected_revision: revision, text } : { text }, true)
  }

  async mutate(method, suffix, knowledge, saving = false) {
    if (!this.opened || this.busy) return
    clearApplyFeedback(this.applyTarget)
    const csrf = document.querySelector('meta[name="csrf-token"]')?.content
    if (!csrf) { this.statusTarget.textContent = this.copyValue.unavailable; return }
    const serial = ++this.serial
    this.abort?.abort()
    this.abort = new AbortController()
    this.busy = true
    this.mutating = true
    this.statusTarget.textContent = this.copyValue.saving
    this.syncControls()
    try {
      const res = await fetch(this.urlValue + (suffix ? "/" + suffix : ""), {
        method, credentials: "same-origin", cache: "no-store",
        headers: { Accept: "application/json", "Content-Type": "application/json", "X-CSRF-Token": csrf },
        body: JSON.stringify({ knowledge }), signal: this.abort.signal
      })
      if (serial !== this.serial || !this.opened) return
      if (!res.ok) throw new Error("stale")
      if (saving) {
        this.pending?.priceRow?.remove()
        if (!this.priceRowsTarget.childElementCount) this.priceStatusTarget.textContent = ""
        this.pending = null
        this.showEditor()
      }
      // An acknowledged mutation of an applied asset invalidates the whole
      // reviewed K set, not just one row. Never silently apply a subset or
      // replace a reviewed revision. Controllers clear before counters sync.
      const changedKnowledgeId = Number(suffix.split("/")[0])
      const detail = Number.isSafeInteger(changedKnowledgeId) && changedKnowledgeId > 0
        ? {changedKnowledgeId} : {}
      this.element.dispatchEvent(new CustomEvent("ai-room-context:updated", { bubbles: true, detail }))
      this.selected = new Map(this.appliedKnowledge().map(row => [row.id, row.revision]))
      this.mutating = false
      this.busy = false
      const loaded = await this.load()
      if (loaded && this.opened) {
        const operation = suffix.split("/")[1]
        const row = this.items.find(item => item.id === changedKnowledgeId && item.own &&
          item.revision === knowledge.expected_revision + 1)
        const confirmed = row && (operation === "revoke" ? !row.share_configured :
          operation === "share" ? row.shared : method === "PATCH" && !row.share_configured)
        if (confirmed) flashApplyFeedback(this.listTarget.querySelector(
          `[data-knowledge-id="${changedKnowledgeId}"] .sd-ai-knowledge__state`))
      }
      if (this.opened && !this.pending) this.addTarget.focus({preventScroll: true})
    } catch (_) {
      if (serial !== this.serial || !this.opened) return
      // Do not retry a possibly committed write; require explicit reload.
      this.mutating = false
      this.element.dispatchEvent(new CustomEvent("ai-room-context:updated", { bubbles: true }))
      this.items = []
      this.cursor = null
      this.listTarget.replaceChildren()
      this.moreTarget.hidden = true
      this.listTarget.style.removeProperty("min-height")
      this.statusTarget.textContent = this.copyValue.saveError
    } finally {
      if (serial === this.serial && this.opened) {
        this.busy = false
        this.syncControls()
      }
    }
  }
}
