import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/confirmation_dialog"

export default class extends Controller {
  connect() {
    this.log = this.element.querySelector("ol")
    if (!this.log?.childElementCount) return
    this.log.scrollTop = this.log.scrollHeight
    this.abort = new AbortController()
    this.timer = setInterval(() => this.refresh(), 5000)
  }

  disconnect() {
    clearInterval(this.timer)
    this.abort?.abort()
  }

  async copy(event) {
    const field = this.element.querySelector("input")
    const button = event.currentTarget
    field.select()
    try {
      await navigator.clipboard.writeText(field.value)
      button.querySelector("span").textContent = button.dataset.done
    } catch (_) { field.focus(); field.select() }
  }

  async leave(event) {
    event.preventDefault()
    const form = event.currentTarget
    if (await requestConfirmation({message: form.dataset.warning, danger: true}) && form.isConnected) form.submit()
  }

  async refresh() {
    if (this.loading || document.hidden) return
    const status = this.element.querySelector("[role=status]")
    const signal = this.abort.signal
    this.loading = true
    try {
      const response = await fetch(location.pathname + ".json", {signal, cache: "no-store",
        headers: {"X-Visit-Key": this.element.querySelector("[name=visit_key]").value}})
      if (signal.aborted) return
      if ([401, 403, 404, 410].includes(response.status)) {
        this.disconnect()
        this.log.replaceChildren()
        this.element.querySelector(".sd-guest-contact")?.remove()
        this.element.querySelectorAll("form").forEach(form => form.remove())
        status.textContent = this.log.dataset.expired
        return
      }
      if (!response.ok) throw new Error("offline")
      const {lines} = await response.json()
      if (signal.aborted) return
      status.textContent = ""
      const snapshot = JSON.stringify(lines)
      if (this.last === snapshot) return
      this.last = snapshot
      const nearEnd = this.log.scrollHeight - this.log.scrollTop - this.log.clientHeight < 48
      this.log.replaceChildren(...lines.map(([own, body]) => {
        const li = document.createElement("li")
        li.dataset.own = String(own)
        const label = document.createElement("span")
        label.className = "sd-visually-hidden"
        label.textContent = own ? this.log.dataset.own : this.log.dataset.peer
        li.append(label, document.createTextNode(body))
        return li
      }))
      if (nearEnd) this.log.scrollTop = this.log.scrollHeight
    } catch (_) {
      if (!signal.aborted) status.textContent = this.log.dataset.offline
    } finally { this.loading = false }
  }
}
