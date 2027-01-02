import { Controller } from "@hotwired/stimulus"
import { requestConfirmation } from "../lib/confirmation_dialog"

export default class extends Controller {
  connect() {
    this.log = this.element.querySelector("ol")
    this.panel = this.element.querySelector("[data-choice]")
    if (!this.panel) return
    this.choice = null
    this.labels = JSON.parse(this.panel.dataset.labels)
    this.renderChoice(JSON.parse(this.panel.dataset.choice))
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

  renderChoice(choice) {
    if (!choice || this.choice?.version === choice.version) return
    this.choice = choice
    this.panel.dataset.choice = JSON.stringify(choice)
    const grant = this.panel.querySelector("[data-grant]")
    const withdraw = this.panel.querySelector("[data-withdraw]")
    const focus = this.panel.contains(document.activeElement)
    this.panel.querySelector("[data-summary]").textContent = this.labels[choice.state]
    grant.hidden = !["off", "review"].includes(choice.state)
    grant.querySelector("span").textContent = choice.state === "off" ? this.labels.open : this.labels.approve
    withdraw.hidden = choice.state === "off"
    if (focus) (grant.hidden ? withdraw : grant).focus()
  }

  async choose(event) {
    if (this.busy) return
    const action = event.currentTarget.hasAttribute("data-withdraw") ? "withdraw" :
      this.choice.state === "off" ? "context" : "approve"
    const choice = this.choice
    const {signal} = this.abort
    const labels = this.labels
    const status = this.element.querySelector("[role=status]")
    const message = labels[action + "_terms"].replace("{revision}", choice.revision)
      .replace("{turns}", choice.max_turns).replace("{seconds}", choice.max_duration_seconds)
    this.busy = true
    try {
      if (!await requestConfirmation({title: labels.title, message, action: labels[action],
        danger: action === "withdraw", signal}) || signal.aborted) return
      if (choice !== this.choice) { status.textContent = labels.changed; return }
      this.panel.querySelectorAll("button").forEach(button => button.disabled = true)
      this.changeSequence = (this.changeSequence || 0) + 1
      const body = new FormData()
      body.set("visit_key", this.element.querySelector("[name=visit_key]").value)
      body.set("assistant", action)
      body.set("version", choice.version)
      body.set("confirmed", "1")
      const response = await fetch(location.pathname, {method: "POST", body, signal,
        headers: {Accept: "application/json",
          "X-CSRF-Token": document.querySelector('meta[name="csrf-token"]')?.content || ""}})
      if (response.status === 409) { status.textContent = labels.changed; return }
      if (!response.ok) throw new Error("Decision unavailable")
      const result = await response.json()
      if (signal.aborted) return
      status.textContent = ""
      this.renderChoice(result.choice)
    } catch (_) {
      if (!signal.aborted) status.textContent = labels.failed
    } finally {
      this.busy = false
      this.panel.querySelectorAll("button").forEach(button => button.disabled = false)
      if (!signal.aborted && document.activeElement === document.body) this.panel.querySelector("button:not([hidden])")?.focus()
    }
  }

  async refresh() {
    if (this.loading || this.busy || document.hidden) return
    const sequence = this.changeSequence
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
      const {lines, choice} = await response.json()
      if (signal.aborted || sequence !== this.changeSequence) return
      this.renderChoice(choice)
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
