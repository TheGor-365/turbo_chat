import { Controller } from "@hotwired/stimulus"
import { projectList, projectAcknowledgement } from "../lib/dialogue_live_handoff_contract.mjs"

// Exact live-owner handoff queue. Explicit acknowledgement is awareness only;
// it is never an approval, generation, retry, notification or message action.
const CONFLICT = Symbol("conflict")

export default class extends Controller {
  static targets = ["status", "items", "row", "retry", "retryRail"]
  static values = { url: String, copy: Object, locale: String }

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
    if (this.sheet) this.observer.observe(this.sheet, {
      attributes: true, attributeFilter: ["open", "hidden", "data-view"]
    })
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
      this.sheet?.open && !this.sheet.hidden && this.sheet.dataset.view === "room" &&
      !document.hidden
  }

  clear() {
    this.operation?.abort()
    this.operation = null
    this.loaded = false
    this.resetRows()
    this.statusTarget.textContent = ""
    this.retryRailTarget.hidden = true
    this.element.removeAttribute("aria-busy")
  }

  resetRows() {
    this.items = []
    this.buttons = new WeakMap()
    this.itemsTarget.replaceChildren()
    this.itemsTarget.hidden = true
  }

  setBusy(busy) {
    if (busy) this.element.setAttribute("aria-busy", "true")
    else this.element.removeAttribute("aria-busy")
    this.retryTarget.disabled = busy
    this.itemsTarget.querySelectorAll("button").forEach(button => { button.disabled = busy })
  }

  start(status) {
    if (!this.active() || this.operation) return null
    const operation = new AbortController()
    this.operation = operation
    this.retryRailTarget.hidden = true
    this.statusTarget.textContent = status
    this.setBusy(true)
    return operation
  }

  current(operation) {
    return this.operation === operation && !operation.signal.aborted && this.active()
  }

  finish(operation) {
    if (this.operation !== operation) return
    this.operation = null
    this.setBusy(false)
  }

  async request(operation, method, id = null) {
    const headers = {Accept: "application/json"}
    let url = this.urlValue
    const parsed = new URL(url, window.location.origin)
    if (parsed.origin !== window.location.origin || parsed.search || parsed.hash ||
        !/^\/rooms\/\d+\/ai\/live-owner-handoffs$/.test(parsed.pathname)) throw new Error("invalid URL")
    const options = {method, headers, credentials: "same-origin", cache: "no-store",
      redirect: "error", signal: operation.signal}
    if (method === "PATCH") {
      const token = document.querySelector('meta[name="csrf-token"]')?.content
      if (!token || !Number.isSafeInteger(id) || id <= 0) throw new Error("invalid action")
      url = parsed.pathname + "/" + id + "/acknowledge"
      headers["Content-Type"] = "application/json"
      headers["X-CSRF-Token"] = token
      options.body = JSON.stringify({handoff: {confirmed: true, expected_status: "pending"}})
    }
    const response = await fetch(url, options)
    if (method === "PATCH" && response.status === 409) return CONFLICT
    if (!response.ok) throw new Error("request")
    return response.json()
  }

  async load(restoreFocus = false) {
    const operation = this.start(this.copyValue.loading)
    if (!operation) return
    this.loaded = true
    this.resetRows()
    try {
      const items = projectList(await this.request(operation, "GET"))
      if (this.current(operation)) this.render(items)
    } catch (_) {
      if (this.current(operation)) this.failed(this.copyValue.error)
    } finally {
      const stillCurrent = this.current(operation)
      this.finish(operation)
      if (restoreFocus && stillCurrent) {
        const next = !this.retryRailTarget.hidden ? this.retryTarget :
          this.itemsTarget.querySelector("button:not([disabled])") || this.element.querySelector("h4")
        next?.focus({preventScroll: true})
      }
    }
  }

  reload() { return this.load(true) }

  failed(message) {
    this.resetRows()
    this.statusTarget.textContent = message
    this.retryRailTarget.hidden = false
  }

  render(items, message = "") {
    this.resetRows()
    this.items = items
    const copy = this.copyValue
    const formatter = new Intl.DateTimeFormat(this.localeValue, {dateStyle: "medium", timeStyle: "short"})
    for (const item of items) {
      const row = this.rowTarget.content.firstElementChild.cloneNode(true)
      row.querySelector("[data-handoff-reason]").textContent = copy.reasons[item.reason]
      const time = row.querySelector("[data-handoff-time]")
      time.dateTime = item.created_at
      time.textContent = formatter.format(new Date(item.created_at))
      row.querySelector("[data-handoff-state]").textContent = copy.states[item.status]
      const button = row.querySelector("button")
      if (item.status === "pending") {
        this.buttons.set(button, item.id)
        button.disabled = !!this.operation
      } else button.remove()
      this.itemsTarget.append(row)
    }
    this.itemsTarget.hidden = items.length === 0
    this.statusTarget.textContent = message || (items.length ? "" : copy.empty)
    this.retryRailTarget.hidden = true
  }

  async acknowledge(event) {
    const id = this.buttons.get(event.currentTarget)
    if (!id || !this.items.some(item => item.id === id && item.status === "pending")) return
    const operation = this.start(this.copyValue.saving)
    if (!operation) return
    try {
      const result = await this.request(operation, "PATCH", id)
      if (!this.current(operation)) return
      if (result === CONFLICT) {
        // Only a fresh GET resolves concurrent/stale acknowledgement; no
        // automatic replay, even if the refreshed row remains pending.
        const items = projectList(await this.request(operation, "GET"))
        if (this.current(operation)) this.render(items, this.copyValue.changed)
      } else {
        const item = projectAcknowledgement(result, id)
        this.render(this.items.map(old => old.id === id ? item : old), this.copyValue.seen)
      }
      if (this.current(operation)) this.statusTarget.focus({preventScroll: true})
    } catch (_) {
      if (this.current(operation)) {
        this.failed(this.copyValue.uncertain)
        this.statusTarget.focus({preventScroll: true})
      }
    } finally { this.finish(operation) }
  }
}
