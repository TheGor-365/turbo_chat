import { Controller } from "@hotwired/stimulus"

// Read-only UI gate. Never reconstruct endpoints omitted by the server,
// reload a draft, cancel a signed candidate, or authorize provider spending.
export default class extends Controller {
  static targets = ["notice", "label", "reloadHint", "actionHint", "indicator"]
  static values = { url: String, initialEnabled: Boolean, labels: Object }

  connect() {
    this.active = true
    this.onFocus = () => this.refresh()
    this.onVisibility = () => {
      if (document.visibilityState === "visible") this.refresh()
      else this.request?.abort()
    }
    window.addEventListener("focus", this.onFocus)
    document.addEventListener("visibilitychange", this.onVisibility)
    this.timer = window.setInterval(() => this.refresh(), 15000)
    this.refresh()
  }

  disconnect() {
    this.active = false
    this.request?.abort()
    window.clearInterval(this.timer)
    window.removeEventListener("focus", this.onFocus)
    document.removeEventListener("visibilitychange", this.onVisibility)
  }

  async refresh() {
    if (!this.active || document.visibilityState !== "visible") return
    this.request?.abort()
    const request = new AbortController()
    this.request = request
    try {
      const response = await fetch(this.urlValue, {
        credentials: "same-origin", cache: "no-store", signal: request.signal,
        headers: { Accept: "application/json" }
      })
      if (!response.ok || response.redirected) throw new Error("Unavailable")
      const data = await response.json()
      if (typeof data.enabled !== "boolean" || typeof data.configured !== "boolean" ||
          !Number.isSafeInteger(data.revision) || data.revision < 0 ||
          data.configured !== (data.revision > 0)) throw new Error("Invalid snapshot")
      if (!this.active || request.signal.aborted || this.request !== request) return
      this.render(data.enabled ? "true" : "false")
    } catch (_) {
      if (this.active && !request.signal.aborted && this.request === request) this.render("unknown")
    } finally {
      if (this.request === request) this.request = null
    }
  }

  // Explain blocked intent without navigating away or transmitting the draft.
  explain(mode) {
    const state = this.element.dataset.personalAiEnabled
    if (state === "true") return false
    const key = state === "false"
      ? (mode === "answer" ? "answer_off" : "beautify_off")
      : (state === "reload" ? "reload_required" : "unknown_status")
    this.actionHintTarget.textContent = this.labelsValue[key] || this.labelsValue.unknown
    this.actionHintTarget.hidden = false
    this.noticeTarget.hidden = false
    this.noticeTarget.focus({preventScroll: true})
    this.noticeTarget.scrollIntoView({block: "nearest"})
    return true
  }

  render(state) {
    const reloadNeeded = state === "true" && !this.initialEnabledValue
    const effective = reloadNeeded ? "reload" : state
    this.element.dataset.personalAiEnabled = effective
    if (this.lastState !== effective) {
      this.actionHintTarget.hidden = true
      this.actionHintTarget.textContent = ""
      this.lastState = effective
    }
    this.noticeTarget.hidden = false
    this.noticeTarget.dataset.state = effective === "true" ? "on" : effective === "false" ? "off" : "pending"
    if (this.hasIndicatorTarget) {
      this.indicatorTarget.style.color = effective === "true" ? "#45c99a" : effective === "false" ? "#ef8395" : "#e5ba70"
    }
    this.labelTarget.textContent = this.labelsValue[state === "true" ? "on" : state === "false" ? "off" : "unknown"]
    const indicatorLink = this.indicatorTarget?.closest("a")
    if (indicatorLink) indicatorLink.title = this.labelTarget.textContent + " · " + indicatorLink.textContent.trim()
    this.reloadHintTarget.hidden = !reloadNeeded
    for (const [identifier, method] of [["ai-draft", "updateButtons"],
      ["quick-beautify", "refresh"], ["ai-answer-entry", "render"]]) {
      const controller = this.application.getControllerForElementAndIdentifier(this.element, identifier)
      controller?.[method]?.()
    }
  }
}
