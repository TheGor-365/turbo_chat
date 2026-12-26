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
        [320, 360, 390, 400, 430, 600, 768, 1024, 1440, 1920].each do |width|
          page.current_window.resize_to(width, 900)
          assert_handoff_geometry("#{width}px")
        end
        page.current_window.resize_to(390, 844)
        original_theme = page.evaluate_script("document.documentElement.getAttribute('data-theme')")
        colors = []
        begin
          %w[dark light system].each do |theme|
            page.execute_script("document.documentElement.setAttribute('data-theme', arguments[0])", theme)
            assert_handoff_geometry("#{theme} 390px")
            colors << page.evaluate_script("getComputedStyle(document.querySelector('#sd-dialogue-live-handoffs li')).backgroundColor")
          end
          refute_equal colors[0], colors[1], "handoff surfaces must follow the theme"
          page.driver.browser.execute_cdp("Emulation.setEmulatedMedia",
            features: [{name: "prefers-reduced-motion", value: "reduce"}])
          assert_equal "none", page.evaluate_script("getComputedStyle(document.querySelector('#sd-dialogue-live-handoffs ul')).animationName")
        ensure
          page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [])
          page.execute_script("if (arguments[0] === null) document.documentElement.removeAttribute('data-theme'); else document.documentElement.setAttribute('data-theme', arguments[0])", original_theme)
          page.current_window.resize_to(1400, 1000)
        end
        assert_equal ["GET"], page.evaluate_script("window.handoffRequests.map(r => r.method)")
        assert_no_selector "[data-source-message-id]", visible: :all
        refute_includes page.evaluate_script("document.querySelector(\'#sd-dialogue-live-handoffs\').outerHTML"), "987654321"
        first("button.sd-dialogue-live-handoffs__ack").send_keys(:space)
        assert_text "Marked as seen."
        assert_equal true, page.evaluate_script("document.activeElement.matches('#sd-dialogue-live-handoffs [role=status]')")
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
        assert_equal true, page.evaluate_script("document.activeElement.matches('#sd-dialogue-live-handoffs h4')")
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
  private

  def assert_handoff_geometry(description)
    geometry = page.evaluate_script(<<~JS)
      (() => {
        const root = document.querySelector("#sd-dialogue-live-handoffs")
        const rows = [...root.querySelectorAll("li")]
        const buttons = [...root.querySelectorAll("li button")]
        const rect = element => element.getBoundingClientRect()
        return {root: root.clientWidth, scroll: root.scrollWidth,
          viewport: innerWidth, document: document.documentElement.scrollWidth,
          rows: rows.every(row => row.scrollWidth <= row.clientWidth + 1),
          buttons: buttons.length, targets: buttons.every(button => {
            const icon = button.querySelector(".sd-icon"), caption = button.querySelector("span")
            return rect(button).width >= 43.5 && rect(button).height >= 43.5 &&
              rect(icon).height > parseFloat(getComputedStyle(caption).fontSize) &&
              (button.getAttribute("aria-label") || "").trim().length > 0
          })}
      })()
    JS
    assert_operator geometry.fetch("document"), :<=, geometry.fetch("viewport") + 1, description
    assert_operator geometry.fetch("scroll"), :<=, geometry.fetch("root") + 1, description
    assert geometry.fetch("rows"), "#{description}: #{geometry.inspect}"
    assert_operator geometry.fetch("buttons"), :>, 0, description
    assert geometry.fetch("targets"), "#{description}: #{geometry.inspect}"
  end
end
