import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/confirmation_dialog"

export default class extends Controller {
  connect() {
    this.button = this.element.querySelector("button")
    if (!this.button) return
    this.status = this.element.querySelector("[role=status]")
    this.activeLabel = this.status.textContent
    this.button.disabled = false
    this.check = () => {
      if (!document.hidden && !this.button.disabled && !this.pending) this.sync("GET")
    }
    this.timer = setInterval(this.check, 5000)
    document.addEventListener("visibilitychange", this.check)
  }

  disconnect() {
    clearInterval(this.timer)
    if (this.check) document.removeEventListener("visibilitychange", this.check)
    this.pending?.abort()
    this.pending = null
  }

  async revoke() {
    const accepted = await requestConfirmation({message: this.element.dataset.warning,
      action: this.button.textContent.trim(), danger: true})
    if (!accepted || !this.button.isConnected || this.button.disabled) return
    this.button.disabled = true
    this.pending?.abort()
    await this.sync("DELETE")
  }

  async sync(method) {
    const data = this.element.dataset
    const current = new AbortController()
    this.pending = current
    const headers = {Accept: "application/json"}
    if (method === "DELETE") {
      headers["X-CSRF-Token"] = document.querySelector('meta[name="csrf-token"]')?.content || ""
    }
    try {
      const response = await fetch(data.url, {method, headers, cache: "no-store", signal: current.signal})
      const result = response.ok ? await response.json() : null
      if (current.signal.aborted) return
      if (result?.active === false || [401, 403, 404].includes(response.status)) {
        this.disconnect()
        this.status.textContent = data.ended
        this.element.parentElement.querySelector(".sd-guest-reply").hidden = true
        this.button.remove()
        if (method === "DELETE") this.status.focus()
      } else if (result?.active === true) {
        if (this.status.textContent !== this.activeLabel) this.status.textContent = this.activeLabel
      } else throw new Error("Status unavailable")
    } catch (_) {
      if (!current.signal.aborted) this.status.textContent = method === "DELETE" ? data.failed : data.offline
    } finally {
      if (this.pending === current) {
        this.pending = null
        this.button.disabled = false
      }
    }
  }
}
