import { Controller } from "@hotwired/stimulus"

const CONFLICT = Symbol("conflict")
const KEYS = ["event_id", "receipt_id", "message_id", "message_present", "committed_at",
  "receipt_status", "acknowledged_at", "external_delivery_status",
  "paid_authorized", "send_authorized", "retry_authorized"]
const exact = (value, keys) => value && typeof value === "object" && !Array.isArray(value) &&
  Object.keys(value).sort().join("|") === keys.slice().sort().join("|")
const positive = value => Number.isSafeInteger(value) && value > 0
const timestamp = value => typeof value === "string" &&
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{6}Z$/.test(value) && Number.isFinite(Date.parse(value))

function projectEntry(value) {
  if (!exact(value, KEYS) || !positive(value.event_id) || !positive(value.receipt_id) ||
      !positive(value.message_id) || typeof value.message_present !== "boolean" ||
      !timestamp(value.committed_at) || !["pending", "acknowledged"].includes(value.receipt_status) ||
      !(value.receipt_status === "pending" ? value.acknowledged_at === null : timestamp(value.acknowledged_at)) ||
      value.external_delivery_status !== "not_attempted" ||
      value.paid_authorized !== false || value.send_authorized !== false || value.retry_authorized !== false) {
    throw new Error("invalid receipt")
  }
  return Object.freeze({event_id: value.event_id, message_present: value.message_present,
    committed_at: value.committed_at, receipt_status: value.receipt_status})
}

function projectPage(value) {
  if (!exact(value, ["entries", "next_event_id", "more_events", "origin",
    "paid_authorized", "send_authorized", "retry_authorized"]) ||
      !Array.isArray(value.entries) || value.entries.length > 20 ||
      !Number.isSafeInteger(value.next_event_id) || value.next_event_id < 0 ||
      typeof value.more_events !== "boolean" || value.origin !== "live_committed" ||
      value.paid_authorized !== false || value.send_authorized !== false || value.retry_authorized !== false) {
    throw new Error("invalid receipt page")
  }
  const entries = value.entries.map(projectEntry)
  if (new Set(entries.map(entry => entry.event_id)).size !== entries.length) throw new Error("duplicate receipt")
  return {entries, next_event_id: value.next_event_id, more_events: value.more_events}
}

export default class extends Controller {
  static targets = ["status", "items", "row", "actions", "more", "retry"]
  static values = {url: String, copy: Object, locale: String}

  connect() {
    this.fold = this.element.closest("details")
    this.sheet = this.element.closest("dialog")
    this.cached = false
    this.sync = () => {
      if (!this.active()) this.clear()
      else if (!this.loaded && !this.operation) this.load()
    }
    this.close = () => this.clear()
    this.cache = () => { this.cached = true; this.clear() }
    this.fold?.addEventListener("toggle", this.sync)
    this.sheet?.addEventListener("close", this.close)
    document.addEventListener("visibilitychange", this.sync)
    document.addEventListener("turbo:before-cache", this.cache)
    this.observer = new MutationObserver(this.sync)
    if (this.sheet) this.observer.observe(this.sheet, {attributes: true, attributeFilter: ["open", "hidden", "data-view"]})
    this.clear()
    this.sync()
  }

  disconnect() {
    this.cached = true
    this.fold?.removeEventListener("toggle", this.sync)
    this.sheet?.removeEventListener("close", this.close)
    document.removeEventListener("visibilitychange", this.sync)
    document.removeEventListener("turbo:before-cache", this.cache)
    this.observer?.disconnect()
    this.clear()
  }

  active() {
    return !this.cached && this.element.isConnected && this.fold?.open &&
      this.sheet?.open && !this.sheet.hidden && this.sheet.dataset.view === "room" && !document.hidden
  }

  clear() {
    this.operation?.abort()
    this.operation = null
    this.loaded = false
    this.resetRows()
    this.actionsTarget.hidden = true
    this.statusTarget.textContent = ""
    this.element.removeAttribute("aria-busy")
  }

  resetRows() {
    this.cursor = 0
    this.moreAvailable = false
    this.items = []
    this.buttons = new WeakMap()
    this.itemsTarget.replaceChildren()
    this.itemsTarget.hidden = true
  }

  start(message) {
    if (!this.active() || this.operation) return null
    const operation = new AbortController()
    this.operation = operation
    this.statusTarget.textContent = message
    this.element.setAttribute("aria-busy", "true")
    this.actionsTarget.hidden = true
    this.moreTarget.disabled = true
    this.retryTarget.disabled = true
    this.itemsTarget.querySelectorAll("button").forEach(button => { button.disabled = true })
    return operation
  }

  current(operation) {
    return this.operation === operation && !operation.signal.aborted && this.active()
  }

  finish(operation) {
    if (this.operation !== operation) return
    this.operation = null
    this.element.removeAttribute("aria-busy")
    this.moreTarget.disabled = false
    this.retryTarget.disabled = false
    this.itemsTarget.querySelectorAll("button").forEach(button => { button.disabled = false })
  }

  async request(operation, method, id = null, cursor = 0) {
    const parsed = new URL(this.urlValue, window.location.origin)
    if (parsed.origin !== window.location.origin || parsed.search || parsed.hash ||
        !/^\/rooms\/\d+\/ai\/live-owner-receipts$/.test(parsed.pathname)) throw new Error("invalid URL")
    const headers = {Accept: "application/json"}
    const options = {method, headers, credentials: "same-origin", cache: "no-store",
      redirect: "error", signal: operation.signal}
    let url = parsed.pathname
    if (method === "GET") url += "?after_event_id=" + String(cursor) + "&limit=20"
    if (method === "PATCH") {
      const token = document.querySelector('meta[name="csrf-token"]')?.content
      if (!token || !positive(id)) throw new Error("invalid action")
      url += "/" + id + "/acknowledge"
      headers["Content-Type"] = "application/json"
      headers["X-CSRF-Token"] = token
      options.body = JSON.stringify({receipt: {confirmed: true, expected_status: "pending"}})
    }
    const response = await fetch(url, options)
    if (method === "PATCH" && response.status === 409) return CONFLICT
    if (!response.ok) throw new Error("request")
    return response.json()
  }

  async load({append = false, focus = false} = {}) {
    const operation = this.start(this.copyValue.loading)
    if (!operation) return
    if (!append) {
      this.loaded = true
      this.resetRows()
    }
    try {
      const page = projectPage(await this.request(operation, "GET", null, append ? this.cursor : 0))
      if (!this.current(operation)) return
      const known = new Set(this.items.map(item => item.event_id))
      if (page.entries.some(item => known.has(item.event_id))) throw new Error("duplicate page")
      this.items.push(...page.entries)
      this.cursor = page.next_event_id
      this.moreAvailable = page.more_events
      this.render()
      if (focus) this.statusTarget.focus({preventScroll: true})
    } catch (_) {
      if (this.current(operation)) {
        this.statusTarget.textContent = this.copyValue.error
        this.actionsTarget.hidden = false
        this.moreTarget.hidden = true
      }
    } finally {
      if (this.operation === operation) {
        this.finish(operation)
        this.updateActions()
      }
    }
  }

  reload() { return this.load({focus: true}) }
  more() { return this.load({append: true}) }

  render(message = "") {
    this.itemsTarget.replaceChildren()
    const copy = this.copyValue
    const formatter = new Intl.DateTimeFormat(this.localeValue, {dateStyle: "medium", timeStyle: "short"})
    for (const item of this.items) {
      const row = this.rowTarget.content.firstElementChild.cloneNode(true)
      row.querySelector("[data-receipt-title]").textContent = copy.states[item.receipt_status]
      const time = row.querySelector("[data-receipt-time]")
      time.dateTime = item.committed_at
      time.textContent = formatter.format(new Date(item.committed_at))
      row.querySelector("[data-receipt-message]").textContent =
        item.message_present ? copy.message_present : copy.message_deleted
      row.querySelector("[data-receipt-delivery]").textContent = copy.delivery_not_attempted
      const button = row.querySelector("button")
      if (item.receipt_status === "pending") {
        this.buttons.set(button, item.event_id)
        button.disabled = !!this.operation
      } else button.remove()
      this.itemsTarget.append(row)
    }
    this.itemsTarget.hidden = this.items.length === 0
    this.statusTarget.textContent = message || (this.items.length ? "" : copy.empty)
    this.updateActions()
  }

  updateActions() {
    // A late aborted request must not revive controls after the fold,
    // sheet or document has become inactive.
    if (!this.active()) {
      this.actionsTarget.hidden = true
      return
    }
    const retryable = [this.copyValue.error, this.copyValue.uncertain].includes(this.statusTarget.textContent)
    this.actionsTarget.hidden = !(this.moreAvailable || retryable)
    this.moreTarget.hidden = !this.moreAvailable || retryable
    this.retryTarget.hidden = !retryable
  }

  async acknowledge(event) {
    const id = this.buttons.get(event.currentTarget)
    if (!id || !this.items.some(item => item.event_id === id && item.receipt_status === "pending")) return
    const operation = this.start(this.copyValue.saving)
    if (!operation) return
    try {
      const result = await this.request(operation, "PATCH", id)
      if (!this.current(operation)) return
      if (result === CONFLICT) {
        const page = projectPage(await this.request(operation, "GET", null, 0))
        if (this.current(operation)) {
          this.items = page.entries
          this.cursor = page.next_event_id
          this.moreAvailable = page.more_events
          this.render(this.copyValue.changed)
        }
      } else {
        if (!exact(result, ["entry"])) throw new Error("invalid acknowledgement")
        const updated = projectEntry(result.entry)
        if (updated.event_id !== id || updated.receipt_status !== "acknowledged") throw new Error("unconfirmed acknowledgement")
        this.items = this.items.map(item => item.event_id === id ? updated : item)
        this.render(this.copyValue.seen)
      }
      if (this.current(operation)) this.statusTarget.focus({preventScroll: true})
    } catch (_) {
      if (this.current(operation)) {
        // The server may have committed before the response was lost.
        // Remove stale actions; only a fresh GET can restore them.
        this.resetRows()
        this.statusTarget.textContent = this.copyValue.uncertain
        this.statusTarget.focus({preventScroll: true})
      }
    } finally {
      if (this.operation === operation) {
        this.finish(operation)
        this.updateActions()
      }
    }
  }
}
