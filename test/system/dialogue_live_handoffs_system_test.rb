# frozen_string_literal: true

require "application_system_test_case"
require "warden/test/helpers"
require "minitest/mock"

class DialogueLiveHandoffsSystemTest < ApplicationSystemTestCase
  include Warden::Test::Helpers

  test "live queue opens read-only, explicit acknowledgement and uncertain status use GET without replay" do
    owner, peer = users(:one), users(:two)
    room = Room.create_private_room([owner, peer], "private_#{[owner.id, peer.id].sort.join('_')}")
    scope = AiWorkspace::DialoguePilotScope::Scope.new(room_id: room.id,
      owner_id: owner.id, customer_id: peer.id, fingerprint: "a" * 64)
    Warden.test_mode!
    login_as owner, scope: :user

    # The real inbox stays production-only. Intercept only the new browser
    # requests with bounded fixtures; backend acceptance is independently
    # exercised by the PostgreSQL live owner handoff process drill.
    AiWorkspace::DialoguePilotScope.stub(:current, scope) do
      visit room_path(room, ui_locale: :en)
      assert_selector "#sd-dialogue-live-handoffs", visible: :all
      fill_in "chat-text", with: "I will review the request before committing to a price."
      before = [Message.count, Notification.count, AiUsageReservation.count, AiDialogueLiveOperatorHandoff.count]
      page.execute_script <<~JS
        const originalFetch = window.fetch.bind(window)
        window.handoffRequests = []
        let patches = 0
        const stamp = "2026-12-26T12:00:00.123456Z"
        function item(id, status, reason) {
          return {id, status, reason, source_message_id: 987654321, policy_revision: 3,
            created_at: stamp, acknowledged_at: status === "pending" ? null : stamp,
            paid_authorized: false, send_authorized: false}
        }
        function json(value, status = 200) {
          return Promise.resolve(new Response(JSON.stringify(value), {status,
            headers: {"Content-Type": "application/json"}}))
        }
        // Test-only token fallback for local system test configuration.
        if (!document.querySelector('meta[name="csrf-token"]')) {
          const meta = document.createElement("meta")
          meta.name = "csrf-token"; meta.content = "fixture-only"; document.head.append(meta)
        }
        window.fetch = (url, options = {}) => {
          if (!String(url).includes("/ai/live-owner-handoffs")) return originalFetch(url, options)
          window.handoffRequests.push({method: options.method, body: options.body,
            cache: options.cache, redirect: options.redirect, credentials: options.credentials})
          if (options.method === "GET") return json({items: [
            item(21, patches >= 1 ? "acknowledged" : "pending", "approved_faq_required"),
            item(22, patches >= 2 ? "stale" : "pending", "payment_or_refund"),
            item(23, patches >= 3 ? "acknowledged" : "pending", "missing_required_fact")
          ]})
          patches += 1
          if (patches === 1) return json({item: item(21, "acknowledged", "approved_faq_required")})
          if (patches === 2) return json({error: "handoff_already_acknowledged"}, 409)
          return Promise.reject(new Error("fixture connection interrupted after request"))
        }
      JS
      assert_equal [], page.evaluate_script("window.handoffRequests")
      find(".sd-g1-workspace-launch").click
      find("#sd-mobile-workspace [data-workspace-tab='room']").click
      assert_equal [], page.evaluate_script("window.handoffRequests")
      find("#sd-room-dialogue-automation > summary").click
      root = "#sd-dialogue-live-handoffs"
      within root do
        assert_selector "li", count: 3
        assert_text "Approved FAQ needed"
        assert_equal ["GET"], page.evaluate_script("window.handoffRequests.map(r => r.method)")
        assert_no_selector "[data-source-message-id]", visible: :all
        refute_includes page.evaluate_script("document.querySelector(\'#sd-dialogue-live-handoffs\').outerHTML"), "987654321"
        first("button.sd-dialogue-live-handoffs__ack").click
        assert_text "Marked as seen."
        assert_selector "button.sd-dialogue-live-handoffs__ack", count: 2
        first("button.sd-dialogue-live-handoffs__ack").click
        assert_text "No longer current"
        assert_equal %w[GET PATCH PATCH GET], page.evaluate_script("window.handoffRequests.map(r => r.method)")
        assert_selector "button.sd-dialogue-live-handoffs__ack", count: 1
        find("button.sd-dialogue-live-handoffs__ack").click
        assert_text "Could not confirm acknowledgement."
        assert_no_selector "button.sd-dialogue-live-handoffs__ack"
        find("button[aria-label='Check handoff status again']").click
        assert_selector "li", count: 3
        assert_no_selector "button.sd-dialogue-live-handoffs__ack"
      end
      assert_equal %w[GET PATCH PATCH GET PATCH GET], page.evaluate_script("window.handoffRequests.map(r => r.method)")
      requests = page.evaluate_script("window.handoffRequests.filter(r => r.method === 'PATCH')")
      requests.each do |request|
        assert_equal({"handoff" => {"confirmed" => true, "expected_status" => "pending"}}, JSON.parse(request.fetch("body")))
        assert_equal ["no-store", "error", "same-origin"], request.values_at("cache", "redirect", "credentials")
      end
      find("#sd-room-dialogue-automation > summary").click
      assert_no_selector "#{root} li", visible: :all
      assert_equal "I will review the request before committing to a price.", find("#chat-text", visible: :all).value
      assert_equal before, [Message.count, Notification.count, AiUsageReservation.count, AiDialogueLiveOperatorHandoff.count]
    end
  ensure
    Warden.test_reset!
  end
end
