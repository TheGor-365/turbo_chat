import { Controller } from "@hotwired/stimulus"

// Incoming translation is enabled by default where this browser supports it,
// is always opt-out, and remains local/read-only (no xAI or server request).
// The canonical message (including attachments, replies and signed authorship)
// is never modified. No text or credentials are sent to an external AI API.
//
// Chrome Translator/LanguageDetector availability is checked at runtime: pairs
// and devices that are unsupported show the original, never a fake translation.
const LOCALES = new Set(["ru", "en", "es", "fr", "de", "pt", "uk", "ar", "zh", "ja", "hy"])
const CHROME_LOCALES = new Set(["ru", "en", "es", "fr", "de", "pt", "uk", "ar", "zh", "ja"])
const MAX_VISIBLE = 35
const MAX_CHARS = 5000

export default class extends Controller {
  static targets = ["toggle", "locale", "source", "status", "summaryState"]
  static values = { userId: String, copy: Object }

  connect() {
    this.key = "relay.chat.incoming-translation.v1." + this.userIdValue
    // Default-on is a product preference, not a guarantee that a language
    // model exists on this device. Unsupported locale/pair retains original.
    this.enabled = true
    const uiLocale = String(document.documentElement.lang || "").split("-")[0].toLowerCase()
    const browserLocale = String(navigator.language || "").split("-")[0].toLowerCase()
    this.locale = LOCALES.has(uiLocale) ? uiLocale :
      (LOCALES.has(browserLocale) ? browserLocale : "ru")
    this.source = "auto"
    this.detector = null
    this.sessions = new Map()
    this.generation = 0
    this.running = false
    this.needsAnotherPass = false
    this.restorePreference()
    this.renderPreference()

    this.messageList = this.element.querySelector("#messages-container")
    if (this.messageList) {
      this.observer = new MutationObserver(records => {
        const newMessages = records.some(record => [...record.addedNodes].some(node =>
          node.nodeType === 1 && (node.matches?.(".sd-message") || node.querySelector?.(".sd-message"))))
        if (newMessages && this.enabled) this.schedule()
      })
      this.observer.observe(this.messageList, { childList: true, subtree: true })
    }
    if (this.enabled) this.activate(false)
  }

  disconnect() {
    this.generation += 1
    this.observer?.disconnect()
    this.restoreOriginals()
    this.detector?.destroy?.()
    this.sessions.forEach(sessionPromise => {
      Promise.resolve(sessionPromise).then(session => session?.destroy?.()).catch(() => {})
    })
    this.sessions.clear()
  }

  restorePreference() {
    try {
      const raw = localStorage.getItem(this.key)
      const config = raw && JSON.parse(raw)
      if (config && typeof config === "object") {
        this.enabled = config.enabled === true
        if (LOCALES.has(config.locale)) this.locale = config.locale
        if (config.source === "auto" || CHROME_LOCALES.has(config.source)) this.source = config.source
      }
    } catch (_) { /* Blocked local storage must never block the chat. */ }
  }

  persist() {
    try {
      localStorage.setItem(this.key, JSON.stringify({
        enabled: this.enabled, locale: this.locale, source: this.source
      }))
    } catch (_) { /* Browsing works without persistence. */ }
  }

  renderPreference() {
    if (this.hasToggleTarget) this.toggleTarget.checked = this.enabled
    if (this.hasLocaleTarget) {
      this.localeTarget.value = this.locale
      this.localeTarget.dispatchEvent(new Event("ui-select:sync"))
    }
    if (this.hasSourceTarget) {
      this.sourceTarget.value = this.source
      this.sourceTarget.dispatchEvent(new Event("ui-select:sync"))
    }
    this.updateSummary()
    this.status(this.enabled ? this.copyValue.initializing : this.copyValue.disabled)
  }

  toggle() {
    this.enabled = this.toggleTarget.checked
    this.generation += 1
    this.restoreOriginals()
    this.persist()
    this.updateSummary()
    if (this.enabled) {
      // User gesture: may authorize Chrome to download local language models.
      this.activate(true)
    } else {
      this.status(this.copyValue.disabled_original)
    }
  }

  changeLocale() {
    const next = this.localeTarget.value
    if (!LOCALES.has(next)) return
    this.locale = next
    this.generation += 1
    this.restoreOriginals()
    this.persist()
    if (this.enabled) this.activate(true)
  }

  changeSource() {
    const next = this.sourceTarget.value
    if (next !== "auto" && !CHROME_LOCALES.has(next)) return
    this.source = next
    this.generation += 1
    this.restoreOriginals()
    this.persist()
    if (this.enabled) this.activate(true)
  }

  updateSummary() {
    if (!this.hasSummaryStateTarget) return
    this.summaryStateTarget.textContent = this.enabled ? this.copyValue.on : this.copyValue.off
    this.summaryStateTarget.dataset.enabled = String(this.enabled)
    this.element.dispatchEvent(new CustomEvent("incoming-translation:preference", {bubbles: true}))
  }

  status(message) {
    if (!this.hasStatusTarget) return
    this.statusTarget.textContent = message
    // Routine success is announced accessibly but no longer consumes visual
    // space. Unsupported pairs, model errors and download notices stay visible.
    this.statusTarget.dataset.state = message === this.copyValue.active ? "active" : "notice"
  }

  async activate(fromUserGesture) {
    if (!this.enabled) return
    if (!globalThis.Translator?.create) {
      this.status(this.copyValue.unsupported_browser)
      return
    }
    if (!CHROME_LOCALES.has(this.locale)) {
      this.status(this.copyValue.unsupported_language)
      return
    }

    // Initiate pack loading synchronously from a user action when source is
    // explicitly known. Auto source detection may require user interaction
    // on the first use of a newly downloaded language pack.
    if (this.source !== "auto" && this.source !== this.locale && fromUserGesture) {
      this.getTranslator(this.source, this.locale).catch(() => {})
    }
    if (this.source === "auto" && !this.detector) {
      if (!globalThis.LanguageDetector?.create) {
        this.status(this.copyValue.detection_unavailable)
        return
      }
      try {
        this.detector = await globalThis.LanguageDetector.create()
      } catch (_) {
        this.status(this.copyValue.download_required)
        return
      }
    }

    this.status(this.copyValue.active)
    this.schedule()
  }

  schedule() {
    if (!this.enabled || !this.messageList) return
    if (this.running) {
      this.needsAnotherPass = true
      return
    }
    this.process()
  }

  async process() {
    this.running = true
    const generation = this.generation
    try {
      do {
        this.needsAnotherPass = false
        const incoming = [...this.messageList.querySelectorAll(
          ".sd-message:not(.sd-message--own) [data-message-readable]"
        )].slice(-MAX_VISIBLE)

        for (const item of incoming) {
          if (!this.enabled || generation !== this.generation || !this.element.isConnected) return
          if (item.dataset.translatedFor === this.locale + ":" + this.source) continue
          item.dataset.translatedFor = this.locale + ":" + this.source
          await this.translateItem(item, generation)
        }
      } while (this.needsAnotherPass && this.enabled && generation === this.generation)
    } finally {
      this.running = false
      if (this.needsAnotherPass && this.enabled) this.schedule()
    }
  }

  async translateItem(item, generation) {
    const original = item.querySelector("[data-message-original]")
    if (!original || !this.enabled) return
    const plain = original.textContent.trim()
    if (!plain || plain.length > MAX_CHARS) return
    if (this.source === "auto" && plain.length < 12) return

    let source = this.source
    if (source === "auto") {
      try {
        const detected = await this.detector?.detect(plain)
        if (!Array.isArray(detected) || !detected[0] ||
            detected[0].confidence < 0.60) return
        source = detected[0].detectedLanguage?.split("-")[0]?.toLowerCase()
      } catch (_) {
        return
      }
    }
    if (!CHROME_LOCALES.has(source) || source === this.locale) return
    try {
      const session = await this.getTranslator(source, this.locale)
      const translated = await session.translate(plain)
      if (!this.enabled || generation !== this.generation ||
          !item.isConnected || typeof translated !== "string" ||
          !translated.trim() || translated.length > MAX_CHARS * 3) return

      const surface = document.createElement("div")
      surface.className = "sd-incoming-translated"
      const text = document.createElement("div")
      text.className = "sd-incoming-translated__text"
      text.textContent = translated
      text.lang = this.locale
      const badge = document.createElement("span")
      badge.className = "sd-incoming-translated__badge"
      badge.textContent = this.copyValue.translated + " " + source.toUpperCase() + " → " + this.locale.toUpperCase()
      // Browser-local translation is convenient but not a verified source:
      // technical words such as "home page" may be mistranslated.
      badge.title = this.copyValue.semantic_caution || ""
      surface.append(text, badge)

      const details = document.createElement("details")
      details.className = "sd-incoming-original"
      const summary = document.createElement("summary")
      summary.textContent = this.copyValue.original + " " + source.toUpperCase()
      details.append(summary, original)
      item.append(surface, details)
    } catch (_) {
      // Never imply success, modify originals or silently dispatch a paid API.
      if (this.enabled && generation === this.generation) {
        this.status(this.copyValue.partially_unavailable)
      }
    }
  }

  async getTranslator(source, target) {
    const key = source + ":" + target
    if (this.sessions.has(key)) return this.sessions.get(key)
    // Create immediately: Chrome requires a direct user activation to fetch
    // a missing language pack. Awaiting availability() before create() loses
    // that gesture. Unsupported pairs reject and leave the original visible.
    const promise = Promise.resolve(globalThis.Translator.create({
      sourceLanguage: source, targetLanguage: target
    }))
    this.sessions.set(key, promise)
    try {
      return await promise
    } catch (error) {
      this.sessions.delete(key)
      throw error
    }
  }

  restoreOriginals() {
    if (!this.messageList) return
    for (const item of this.messageList.querySelectorAll("[data-message-readable]")) {
      const details = item.querySelector(".sd-incoming-original")
      const original = details?.querySelector("[data-message-original]")
      if (original) item.prepend(original)
      details?.remove()
      item.querySelector(".sd-incoming-translated")?.remove()
      delete item.dataset.translatedFor
    }
  }
}
