# frozen_string_literal: true

require "application_system_test_case"
require "warden/test/helpers"

class DialogueLiveReceiptsSystemTest < ApplicationSystemTestCase
  include Warden::Test::Helpers

  test "owner sees committed reply and explicitly acknowledges receipt without claiming delivery" do
    owner, peer = users(:one), users(:two)
    room = Room.create_private_room([owner, peer], "private_#{[owner.id, peer.id].sort.join('_')}")
    scope = AiWorkspace::DialoguePilotScope::Scope.new(room_id: room.id,
      owner_id: owner.id, customer_id: peer.id, fingerprint: "b" * 64)
    Warden.test_mode!
    login_as owner, scope: :user

    AiWorkspace::DialoguePilotScope.stub(:current, scope) do
      visit room_path(room, ui_locale: :en)
      assert_selector "#sd-dialogue-live-receipts", visible: :all
      fill_in "chat-text", with: "Keep this draft while reviewing the receipt."
      before = [Message.count, Notification.count, AiUsageReservation.count]
      page.execute_script <<~JS
        const originalFetch = window.fetch.bind(window)
        window.receiptRequests = []
        const acknowledged = new Set()
        const stamp = "2026-12-28T10:15:30.123456Z"
        function entry(id) {
          const seen = acknowledged.has(id)
          return {event_id: id, receipt_id: id + 20, message_id: id + 40, message_present: id === 51,
            committed_at: stamp, receipt_status: seen ? "acknowledged" : "pending",
            acknowledged_at: seen ? "2026-12-28T10:16:00.123456Z" : null,
            external_delivery_status: "not_attempted", paid_authorized: false,
            send_authorized: false, retry_authorized: false}
        }
        function json(value, status = 200) {
          return Promise.resolve(new Response(JSON.stringify(value), {status,
            headers: {"Content-Type": "application/json"}}))
        }
        if (!document.querySelector('meta[name="csrf-token"]')) {
          const meta = document.createElement("meta")
          meta.name = "csrf-token"; meta.content = "fixture-only"; document.head.append(meta)
        }
        window.fetch = (url, options = {}) => {
          if (!String(url).includes("/ai/live-owner-receipts")) return originalFetch(url, options)
          window.receiptRequests.push({url: String(url), method: options.method, body: options.body,
            cache: options.cache, redirect: options.redirect, credentials: options.credentials})
          if (options.method === "GET") return json({entries: [entry(51), entry(52)], next_event_id: 52,
            more_events: false, origin: "live_committed", paid_authorized: false,
            send_authorized: false, retry_authorized: false})
          const id = Number(String(url).split("/").at(-2))
          acknowledged.add(id)
          if (id === 52) return Promise.reject(new Error("fixture response lost after commit"))
          return json({entry: entry(id)})
        }
      JS
      assert_equal [], page.evaluate_script("window.receiptRequests")
      find(".sd-g1-workspace-launch").click
      find("#sd-mobile-workspace [data-workspace-tab='room']").click
      assert_equal [], page.evaluate_script("window.receiptRequests")
      find("#sd-room-dialogue-automation > summary").click
      root = "#sd-dialogue-live-receipts"
      within root do
        assert_text "Committed AI replies"
        assert_text "Reply committed · awaiting review"
        assert_text "The original message is present in the chat."
        assert_text "The original message is no longer present."
        assert_text "External delivery has not been checked."
        assert_selector "button.sd-dialogue-live-receipts__ack", count: 2
        first("button.sd-dialogue-live-receipts__ack").click
        assert_text "Receipt marked as seen."
        assert_text "Reply committed · reviewed"
        assert_selector "button.sd-dialogue-live-receipts__ack", count: 1
        assert_equal true, page.evaluate_script("document.activeElement.matches('#sd-dialogue-live-receipts [role=status]')")
        find("button.sd-dialogue-live-receipts__ack").click
        assert_text "Could not confirm acknowledgement. Check the status again."
        assert_no_selector "button.sd-dialogue-live-receipts__ack", visible: :all
        assert_equal %w[GET PATCH PATCH], page.evaluate_script("window.receiptRequests.map(r => r.method)")
        find("button[data-dialogue-live-receipts-target='retry']").click
        assert_selector "li", count: 2
        assert_text "Reply committed · reviewed", count: 2
        assert_no_selector "button.sd-dialogue-live-receipts__ack"
        assert_text "The original message is no longer present."
      end
      requests = page.evaluate_script("window.receiptRequests")
      assert_equal %w[GET PATCH PATCH GET], requests.map { |request| request.fetch("method") }
      assert_includes requests.first.fetch("url"), "after_event_id=0&limit=20"
      assert_includes requests.last.fetch("url"), "after_event_id=0&limit=20"
      requests.select { |request| request.fetch("method") == "PATCH" }.each do |request|
        assert_equal({"receipt" => {"confirmed" => true, "expected_status" => "pending"}},
          JSON.parse(request.fetch("body")))
        assert_equal ["no-store", "error", "same-origin"],
          request.values_at("cache", "redirect", "credentials")
      end
      find("#sd-room-dialogue-automation > summary").click
      assert_no_selector "#{root} li", visible: :all
      assert_equal "Keep this draft while reviewing the receipt.", find("#chat-text", visible: :all).value
      assert_equal before, [Message.count, Notification.count, AiUsageReservation.count]
    end
  ensure
    Warden.test_reset!
  end
end
