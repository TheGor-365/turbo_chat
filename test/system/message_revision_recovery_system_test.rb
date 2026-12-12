require "application_system_test_case"

class MessageRevisionRecoverySystemTest < ApplicationSystemTestCase
  test "missed edits and deletes recover without reloading the conversation" do
    jack, eric = users(:one), users(:two)
    room = Room.create!(name: "revisions-during-reconnect-#{SecureRandom.hex(4)}")
    room.joinables.create!(user: jack)
    room.joinables.create!(user: eric)
    edited = room.messages.create!(user: jack, body: "Edit-before-disconnect",
      origin: "ai_generated", ai_assisted: true)
    deleted = room.messages.create!(user: jack, body: "Delete-before-disconnect")

    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    assert_field "Email", wait: 10
    fill_in "Email", with: eric.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
    visit room_path(room)

    assert_selector "#message_#{edited.id}", text: "Edit-before-disconnect", wait: 15
    assert_selector "#message_#{deleted.id}", text: "Delete-before-disconnect", wait: 10
    assert_selector "turbo-cable-stream-source[channel='RoomMessagesChannel'][connected]",
      visible: :all, wait: 15

    # Wait for initial catch-up, then isolate the manual HTTP path.
    # Removing Cable alone still permits automatic HTTP recovery (timer,
    # visibility and online events). Gate only this room's sync reads until
    # the actual manual click; other requests and native HTTP afterward are unchanged.
    assert_selector "[data-realtime-health-target='syncButton'][aria-busy='false']", visible: :all, wait: 15
    page.execute_script(<<~JS)
      const root = document.querySelector("[data-realtime-health-sync-url-value]")
      const source = root?.querySelector("turbo-cable-stream-source[channel='RoomMessagesChannel']")
      const button = root?.querySelector("[data-realtime-health-target='syncButton']")
      if (!source || !button) throw new Error("Expected room stream and sync control")
      const endpoint = new URL(root.dataset.realtimeHealthSyncUrlValue, location.origin).pathname
      const nativeFetch = window.fetch.bind(window)
      const trace = window.__manualRevisionRecovery = { clicked: false, allowedReads: 0 }
      button.addEventListener("click", event => {
        if (event.isTrusted) trace.clicked = true
      }, { capture: true })
      window.fetch = (url, options) => {
        const request = new URL(url, location.origin)
        if (request.pathname !== endpoint) return nativeFetch(url, options)
        if (!trace.clicked) return Promise.reject(new Error("Test: isolate manual HTTP recovery"))
        trace.allowedReads++
        return nativeFetch(url, options)
      }
      source.remove()
    JS

    edited.update!(body: "Edit-after-disconnect", updated_at: edited.updated_at + 1.second)
    deleted.destroy!
    assert_selector "#message_#{edited.id}", text: "Edit-before-disconnect"
    assert_selector "#message_#{deleted.id}", text: "Delete-before-disconnect"

    click_button "Conversation tools"
    click_button "Sync messages"
    assert_selector "#message_#{edited.id}", text: "Edit-after-disconnect", wait: 15
    mark = find("#message_#{edited.id} [data-message-origin=ai_generated][role=img]", match: :one, wait: 10)
    assert_equal I18n.t("ui.chat_messages.origin.ai_generated"), mark["aria-label"]
    assert_no_selector "#message_#{edited.id}", text: "Edit-before-disconnect", wait: 10
    assert_no_selector "#message_#{deleted.id}", wait: 10
    assert_equal true, page.evaluate_script("window.__manualRevisionRecovery.clicked")
    assert_operator page.evaluate_script("window.__manualRevisionRecovery.allowedReads"), :>=, 1
    assert_current_path room_path(room), ignore_query: true
  end
  test "manual sync during an older in-flight sync queues a fresh reaction snapshot" do
    jack, eric = users(:one), users(:two)
    room = Room.create!(name: "queued-reaction-sync-#{SecureRandom.hex(4)}")
    room.joinables.create!(user: jack)
    room.joinables.create!(user: eric)
    message = room.messages.create!(user: jack, body: "Queued reaction recovery")
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    assert_field "Email", wait: 10
    fill_in "Email", with: eric.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
    visit room_path(room)
    assert_selector "#message_#{message.id}", text: "Queued reaction recovery", wait: 15
    assert_selector "turbo-cable-stream-source[channel='RoomMessagesChannel'][connected]",
      visible: :all, wait: 15
    assert_selector "[data-realtime-health-target='syncButton'][aria-busy='false']", visible: :all, wait: 15

    page.execute_script(<<~JS)
      const source = document.querySelector("turbo-cable-stream-source[channel='RoomMessagesChannel']")
      source.remove()
      const nativeFetch = window.fetch.bind(window)
      const root = document.querySelector("[data-realtime-health-sync-url-value]")
      const endpoint = new URL(root.dataset.realtimeHealthSyncUrlValue, location.origin).pathname
      window.__recoveryReads = 0
      const target = "message_#{message.id}"
      const trace = window.__queuedRecoveryTrace = {reads: [], states: [], streams: []}
      window.__recordQueuedRecoveryState = label => {
        const controller = window.Stimulus?.getControllerForElementAndIdentifier(root, "realtime-health")
        const node = document.getElementById(target)
        trace.states.push({label, syncing: controller?.syncing,
          queued: controller?.manualSyncQueued,
          status: root.dataset.realtimeHealthState,
          busy: root.querySelector("[data-realtime-health-target='syncButton']")?.getAttribute("aria-busy"),
          domVersion: node?.dataset.messageSyncVersion,
          reactionLabels: Array.from(node?.querySelectorAll(".reaction-chip") || []).map(el => el.getAttribute("aria-label"))})
      }
      window.__recordQueuedRecoveryState("before-online")
      document.addEventListener("turbo:before-stream-render", event => {
        if (event.target.getAttribute("target") === target) {
          trace.streams.push(event.target.getAttribute("action"))
        }
      })
      window.fetch = async (url, options) => {
        const requested = new URL(url, location.origin)
        if (requested.pathname !== endpoint) return nativeFetch(url, options)
        const read = ++window.__recoveryReads
        const entry = {read, afterId: requested.searchParams.get("after_id"),
          recheck: requested.searchParams.get("recheck")}
        trace.reads.push(entry)
        let response
        try {
          response = await nativeFetch(url, options)
        } catch (error) {
          entry.error = error.name
          throw error
        }
        entry.status = response.status
        entry.retryAfter = response.headers.get("Retry-After")
        // Inspect only metadata from cloned synthetic test responses. Do not
        // delay the original response or alter queue/retry scheduling.
        response.clone().text().then(html => {
          const doc = new DOMParser().parseFromString(html, "text/html")
          const stream = Array.from(doc.querySelectorAll("turbo-stream")).find(node =>
            node.getAttribute("target") === target)
          const node = stream?.querySelector("template")?.content.querySelector("[data-message-sync-version]")
          entry.targetAction = stream?.getAttribute("action") || null
          entry.targetVersion = node?.dataset.messageSyncVersion || null
          entry.reactionLabels = Array.from(node?.querySelectorAll(".reaction-chip") || []).map(el => el.getAttribute("aria-label"))
        }).catch(error => { entry.inspectError = error.name })
        if (read === 1) {
          // Capture an actual server response BEFORE the reaction is written.
          // Hold only its delivery to simulate the in-flight older read.
          return new Promise(resolve => {
            window.__releaseOlderSync = () => resolve(response)
            root.dataset.testOlderSyncReady = "true"
          })
        }
        return response
      }
      // Trigger the normal background entrypoint, without a manual click.
      window.dispatchEvent(new Event("online"))
    JS
    server_before = (message.reload.updated_at.to_r * 1_000_000).to_i
    begin
      assert_selector "[data-test-older-sync-ready='true']", visible: :all, wait: 10
      page.execute_script('window.__recordQueuedRecoveryState("older-held")')
      message.message_reactions.create!(user: jack, emoji: "👍")
      server_after = (message.reload.updated_at.to_r * 1_000_000).to_i
      assert_operator server_after, :>, server_before, "reaction must advance HTTP reconciliation version"
      assert_no_selector "#message_#{message.id} .reaction-chip"
      click_button "Conversation tools"
      assert_button "Sync messages", disabled: false
      click_button "Sync messages"
      page.execute_script('window.__recordQueuedRecoveryState("first-manual-click")')
      click_button "Conversation tools"
      click_button "Sync messages"
      page.execute_script('window.__recordQueuedRecoveryState("second-manual-click")')
      assert_equal 1, page.evaluate_script("window.__recoveryReads")
      page.execute_script("window.__releaseOlderSync()")
      assert_selector "#message_#{message.id} .reaction-chip[aria-label='React 👍']", wait: 15
      assert_selector "[data-realtime-health-target='syncButton'][aria-busy='false']", visible: :all, wait: 10
      assert_equal 2, page.evaluate_script("window.__recoveryReads")
      assert_current_path room_path(room), ignore_query: true
    rescue Minitest::Assertion
      trace = page.evaluate_script(<<~JS)
        (() => {
          window.__recordQueuedRecoveryState("failure")
          return window.__queuedRecoveryTrace
        })()
      JS
      warn "QUEUED_REACTION_RECOVERY_DIAGNOSTIC #{JSON.generate(trace.merge(
        'serverBefore' => server_before,
        'serverAfter' => server_after,
        'serverFinal' => (message.reload.updated_at.to_r * 1_000_000).to_i,
        'serverReactionCount' => message.message_reactions.count
      ))}"
      raise
    end
  end

  test "reactions missed during disconnected room stream reconcile after HTTP sync" do
    jack, eric = users(:one), users(:two)
    room = Room.create!(name: "reaction-reconnect-#{SecureRandom.hex(4)}")
    room.joinables.create!(user: jack)
    room.joinables.create!(user: eric)
    message = room.messages.create!(user: jack, body: "Reaction recovery")
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    assert_field "Email", wait: 10
    fill_in "Email", with: eric.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
    visit room_path(room)
    assert_selector "#message_#{message.id}", text: "Reaction recovery", wait: 15
    assert_selector "turbo-cable-stream-source[channel='RoomMessagesChannel'][connected]",
      visible: :all, wait: 15

    page.execute_script(<<~JS)
      const source = document.querySelector("turbo-cable-stream-source[channel='RoomMessagesChannel']")
      if (!source) throw new Error("Expected room stream")
      source.remove()
    JS
    # Instrument only this synthetic browser scenario. Do not alter fetch
    # scheduling, retry policy, response delivery or the original assertions.
    page.execute_script(<<~JS)
      const root = document.querySelector("[data-realtime-health-sync-url-value]")
      const endpoint = new URL(root.dataset.realtimeHealthSyncUrlValue, location.origin).pathname
      const target = "message_#{message.id}"
      const nativeFetch = window.fetch.bind(window)
      window.__reactionRecoveryTrace = {
        initialState: root.dataset.realtimeHealthState,
        initialBusy: root.querySelector("[data-realtime-health-target='syncButton']")?.getAttribute("aria-busy"),
        initialVersion: document.getElementById(target)?.dataset.messageSyncVersion,
        reads: [], streams: []
      }
      const trace = window.__reactionRecoveryTrace
      document.addEventListener("turbo:before-stream-render", event => {
        if (event.target.getAttribute("target") === target) {
          trace.streams.push(event.target.getAttribute("action"))
        }
      })
      window.fetch = (url, options) => {
        const request = new URL(url, location.origin)
        if (request.pathname !== endpoint) return nativeFetch(url, options)
        const entry = { afterId: request.searchParams.get("after_id"),
          recheck: request.searchParams.get("recheck") }
        trace.reads.push(entry)
        const pending = nativeFetch(url, options)
        pending.then(response => {
          entry.status = response.status
          response.clone().text().then(html => {
            const doc = new DOMParser().parseFromString(html, "text/html")
            const stream = Array.from(doc.querySelectorAll("turbo-stream")).find(node =>
              node.getAttribute("target") === target)
            entry.targetAction = stream?.getAttribute("action") || null
            entry.targetVersion = stream?.querySelector("template")?.content
              .querySelector("[data-message-sync-version]")?.dataset.messageSyncVersion || null
            entry.targetReactionCount = stream?.querySelector("template")?.content
              .querySelectorAll(".reaction-chip").length || 0
          }).catch(error => { entry.inspectError = error.name })
        }, error => { entry.error = error.name })
        return pending
      }
    JS
    older = message.message_reactions.create!(user: jack, emoji: "👍")
    assert_no_selector "#message_#{message.id} .reaction-chip"
    click_button "Conversation tools"
    click_button "Sync messages"
    begin
      assert_selector "#message_#{message.id} .reaction-chip[aria-label='React 👍']", wait: 15
    rescue Minitest::Assertion
      trace = page.evaluate_script(<<~JS)
        (() => {
          const root = document.querySelector("[data-realtime-health-sync-url-value]")
          const node = document.getElementById("message_#{message.id}")
          return { ...window.__reactionRecoveryTrace,
            finalState: root?.dataset.realtimeHealthState,
            finalBusy: root?.querySelector("[data-realtime-health-target='syncButton']")?.getAttribute("aria-busy"),
            finalVersion: node?.dataset.messageSyncVersion,
            finalReactionCount: node?.querySelectorAll(".reaction-chip").length }
        })()
      JS
      warn "REACTION_RECOVERY_DIAGNOSTIC #{JSON.generate(trace.merge(
        'serverVersion' => (message.reload.updated_at.to_r * 1_000_000).to_i,
        'serverReactionCount' => message.message_reactions.count
      ))}"
      raise
    end

    message.message_reactions.create!(user: eric, emoji: "🔥")
    click_button "Conversation tools"
    click_button "Sync messages"
    assert_selector "#message_#{message.id} .reaction-chip[aria-label='Remove 🔥 reaction']", wait: 15

    older.destroy!
    assert_selector "#message_#{message.id} .reaction-chip[aria-label='React 👍']"
    click_button "Conversation tools"
    click_button "Sync messages"
    assert_no_selector "#message_#{message.id} .reaction-chip[aria-label='React 👍']", wait: 15
    assert_selector "#message_#{message.id} .reaction-chip[aria-label='Remove 🔥 reaction']"
    assert_current_path room_path(room), ignore_query: true
  end
end
