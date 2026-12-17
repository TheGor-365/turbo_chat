import { Controller } from "@hotwired/stimulus"
import consumer from "../channels/consumer"

// Server-authoritative inbox refresh. WebSocket events carry only invalidation,
// not private message content or user-selected identifiers.
export default class extends Controller {
  static values = { url: String, filter: String }

  connect() {
    this.stopped = false
    this.version = 0
    this.request = null
    this.timer = null
    this.subscriptionRejected = false
    this.everConnected = false
    this.contextConnectionLost = false

    // No background polling while ActionCable is healthy. If the socket is
    // unavailable in a visible tab, a bounded HTTP snapshot recovers missed
    // unread badges and notification counts without a reload or new focus.
    this.fallbackPoller = window.setInterval(() => {
      if (this.element.dataset.inboxSyncConnected !== "true" &&
          !this.subscriptionRejected && navigator.onLine !== false) {
        if (document.visibilityState === "visible") this.invalidateContext(true)
        this.schedule(0)
      }
    }, 12000)

    this.onOnline = () => { this.invalidateContext(true); this.schedule(0) }
    this.onOffline = () => { this.contextConnectionLost = true; this.invalidateContext(true) }
    window.addEventListener("online", this.onOnline)
    window.addEventListener("offline", this.onOffline)

    this.onVisibility = () => {
      if (document.visibilityState === "visible") this.schedule(0)
    }
    this.onFocus = () => this.schedule(0)
    document.addEventListener("visibilitychange", this.onVisibility)
    window.addEventListener("focus", this.onFocus)

    this.subscription = consumer.subscriptions.create(
      { channel: "RoomInboxChannel" },
      {
        connected: () => {
          this.subscriptionRejected = false
          this.element.dataset.inboxSyncConnected = "true"
          if (this.everConnected || this.contextConnectionLost) this.invalidateContext(true)
          this.everConnected = true
          this.contextConnectionLost = false
          this.schedule(0)
        },
        disconnected: () => {
          this.element.dataset.inboxSyncConnected = "false"
          this.contextConnectionLost = true
          this.invalidateContext(true)
        },
        rejected: () => {
          // Rejected subscriptions should not continuously poll a potentially
          // unauthorized inbox. A fresh authenticated page reconnects normally.
          this.subscriptionRejected = true
          this.element.dataset.inboxSyncConnected = "false"
          this.contextConnectionLost = true
          this.invalidateContext(true)
        },
        received: (payload) => {
          if (payload?.type === "ai_context_changed") this.invalidateContext(false)
          if (payload?.type === "changed" ||
              payload?.type === "membership_changed") this.schedule(150)
          if (payload?.type === "membership_changed") {
            // Authorization is checked again by the membership snapshot GET.
            // The websocket event contains no room IDs or member details.
            document.dispatchEvent(new Event("room-membership:changed"))
          }
        }
      }
    )
  }

  disconnect() {
    this.stopped = true
    this.version++
    window.clearTimeout(this.timer)
    window.clearInterval(this.fallbackPoller)
    this.request?.abort()
    this.subscription?.unsubscribe()
    document.removeEventListener("visibilitychange", this.onVisibility)
    window.removeEventListener("focus", this.onFocus)
    window.removeEventListener("online", this.onOnline)
    window.removeEventListener("offline", this.onOffline)
    delete this.element.dataset.inboxSyncConnected
  }

  invalidateContext(recovery) {
    if (this.stopped) return
    // Account-scoped signal, deliberately no room identifier. Conservatively
    // invalidate any open room's transient AI review; never fetch a room
    // or an asset named by the wire event.
    document.dispatchEvent(new CustomEvent("ai-room-context:updated", {
      detail: { origin: "realtime", recovery: recovery === true }
    }))
  }

  schedule(delay = 150) {
    if (this.stopped || document.visibilityState !== "visible" || navigator.onLine === false) return
    window.clearTimeout(this.timer)
    this.timer = window.setTimeout(() => this.refresh(), delay)
  }

  async refresh() {
    if (this.stopped || document.visibilityState !== "visible") return
    this.request?.abort()
    const request = new AbortController()
    this.request = request
    const version = ++this.version
    const url = new URL(this.urlValue, window.location.origin)
    url.searchParams.set("inbox", this.filterValue)

    try {
      const response = await fetch(url, {
        credentials: "same-origin",
        cache: "no-store",
        signal: request.signal,
        headers: { Accept: "application/json" }
      })
      if (!response.ok) return

      const snapshot = await response.json()
      if (this.stopped || version !== this.version || request.signal.aborted) return
      if (typeof snapshot.direct !== "string" || typeof snapshot.public !== "string") return

      this.replaceInbox("direct-rooms", snapshot.direct)
      this.replaceInbox("rooms", snapshot.public)
      if (typeof snapshot.groups === "string") this.replaceInbox("private-group-rooms", snapshot.groups)
      if (typeof snapshot.invitations === "string") this.replaceInbox("private-group-invitations", snapshot.invitations)
      if (typeof snapshot.directory === "string") {
        this.replaceInbox("public-room-directory", snapshot.directory)
      }
      if (typeof snapshot.notifications === "string") {
        this.replaceInbox("notifications-nav", snapshot.notifications)
      }
    } catch (error) {
      // Keep the existing list if offline. Reconnect/visibility will reconcile.
      if (error.name !== "AbortError") this.element.dataset.inboxSyncStale = "true"
    } finally {
      if (this.request === request) this.request = null
    }
  }

  replaceInbox(id, html) {
    const target = this.element.querySelector("#" + id)
    if (!target) return
    const parsed = new DOMParser().parseFromString(html, "text/html")
    target.replaceChildren(...Array.from(parsed.body.childNodes, (node) => document.importNode(node, true)))
    delete this.element.dataset.inboxSyncStale
  }
}
