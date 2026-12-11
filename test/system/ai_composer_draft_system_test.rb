require "application_system_test_case"

class AiComposerDraftSystemTest < ApplicationSystemTestCase
  def login_user(user)
    Capybara.current_session.reset!
    visit root_path
    page.execute_script("Object.keys(window.localStorage).filter(k => k.startsWith('turbo-chat:writing:v1:user:')).forEach(k => window.localStorage.removeItem(k))")
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    fill_in "Email", with: user.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
  end

  # Exercise the real logout and login without Capybara reset!/cookie/storage
  # clearing: the application itself must invalidate and purge the old draft.
  def switch_account_without_browser_reset(user, from_room: false)
    unless from_room
      # The ordinary Home boundary is already covered. For the independent
      # active-room regression, leave the room's realtime controllers running.
      keys_before = composer_draft_keys.sort
      visit root_path(ui_locale: :en)
      assert_selector "body[data-composer-draft-actor]:not([data-composer-draft-actor=''])"
      assert_equal keys_before, composer_draft_keys.sort
    end
    find(".sd-nav__logout-button").click
    assert_current_path root_path, ignore_query: true, wait: 15
    assert_selector "body[data-composer-draft-actor=''] .sd-nav__auth-link", visible: :all, wait: 15
    assert_no_selector "form.sd-nav__logout", visible: :all
    assert_no_selector "html[data-turbo-preview]", visible: :all
    # Use the rendered sign-in link rather than a second competing driver
    # navigation; preserve the same browser storage and cookies.
    find("a.sd-nav__auth-link[href='#{new_user_session_path}']").click
    assert_current_path new_user_session_path, ignore_query: true, wait: 15
    assert_selector ".sd-auth-form #user_email", wait: 10
    assert_equal 0, composer_draft_keys.length
    fill_in "user_email", with: user.email
    fill_in "user_password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
    assert_selector "body[data-composer-draft-actor='#{user.id}']"
  rescue Capybara::ExpectationNotMet, Minitest::Assertion => error
    # No session cookies, draft text, passwords or full HTML in diagnostics.
    state = page.evaluate_script(<<~JS)
      ({
        path: location.pathname,
        actorPresent: Boolean(document.body?.dataset.composerDraftActor),
        preview: document.documentElement.hasAttribute("data-turbo-preview"),
        loginForm: Boolean(document.querySelector(".sd-auth-form #user_email")),
        errorDialog: Boolean(document.querySelector(".sd-ui-error-dialog[open]")),
        readyState: document.readyState
      })
    JS
    flunk "#{error.message}; authentication boundary: #{state.inspect}"
  end

  def composer_draft_keys
    page.evaluate_script("Object.keys(sessionStorage).filter(key => key.startsWith('turbo-chat:composer-draft:v1:'))")
  end

  # Observe real Chromium network transport without replacing the response.
  # These markers contain only test status, never the draft or credentials.
  def observe_composer_network
    page.execute_script(<<~JS)
      const root = document.documentElement
      const markNetwork = () => { root.dataset.draftNetwork = navigator.onLine ? "online" : "offline" }
      markNetwork()
      window.addEventListener("online", markNetwork)
      window.addEventListener("offline", markNetwork)
      const originalFetch = window.fetch
      window.fetch = function(...args) {
        const result = originalFetch.apply(this, args)
        if (typeof args[0] === "string" && args[0].endsWith("/composer_draft_context")) {
          result.then(response => { root.dataset.draftProbe = String(response.status) },
            () => { root.dataset.draftProbe = "transport-error" })
        }
        return result
      }
    JS
  end

  def emulate_composer_network(browser, offline:)
    browser.execute_cdp("Network.emulateNetworkConditions", offline: offline,
      latency: 0, downloadThroughput: -1, uploadThroughput: -1)
  end

  def dm_for(alice, bob)
    Room.create_private_room([alice, bob], "private_#{[alice.id, bob.id].sort.join('_')}")
  end

  test "human draft recovers on reload and AI applied edits stay isolated across rooms and actors" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    other = Room.create!(name: "Staging catalogue scope review")
    other.joinables.create!(user: jack)
    original = "Eric, please check whether zero quantity returns HTTP 422 on staging. Friday is proposed, not approved; the USD 1,200 budget is not approved."
    edited = "Eric, separate the zero-quantity HTTP 422 from the missing-field case at quantity=2. Do not estimate until the controller and tests are reviewed."
    unrelated = "The product catalogue remains outside phase one. Please record the requested scope separately."
    peer = "Jack, I will report the staging evidence for zero quantity separately from quantity=2. Production remains unverified."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(room)
      fill_in "chat-text", with: original
      visit room_path(room)
      assert_field "chat-text", with: original
      open_message_settings_from_launcher
      fill_in "Editable working copy", with: edited
      click_button "Apply to message"
      assert_field "chat-text", with: edited
      visit room_path(room)
      assert_field "chat-text", with: edited
      visit room_path(other)
      assert_field "chat-text", with: ""
      fill_in "chat-text", with: unrelated
      visit room_path(room)
      assert_field "chat-text", with: edited
      visit room_path(other)
      assert_field "chat-text", with: unrelated
      assert_equal 2, composer_draft_keys.length
      switch_account_without_browser_reset(eric)
      visit room_path(room)
      assert_field "chat-text", with: ""
      fill_in "chat-text", with: peer
      visit room_path(room)
      assert_field "chat-text", with: peer
      assert_equal 1, composer_draft_keys.length
      switch_account_without_browser_reset(jack)
      visit room_path(room)
      assert_field "chat-text", with: ""
    end
  end

  test "recovered human draft does not emit input or a typing action" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    original = "Eric, verify the staging HTTP 422 at zero quantity separately from quantity=2. Production, delivery and price remain unapproved."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(room)
      assert_selector '#single_room[data-typing-indicator-connected="true"]', wait: 15
      fill_in "chat-text", with: original
      # Capture input from the earliest script of the next document, not after
      # Stimulus connect has already restored the text.
      cdp = page.driver.browser.execute_cdp("Page.addScriptToEvaluateOnNewDocument", source: <<~JS)
        window.__composerRecoveryInputs = 0
        document.addEventListener("input", event => {
          if (event.target.id === "chat-text") window.__composerRecoveryInputs++
        }, true)
      JS
      begin
        visit room_path(room)
        assert_field "chat-text", with: original
        assert_selector '#single_room[data-typing-indicator-connected="true"]', wait: 15
        state = page.evaluate_script(<<~JS)
          (() => {
            const controller = window.Stimulus.getControllerForElementAndIdentifier(
              document.querySelector("#single_room"), "typing-indicator")
            return { inputs: window.__composerRecoveryInputs, active: controller.active,
              lastSent: controller.lastSent, ready: controller.ready }
          })()
        JS
        assert_equal({ "inputs" => 0, "active" => false, "lastSent" => 0, "ready" => true }, state)
        # Positive control: a real subsequent edit still invokes normal typing.
        fill_in "chat-text", with: original + " Record the evidence before estimating."
        assert_operator page.evaluate_script("window.__composerRecoveryInputs"), :>, 0
        assert_operator page.evaluate_script(<<~JS), :>, 0
          window.Stimulus.getControllerForElementAndIdentifier(
            document.querySelector("#single_room"), "typing-indicator").lastSent
        JS
      ensure
        page.driver.browser.execute_cdp("Page.removeScriptToEvaluateOnNewDocument", identifier: cdp.fetch("identifier"))
      end
    end
  end

  test "draft Undo survives reload and removed membership never restores its old text" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    original = "Eric, check staging for the zero-quantity HTTP 422 before estimating. Friday and USD 1,200 are not approved."
    revised = "Eric, distinguish the missing-field issue at quantity=2 from HTTP 422 with zero quantity. Production is unverified."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(room)
      fill_in "chat-text", with: original
      open_message_settings_from_launcher
      fill_in "Editable working copy", with: revised
      click_button "Apply to message"
      assert_field "chat-text", with: revised
      click_button "Undo applied edit"
      assert_field "chat-text", with: original
      visit room_path(room)
      assert_field "chat-text", with: original
      old_key = composer_draft_keys.fetch(0)
      room.participants.find_by!(user: jack).destroy!
      visit room_path(room)
      assert_no_selector "#chat-text", visible: :all
      room.participants.create!(user: jack)
      visit room_path(room)
      assert_field "chat-text", with: ""
      assert_not_includes composer_draft_keys, old_key
    end
  end

  test "real HTTP validation rejection retains the draft and later successful Send does not resurrect it" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    foreign = Room.create!(name: "Unrelated catalogue diagnostics")
    foreign.joinables.create!(user: eric)
    foreign_message = foreign.messages.create!(user: eric, body: "Catalogue remains outside phase one.")
    original = "Eric, please report the staging HTTP 422 evidence separately from quantity=2. Do not commit to a date or price."
    login_user(jack)
    visit room_path(room)
    fill_in "chat-text", with: original
    # A foreign reply target is a real server-side validation error, not a
    # synthetic success/failure event or a provider call.
    page.execute_script("document.querySelector('input[name=\"message[reply_to_id]\"]').value = arguments[0]", foreign_message.id)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      click_button "Send"
      assert_selector ".composer-feedback", text: /Message not sent: Reply target is unavailable/
      assert_field "chat-text", with: original
      visit room_path(room)
      assert_field "chat-text", with: original
    end
    assert_no_difference "AiUsageReservation.count" do
      assert_difference "Message.count", 1 do
        click_button "Send"
        assert_selector "#messages-container", text: original, wait: 15
        assert_field "chat-text", with: ""
      end
      visit room_path(room)
      assert_field "chat-text", with: ""
      assert_empty composer_draft_keys
    end
  end

  test "editing during an actual synthetic Send retains only the later human draft" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    sent = "Eric, please inspect the staging HTTP 422 response for zero quantity before estimating."
    later = "Also distinguish quantity=2 with the missing field. Friday and USD 1,200 remain unapproved."
    login_user(jack)
    visit room_path(room)
    fill_in "chat-text", with: sent
    # The real Turbo request has already captured the submitted FormData.
    # A document listener runs after the form's submit-start action and
    # deterministically models a later human edit while the request is pending.
    page.execute_script(<<~JS, later)
      const later = arguments[0]
      document.addEventListener("turbo:submit-start", event => {
        const field = event.target.querySelector("#chat-text")
        if (!field) throw new Error("Expected canonical composer")
        field.value = later
        field.dispatchEvent(new Event("input", {bubbles: true}))
      }, {once: true})
    JS
    assert_no_difference "AiUsageReservation.count" do
      assert_difference "Message.count", 1 do
        click_button "Send"
        assert_selector "#messages-container", text: sent, wait: 15
        assert_field "chat-text", with: later
        assert_selector "button[data-message-composer-target='submit']:not([disabled])"
      end
      assert_equal sent, room.messages.order(:id).last.body
      visit room_path(room)
      assert_field "chat-text", with: later
      assert_equal 1, composer_draft_keys.length
    end
  end

  test "guarded switcher Cancel keeps draft and confirmed destination discards only source" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    other = Room.create!(name: "Staging catalogue scope")
    other.joinables.create!(user: jack)
    original = "Eric, verify staging HTTP 422 without promising the proposed Friday delivery or USD 1,200 budget."
    other_text = "Catalogue work is outside phase one. Please keep its scope separate."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(other)
      fill_in "chat-text", with: other_text
      visit room_path(room)
      fill_in "chat-text", with: original
      find(".sd-room-switcher__trigger").click
      find("a[data-room-switcher-row='#{other.id}']").click
      assert_selector "#sd-confirm-dialog[open]"
      find("#sd-confirm-dialog [data-confirm-cancel]").click
      assert_current_path room_path(room)
      assert_field "chat-text", with: original
      assert_no_selector "#sd-confirm-dialog[open]"
      find("a[data-room-switcher-row='#{other.id}']").click
      assert_selector "#sd-confirm-dialog[open]"
      find("#sd-confirm-dialog [data-confirm-accept]").click
      assert_current_path room_path(other), wait: 15
      assert_field "chat-text", with: other_text
      visit room_path(room)
      assert_field "chat-text", with: ""
      assert_equal 1, composer_draft_keys.length
    end
  end

  test "failed guarded visit retains the source draft without discarding the destination draft" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    other = Room.create!(name: "Catalogue follow-up scope")
    other.joinables.create!(user: jack)
    original = "Eric, the staging HTTP 422 needs diagnosis before any delivery estimate. Friday is not approved."
    destination = "Catalogue scope is separate from the HTTP 422 investigation; do not merge the estimates."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(other)
      fill_in "chat-text", with: destination
      visit room_path(room)
      fill_in "chat-text", with: original
      # Use Turbo's actual request boundary, not window.fetch (Turbo captures
      # its native transport before test injection). The existing RoomsController
      # returns tagged HTTP 400 for an invalid focus. The ACL recheck is unchanged.
      page.execute_script(<<~JS, room_path(other))
        const destination = arguments[0]
        document.addEventListener("turbo:before-fetch-request", event => {
          const url = event.detail.url
          if (url.pathname === destination && !url.search) {
            url.searchParams.set("focus", "invalid")
            window.__draftVisitRejected = true
          }
        })
      JS
      find(".sd-room-switcher__trigger").click
      find("a[data-room-switcher-row='#{other.id}']").click
      assert_selector "#sd-confirm-dialog[open]"
      find("#sd-confirm-dialog [data-confirm-accept]").click
      assert_selector "dialog.sd-ui-error-dialog[open]", wait: 10
      assert_selector "dialog.sd-ui-error-dialog", text: "HTTP 400"
      assert_equal true, page.evaluate_script("window.__draftVisitRejected")
      within "dialog.sd-ui-error-dialog" do
        click_button "Close and continue"
      end
      assert_no_selector "dialog.sd-ui-error-dialog[open]"
      assert_selector ".sd-room-switcher__notice:not([hidden])"
      assert_current_path room_path(room)
      assert_selector "#single_room:not([inert])"
      assert_field "chat-text", with: original
      assert_equal 2, composer_draft_keys.length
      visit room_path(room)
      assert_field "chat-text", with: original
      visit room_path(other)
      assert_field "chat-text", with: destination
    end
  end

  test "storage write denial warns without losing the live editor or restoring its older copy" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    original = "Eric, staging HTTP 422 remains unverified; check the zero-quantity case."
    revised = "Eric, HTTP 422 at zero quantity needs separate evidence from quantity=2. Price and deadline remain unapproved."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      assert_equal 1, composer_draft_keys.length
      # Deny only composer-draft writes, leaving other UI caches and removal
      # intact. This is quota/write-denial coverage, not total storage denial.
      page.execute_script(<<~JS)
        const originalSet = Storage.prototype.setItem
        Storage.prototype.setItem = function(key, value) {
          if (this === sessionStorage && key.startsWith("turbo-chat:composer-draft:v1:")) {
            throw new DOMException("Synthetic storage quota", "QuotaExceededError")
          }
          return originalSet.call(this, key, value)
        }
      JS
      fill_in "chat-text", with: revised
      assert_selector "[data-message-composer-target='draftFeedback']", text: "Draft recovery is unavailable in this browser."
      assert_field "chat-text", with: revised
      assert_empty composer_draft_keys
      visit room_path(room, ui_locale: :en)
      assert_field "chat-text", with: ""
      assert_no_selector "[data-message-composer-target='draftFeedback']", visible: true
      fill_in "chat-text", with: revised
      visit room_path(room, ui_locale: :en)
      assert_field "chat-text", with: revised
    end
  end

  test "transient storage read denial warns without destroying the saved text" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    original = "Eric, the zero-quantity HTTP 422 needs staging evidence before an estimate. Friday and the proposed budget remain unapproved."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      assert_equal 1, composer_draft_keys.length
      cdp = page.driver.browser.execute_cdp("Page.addScriptToEvaluateOnNewDocument", source: <<~JS)
        const originalGet = Storage.prototype.getItem
        Storage.prototype.getItem = function(key) {
          if (this === sessionStorage && key.startsWith("turbo-chat:composer-draft:v1:")) {
            throw new DOMException("Synthetic read denial", "SecurityError")
          }
          return originalGet.call(this, key)
        }
      JS
      begin
        visit room_path(room, ui_locale: :en)
        assert_selector "[data-message-composer-target='draftFeedback']", text: "Draft recovery is unavailable in this browser."
        assert_field "chat-text", with: ""
        assert_equal 1, composer_draft_keys.length
      ensure
        page.driver.browser.execute_cdp("Page.removeScriptToEvaluateOnNewDocument", identifier: cdp.fetch("identifier"))
      end
      visit room_path(room, ui_locale: :en)
      assert_field "chat-text", with: original
      assert_no_selector "[data-message-composer-target='draftFeedback']", visible: true
    end
  end

  test "direct logout from an active private room does not recover the previous actor draft" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    original = "Eric, investigate zero-quantity HTTP 422 on staging. Neither Friday nor the USD 1,200 estimate is approved."
    peer = "Jack, I will distinguish quantity=2 from zero quantity in the validation evidence. Production remains unverified."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(room, ui_locale: :en)
      assert_selector '#single_room[data-typing-indicator-connected="true"]', wait: 15
      fill_in "chat-text", with: original
      assert_field "chat-text", with: original
      assert_equal 1, composer_draft_keys.length
      old_key = composer_draft_keys.first
      # No navigation to Home before logout, no browser reset, no cookie edits.
      switch_account_without_browser_reset(eric, from_room: true)
      visit room_path(room, ui_locale: :en)
      assert_selector "body[data-composer-draft-actor='#{eric.id}']"
      assert_field "chat-text", with: ""
      assert_empty composer_draft_keys
      fill_in "chat-text", with: peer
      visit room_path(room)
      assert_field "chat-text", with: peer
      assert_not_includes composer_draft_keys, old_key
    end
  end

  test "another tab signing in as a different actor cannot restore the original tab draft on server reentry" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    original = "Eric, preserve the staging HTTP 422 evidence separately from quantity=2. The proposed delivery date remains unapproved."
    second = "Eric, the catalogue follow-up is a separate scope; please do not combine estimates."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      old_key = composer_draft_keys.fetch(0)
      first_window = current_window
      other_window = open_new_window
      begin
        within_window other_window do
          visit room_path(room, ui_locale: :en)
          assert_selector "body[data-composer-draft-actor='#{jack.id}']"
          # Whether Chrome copied the opener's sessionStorage or not, a
          # subsequent independent write must not mutate the first tab.
          fill_in "chat-text", with: second
          assert_field "chat-text", with: second
        end
        within_window first_window do
          assert_field "chat-text", with: original
          assert_equal [old_key], composer_draft_keys
        end
        within_window other_window do
          switch_account_without_browser_reset(eric)
          assert_selector "body[data-composer-draft-actor='#{eric.id}']"
        end
        within_window first_window do
          # This is the actual authorized HTTP reentry boundary, not proof
          # that a still-open stale document is cleared instantaneously.
          visit room_path(room, ui_locale: :en)
          assert_selector "body[data-composer-draft-actor='#{eric.id}']"
          assert_field "chat-text", with: ""
          assert_empty composer_draft_keys
        end
      ensure
        other_window.close unless other_window.closed?
      end
    end
  end

  test "real transport denial during switcher ACL recheck preserves both room drafts" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    other = Room.create!(name: "Catalogue evidence follow-up")
    other.joinables.create!(user: jack)
    source_text = "Eric, the zero-quantity HTTP 422 requires staging evidence before we estimate the fix."
    other_text = "Keep catalogue scope separate from the quantity validation investigation."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(other, ui_locale: :en)
      fill_in "chat-text", with: other_text
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: source_text
      find(".sd-room-switcher__trigger").click
      find("a[data-room-switcher-row='#{other.id}']").click
      assert_selector "#sd-confirm-dialog[open]"
      # Block the actual directory transport in Chromium after the authorized
      # list has been displayed. Do not synthesize a fetch error or HTTP status.
      directory = page.evaluate_script(<<~JS)
        new URL(document.querySelector("[data-room-switcher-url-value]").dataset.roomSwitcherUrlValue, location.origin).href
      JS
      browser = page.driver.browser
      browser.execute_cdp("Network.enable")
      browser.execute_cdp("Network.setBlockedURLs", urls: [directory + "*"])
      begin
        find("#sd-confirm-dialog [data-confirm-accept]").click
        assert_selector ".sd-room-switcher__notice:not([hidden])", wait: 15
        assert_current_path room_path(room), ignore_query: true
        assert_selector "#single_room:not([inert])"
        assert_field "chat-text", with: source_text
        assert_equal 2, composer_draft_keys.length
      ensure
        browser.execute_cdp("Network.setBlockedURLs", urls: [])
        browser.execute_cdp("Network.disable")
      end
      visit room_path(room)
      assert_field "chat-text", with: source_text
      visit room_path(other)
      assert_field "chat-text", with: other_text
    end
  end

  test "post-ACL HTML transport denial keeps the source editor and permits explicit retry" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    other = Room.create!(name: "Catalogue scope evidence")
    other.joinables.create!(user: jack)
    source_text = "Eric, verify zero-quantity HTTP 422 on staging before estimating. Production remains unverified."
    other_text = "Keep catalogue follow-up separate from the missing-field case at quantity=2."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(other, ui_locale: :en)
      fill_in "chat-text", with: other_text
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: source_text
      find(".sd-room-switcher__trigger").click
      find("a[data-room-switcher-row='#{other.id}']").click
      assert_selector "#sd-confirm-dialog[open]"
      target = page.evaluate_script("new URL(arguments[0], location.origin).href", room_path(other))
      # The directory recheck is NOT blocked. Only the exact destination HTML
      # request fails in Chrome. Observe the real error, but do NOT prevent
      # default in the test. The application owns the recovery policy.
      page.execute_script(<<~JS, target)
        const target = arguments[0]
        document.addEventListener("turbo:before-fetch-request", event => {
          if (event.detail.url.href === target) window.__draftDestinationRequested = true
        })
        document.addEventListener("turbo:fetch-request-error", event => {
          if (event.detail.request.url.href !== target) return
          window.__draftDestinationTransportError = true
        })
      JS
      browser = page.driver.browser
      browser.execute_cdp("Network.enable")
      browser.execute_cdp("Network.setBlockedURLs", urls: [target])
      begin
        find("#sd-confirm-dialog [data-confirm-accept]").click
        assert_selector ".sd-room-switcher__notice:not([hidden])", wait: 15
        assert_equal true, page.evaluate_script("window.__draftDestinationRequested")
        assert_equal true, page.evaluate_script("window.__draftDestinationTransportError")
        assert_current_path room_path(room), ignore_query: true
        assert_selector "#single_room:not([inert])"
        assert_field "chat-text", with: source_text
        assert_equal 2, composer_draft_keys.length
      ensure
        browser.execute_cdp("Network.setBlockedURLs", urls: [])
        browser.execute_cdp("Network.disable")
      end
      # Retry the actual switcher after transport returns, not a direct visit.
      # The first failed confirmation must not discard; the next authorized
      # successful confirmation must discard only the source draft.
      find(".sd-room-switcher__trigger").click
      find("a[data-room-switcher-row='#{other.id}']").click
      assert_selector "#sd-confirm-dialog[open]"
      find("#sd-confirm-dialog [data-confirm-accept]").click
      assert_current_path room_path(other), ignore_query: true, wait: 15
      assert_field "chat-text", with: other_text
      assert_equal 1, composer_draft_keys.length
      visit room_path(room)
      assert_field "chat-text", with: ""
    end
  end

  test "stale room document revalidates automatically after another tab changes actor" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    original = "Eric, distinguish the zero-quantity staging HTTP 422 from quantity=2. Friday and the proposed budget remain unapproved."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      assert_equal 1, composer_draft_keys.length
      first_window = current_window
      other_window = open_new_window
      begin
        within_window other_window do
          visit root_path(ui_locale: :en)
          assert_selector "body[data-composer-draft-actor='#{jack.id}']"
          switch_account_without_browser_reset(eric)
          assert_selector "body[data-composer-draft-actor='#{eric.id}']"
        end
        within_window first_window do
          # No manual visit/reload or synthetic pageshow before this assertion.
          # The background broadcast OR actual return-to-tab focus must cause
          # authoritative revalidation. Anonymous and new-actor reloads are safe.
          assert_no_selector "body[data-composer-draft-actor='#{jack.id}']", wait: 15
          assert_no_field "chat-text", with: original, visible: :all
          assert_empty composer_draft_keys
          visit room_path(room, ui_locale: :en)
          assert_selector "body[data-composer-draft-actor='#{eric.id}']"
          assert_field "chat-text", with: ""
        end
      ensure
        other_window.close unless other_window.closed?
      end
    end
  end

  test "real offline composer probe retains authorized text and reconnect revalidates without a visit" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    original = "Eric, the staging zero-quantity HTTP 422 is reproducible. Please verify quantity=2 separately; the delivery date and price remain unapproved."
    edited = "Eric, while the network is unavailable, record the missing-field case separately from zero quantity. Do not send or estimate until the connection and evidence are restored."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      old_key = composer_draft_keys.fetch(0)
      observe_composer_network
      browser = page.driver.browser
      browser.execute_cdp("Network.enable")
      begin
        emulate_composer_network(browser, offline: true)
        assert_selector "html[data-draft-network='offline']", visible: :all, wait: 15
        # Exercise the real focus handler deterministically while offline.
        page.execute_script("window.dispatchEvent(new Event('focus'))")
        assert_selector "html[data-draft-probe='transport-error']", visible: :all, wait: 15
        assert_field "chat-text", with: original
        fill_in "chat-text", with: edited
        assert_equal [old_key], composer_draft_keys
        assert_field "chat-text", with: edited
        emulate_composer_network(browser, offline: false)
        # The real online event must initiate a new successful probe without
        # manual reload/navigation or a second synthetic focus event.
        assert_selector "html[data-draft-network='online'][data-draft-probe='200']", visible: :all, wait: 15
        assert_selector "body[data-composer-draft-actor='#{jack.id}']"
        assert_current_path room_path(room), ignore_query: true
        assert_field "chat-text", with: edited
        assert_equal [old_key], composer_draft_keys
      ensure
        emulate_composer_network(browser, offline: false)
        browser.execute_cdp("Network.disable")
      end
      visit room_path(room)
      assert_field "chat-text", with: edited
    end
  end

  test "reconnect rejects a membership replaced while the composer is offline" do
    jack = users(:one)
    room = Room.create!(name: "Staging validation offline membership")
    membership = room.joinables.create!(user: jack)
    original = "The staging HTTP 422 evidence belongs to the current membership only. Production, delivery date and price remain unapproved."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      old_key = composer_draft_keys.fetch(0)
      observe_composer_network
      browser = page.driver.browser
      browser.execute_cdp("Network.enable")
      begin
        emulate_composer_network(browser, offline: true)
        assert_selector "html[data-draft-network='offline']", visible: :all, wait: 15
        page.execute_script("window.dispatchEvent(new Event('focus'))")
        assert_selector "html[data-draft-probe='transport-error']", visible: :all, wait: 15
        membership.destroy!
        room.joinables.create!(user: jack)
        # Unknown network state cannot establish a denial or destroy a draft.
        assert_field "chat-text", with: original
        assert_equal [old_key], composer_draft_keys
        emulate_composer_network(browser, offline: false)
        # A real online event, no manual visit, must reenter the room with
        # its new server-authorized membership and no previous draft.
        assert_no_selector "html[data-draft-network]", visible: :all, wait: 15
        assert_selector "body[data-composer-draft-actor='#{jack.id}']"
        assert_current_path room_path(room), ignore_query: true
        assert_field "chat-text", with: ""
        assert_not_includes composer_draft_keys, old_key
        assert_empty composer_draft_keys
      ensure
        emulate_composer_network(browser, offline: false)
        browser.execute_cdp("Network.disable")
      end
    end
  end

  test "real browser Back reenters the authorized room and records actual BFCache admission" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    original = "Eric, verify the staging HTTP 422 independently of quantity=2. The production result and proposed price remain unapproved."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      old_key = composer_draft_keys.fetch(0)
      page.execute_script(<<~JS)
        sessionStorage.removeItem("test:composer-bfcache-admitted")
        document.documentElement.dataset.draftBeforeBrowserBack = "true"
        window.addEventListener("pageshow", event => {
          if (event.persisted) sessionStorage.setItem("test:composer-bfcache-admitted", "yes")
        })
      JS
      # Full Selenium navigation and actual browser Back, not Turbo.visit or
      # a synthetic PageTransitionEvent. Chrome may legitimately refuse BFCache.
      visit root_path(ui_locale: :en)
      assert_current_path root_path, ignore_query: true
      page.driver.browser.navigate.back
      assert_current_path room_path(room), ignore_query: true, wait: 15
      assert_no_selector "html[data-draft-before-browser-back]", visible: :all, wait: 15
      assert_selector "body[data-composer-draft-actor='#{jack.id}']"
      assert_field "chat-text", with: original
      assert_equal [old_key], composer_draft_keys
      admitted = page.evaluate_script("sessionStorage.getItem('test:composer-bfcache-admitted')") == "yes"
      puts "COMPOSER_REAL_BROWSER_BACK: #{admitted ? 'BFCACHE_ADMITTED_AND_REENTERED' : 'BFCACHE_NOT_OBSERVED'}"
      page.execute_script("sessionStorage.removeItem('test:composer-bfcache-admitted')")
    end
  end

  test "persisted pageshow reloads an unchanged authorized document and preserves human text" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    original = "Eric, verify staging HTTP 422 before estimating; production and the proposed price remain unapproved."
    login_user(jack)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      visit room_path(room, ui_locale: :en)
      fill_in "chat-text", with: original
      page.execute_script("document.documentElement.dataset.draftBeforePageshow = 'true'")
      page.execute_script("window.dispatchEvent(new PageTransitionEvent('pageshow', {persisted: true}))")
      assert_no_selector "html[data-draft-before-pageshow='true']", visible: :all, wait: 15
      assert_selector "body[data-composer-draft-actor='#{jack.id}']"
      assert_field "chat-text", with: original
      assert_equal 1, composer_draft_keys.length
    end
  end

  test "offline AI panel never sends, renders input inertly, and preserves draft reply and file" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    parent = room.messages.create!(user: eric, body: "A message to reply to")
    login_user(jack)
    visit room_path(room)
    within "#message_#{parent.id}" do
      click_button "Message actions"
      click_button "Reply"
    end
    original = "Review my <img src=x onerror=alert(1)> draft"
    fill_in "chat-text", with: original
    fixture = Rails.root.join("test/fixtures/files/upload_note.txt")
    attach_file "message_attachments", fixture, make_visible: true
    assert_selector ".composer-preview", text: "upload_note.txt"
    original_reply = find('input[name="message[reply_to_id]"]', visible: :all).value
    assert_equal parent.id.to_s, original_reply
    count = room.messages.count

    open_message_settings_from_launcher
    assert_selector "#ai-draft-panel:not([hidden])", wait: 10
    assert_field "Editable working copy", with: original
    assert_no_selector "#ai-draft-panel img"
    assert_equal false, page.evaluate_script("!!window.__xss")
    expand_ai_style(:draft)
    assert_selector ".sd-ai-draft-presets button", count: 5
    click_button "Friendly"
    assert_selector ".sd-ai-draft-presets button[data-preset-id='friendly'][aria-pressed='true']"
    assert_field "Editable working copy", with: original
    click_button "Reload from message"
    assert_field "Editable working copy", with: original
    assert_field "chat-text", with: original
    assert_equal original_reply, find('input[name="message[reply_to_id]"]', visible: :all).value
    assert_selector ".composer-preview", text: "upload_note.txt"
    assert_equal "upload_note.txt", page.evaluate_script("document.querySelector('#message_attachments').files[0].name")
    assert_equal count, room.messages.count

    click_button "Close draft review"
    assert_selector "#ai-draft-panel[hidden]", visible: :all
    assert_field "chat-text", with: original
    assert_equal original_reply, find('input[name="message[reply_to_id]"]', visible: :all).value
    assert_selector ".composer-preview", text: "upload_note.txt"
    assert_equal "ai-draft-toggle", page.evaluate_script("document.activeElement.id")
    assert_equal count, room.messages.count
  end

  test "empty and oversized drafts fail closed; editing invalidates preview and Escape restores focus" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    login_user(jack)
    visit room_path(room)
    count = room.messages.count

    open_message_settings_from_launcher
    assert_selector "#ai-draft-panel .sd-ai-policy-card--work li", text: /Edits your unsent draft/, visible: :all
    assert_selector "#ai-draft-panel .sd-ai-draft-feedback:empty", visible: :all
    assert_selector "#ai-draft-panel .sd-ai-draft-result[hidden]", visible: :all
    page.execute_script("document.querySelector('#chat-text').value = 'My local safe text'; document.querySelector('#chat-text').dispatchEvent(new Event('input', { bubbles: true }))")
    click_button "Reload from message"
    assert_field "Editable working copy", with: "My local safe text"
    page.execute_script("document.querySelector('#chat-text').value = 'Updated unsent text'; document.querySelector('#chat-text').dispatchEvent(new Event('input', { bubbles: true }))")
    assert_field "Editable working copy", with: "Updated unsent text"
    click_button "Reload from message"
    assert_field "Editable working copy", with: "Updated unsent text"

    page.execute_script("document.querySelector('#chat-text').value = 'x'.repeat(5001); document.querySelector('#chat-text').dispatchEvent(new Event('input', { bubbles: true }))")
    click_button "Reload from message"
    assert_selector "#ai-draft-panel", text: /up to 5,000 characters/
    assert_selector "#ai-draft-panel .sd-ai-draft-result[hidden]", visible: :all
    find("#ai-draft-panel button[aria-label='Reload from message']").send_keys(:escape)
    assert_selector "#ai-draft-panel[hidden]", visible: :all
    assert_field "chat-text", with: "x" * 5_001
    assert_equal "ai-draft-toggle", page.evaluate_script("document.activeElement.id")
    assert_equal count, room.messages.count
  end


  test "working copy applies and undoes without sending or changing reply and attachments" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    message = room.messages.create!(user: eric, body: "Please respond")
    login_user(jack)
    visit room_path(room)
    within "#message_#{message.id}" do
      click_button "Message actions"
      click_button "Reply"
    end
    fill_in "chat-text", with: "How you deals"
    fixture = Rails.root.join("test/fixtures/files/upload_note.txt")
    attach_file "message_attachments", fixture, make_visible: true
    count = room.messages.count

    open_message_settings_from_launcher
    assert_field "Editable working copy", with: "How you deals"
    fill_in "Editable working copy", with: "How are you doing?"
    assert_button "Apply to message", disabled: false
    assert_field "chat-text", with: "How you deals"
    click_button "Apply to message"
    assert_field "chat-text", with: "How are you doing?"
    assert_selector ".composer-preview", text: "upload_note.txt"
    assert_equal message.id.to_s, find('input[name="message[reply_to_id]"]', visible: :all).value
    assert_equal count, room.messages.count

    click_button "Undo applied edit"
    assert_field "chat-text", with: "How you deals"
    assert_equal count, room.messages.count
    fill_in "Editable working copy", with: "How are things going?"
    click_button "Apply to message"
    # A native modal deliberately prevents typing into the composer behind it.
    # Model an out-of-band edit to verify that newer content invalidates Undo.
    page.execute_script(<<~JS)
      const composer = document.querySelector('#chat-text')
      composer.value = 'Human typing wins'
      composer.dispatchEvent(new Event('input', { bubbles: true }))
    JS
    assert_selector "#ai-draft-panel button.sd-ai-draft-undo[hidden]", visible: :all
    assert_field "chat-text", with: "Human typing wins"
    assert_equal count, room.messages.count
  end

  test "composer quick Undo restores draft reply and attachment without display mode" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    message = room.messages.create!(user: eric, body: "Please respond")
    login_user(jack)
    visit room_path(room)
    within "#message_#{message.id}" do
      click_button "Message actions"
      click_button "Reply"
    end
    fill_in "chat-text", with: "How you deals"
    attach_file "message_attachments", Rails.root.join("test/fixtures/files/upload_note.txt"), make_visible: true
    count = room.messages.count
    reservations = AiUsageReservation.count
    assert_no_selector "body[data-chat-ui-mode]", visible: :all
    open_message_settings_from_launcher
    fill_in "Editable working copy", with: "How are you doing?"
    click_button "Apply to message"
    click_button "Close draft review"
    assert_selector "button[data-ai-draft-target='quickUndo']", visible: true
    find("button[data-ai-draft-target='quickUndo']").click
    assert_field "chat-text", with: "How you deals"
    assert_selector ".composer-preview", text: "upload_note.txt"
    assert_equal message.id.to_s, find('input[name="message[reply_to_id]"]', visible: :all).value
    assert_no_selector "button[data-ai-draft-target='quickUndo']", visible: true
    assert_equal count, room.messages.count
    assert_equal reservations, AiUsageReservation.count
  end

  test "a stale working copy cannot overwrite a newer message draft" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    login_user(jack)
    visit room_path(room)
    fill_in "chat-text", with: "First wording"
    open_message_settings_from_launcher
    fill_in "Editable working copy", with: "Proposed replacement"
    page.execute_script("document.querySelector('#chat-text').value = 'Newer human wording'; document.querySelector('#chat-text').dispatchEvent(new Event('input', { bubbles: true }))")
    assert_button "Apply to message", disabled: true
    assert_selector "#ai-draft-panel", text: /Reload the copy before applying/
    assert_field "chat-text", with: "Newer human wording"
    click_button "Reload from message"
    assert_field "Editable working copy", with: "Newer human wording"
    assert_button "Apply to message", disabled: true
  end


  test "per-room writing preferences persist in this browser and never activate unavailable AI" do
    jack, eric = users(:one), users(:two)
    first = dm_for(jack, eric)
    second = Room.create!(name: "Separate settings room", kind: "private_group",
      is_private: true, owner: jack)
    second.participants.create!(user: jack, group_role: "owner")
    login_user(jack)
    visit room_path(first)
    assert_selector ".sd-g1-workspace-launch", visible: true
    assert_no_selector ".message-composer > .sd-composer-inspectors--unified", visible: true

    # Canonical inspectors do not depend on a legacy display preference.
    open_message_settings_from_launcher
    click_button "Room settings"
    assert_no_selector "#ai-room-settings .sd-room-settings-fold--display", visible: :all
    click_button "Close writing settings"

    open_message_settings_from_launcher
    assert_selector "#ai-draft-panel[open]", wait: 10
    assert_selector ".sd-composer-inspector--message [data-ai-draft-target='aiIndicator']",
      text: "AI OFF", visible: :all
    click_button "Close draft review"
    assert_no_selector ".sd-composer-inspector--message[open]"
    assert_selector ".sd-composer-inspector--room [data-ai-draft-target='autoIndicator']", text: "AUTO OFF", visible: :all
    assert_selector ".sd-composer-inspector--message [data-ai-draft-target='spellIndicatorLabel']", text: "SPELL ON", visible: :all
    assert_selector ".sd-composer-inspector--room .sd-ai-room-preset", visible: :all, text: "Polish / Clarity"
    assert_equal "true", find("#chat-text")[:spellcheck]

    assert_no_selector "#ai-room-settings-toggle", visible: :all
    open_message_settings_from_launcher
    click_button "Room settings"
    assert_selector "#ai-room-settings:not([hidden])"
    assert_no_selector "#ai-room-settings .sd-ai-room-context", visible: :all
    assert_selector "#ai-room-settings .sd-ai-room-group", count: 1
    assert_selector "#ai-room-settings button[aria-label='Auto correction unavailable'][role='switch'][aria-checked='false']"
    find("button.sd-ai-room-switch--locked[aria-checked='false']").click
    assert_selector "#ai-room-settings", text: /Automatic correction is off/
    assert_selector ".sd-composer-inspector--room [data-ai-draft-target='autoIndicator']", text: "AUTO OFF", visible: :all

    open_personal_writing_from_room
    within("#ai-draft-panel .sd-ai-draft-presets") { click_button "Friendly" }
    click_button "Room settings"
    within "#ai-room-settings" do
      find("button[data-ai-draft-target='spellToggle'][role='switch']").click
    end
    assert_selector ".sd-composer-inspector--room .sd-ai-room-preset", visible: :all, text: "Friendly"
    assert_selector ".sd-composer-inspector--message [data-ai-draft-target='spellIndicatorLabel']", text: "SPELL OFF", visible: :all
    assert_equal "false", find("#chat-text")[:spellcheck]
    saved = page.evaluate_script(
      "JSON.parse(localStorage.getItem('turbo-chat:writing:v1:user:#{jack.id}:room:#{first.id}'))"
    )
    assert_equal({ "preset" => "friendly", "spellcheck" => false,
      "profile" => nil, "language" => "auto", "tone" => "neutral" }, saved)
    within "#ai-room-settings" do
      find("button[data-ai-draft-target='spellToggle']").send_keys(:escape)
    end
    assert_selector "#ai-room-settings[hidden]", visible: :all
    assert_equal "ai-draft-toggle", page.evaluate_script("document.activeElement.id")

    visit room_path(first)
    assert_selector ".sd-composer-inspector--room .sd-ai-room-preset", visible: :all, text: "Friendly"
    assert_selector ".sd-composer-inspector--message [data-ai-draft-target='spellIndicatorLabel']", text: "SPELL OFF", visible: :all
    assert_selector ".sd-composer-inspector--room [data-ai-draft-target='autoIndicator']", text: "AUTO OFF", visible: :all
    assert_equal "false", find("#chat-text")[:spellcheck]
    fill_in "chat-text", with: "Unsent local text"
    open_message_settings_from_launcher
    expand_ai_style(:draft)
    assert_selector "#ai-draft-panel button[data-preset-id='friendly'][aria-pressed='true']"
    assert_equal "false", find("#ai-draft-edit")[:spellcheck]

    visit room_path(second)
    assert_selector ".sd-composer-inspector--room .sd-ai-room-preset", visible: :all, text: "Polish / Clarity"
    assert_selector ".sd-composer-inspector--message [data-ai-draft-target='spellIndicatorLabel']", text: "SPELL ON", visible: :all
    assert_selector ".sd-composer-inspector--room [data-ai-draft-target='autoIndicator']", text: "AUTO OFF", visible: :all
    assert_equal "true", find("#chat-text")[:spellcheck]
    assert_nil page.evaluate_script(
      "localStorage.getItem('turbo-chat:writing:v1:user:#{jack.id}:room:#{second.id}')"
    )
    visit room_path(first)
    assert_selector ".sd-composer-inspector--room .sd-ai-room-preset", visible: :all, text: "Friendly"
    assert_selector ".sd-composer-inspector--message [data-ai-draft-target='spellIndicatorLabel']", text: "SPELL OFF", visible: :all
  end


  test "optional writing profile changes a real writing preset without a paid call or sending" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    login_user(jack)
    visit room_path(room)
    fill_in "chat-text", with: "Unsent message stays unchanged"
    before = room.messages.count
    open_message_settings_from_launcher
    expand_writing_profiles
    assert_selector ".sd-ai-experience-profiles__choice", count: 5
    within("#ai-draft-panel .sd-ai-experience-profiles") do
      click_button "Business"
    end
    assert_equal "Professional Client Reply", page.evaluate_script(<<~JS)
      document.querySelector(".sd-ai-room-preset").textContent.trim()
    JS
    assert_selector ".sd-ai-experience-profiles__choice[data-profile-id='business'][aria-pressed='true']"
    assert_equal "Unsent message stays unchanged", find("#chat-text").value
    assert_equal before, room.messages.count
    saved = page.evaluate_script(
      "JSON.parse(localStorage.getItem('turbo-chat:writing:v1:user:#{jack.id}:room:#{room.id}'))"
    )
    assert_equal "business", saved.fetch("profile")
    assert_equal "professional_client_reply", saved.fetch("preset")
    click_button "Close draft review"
    visit room_path(room)
    open_message_settings_from_launcher
    expand_writing_profiles
    assert_selector ".sd-ai-experience-profiles__choice[data-profile-id='business'][aria-pressed='true']"
    expand_ai_style(:draft)
    within("#ai-draft-panel") { click_button "Friendly" }
    assert_selector ".sd-ai-experience-profiles__choice[data-profile-id='custom'][aria-pressed='true']"
    assert_selector "#ai-draft-panel [data-ai-draft-target='profileCurrent']", text: "Custom"
    assert_selector ".sd-ai-experience-profiles__status", text: "Room style profile: Custom", visible: :all
    assert_equal before, room.messages.count
  end

  test "one AI icon switches editor and settings without discarding un-applied edits" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    login_user(jack)
    visit room_path(room)
    fill_in "chat-text", with: "An unprocessed unsent text"
    count = room.messages.count

    assert_selector "#ai-draft-toggle", count: 1
    assert_no_selector "#ai-room-settings-toggle", visible: :all
    open_message_settings_from_launcher
    assert_selector "#ai-draft-panel:not([hidden])"
    assert_selector "#ai-room-settings[hidden]", visible: :all
    fill_in "Editable working copy", with: "My revised but unsent text"

    within "#ai-draft-panel" do
      click_button "Room settings"
    end
    assert_selector "#ai-room-settings:not([hidden])"
    assert_selector "#ai-draft-panel[hidden]", visible: :all
    assert_no_selector "#ai-room-settings .sd-ai-room-context", visible: :all
    open_personal_writing_from_room
    within("#ai-draft-panel .sd-ai-draft-presets") { click_button "Friendly" }
    assert_selector "#ai-draft-panel:not([hidden])"
    assert_field "Editable working copy", with: "My revised but unsent text"
    assert_field "chat-text", with: "An unprocessed unsent text"
    click_button "Apply to message"
    assert_field "chat-text", with: "My revised but unsent text"
    assert_equal count, room.messages.count
    click_button "Undo applied edit"
    assert_field "chat-text", with: "An unprocessed unsent text"
    assert_equal count, room.messages.count
    click_button "Close draft review"
    assert_selector "#ai-room-settings[hidden]", visible: :all
    assert_selector "#ai-draft-panel[hidden]", visible: :all
    assert_equal "ai-draft-toggle", page.evaluate_script("document.activeElement.id")
  end

  test "room preferences never write or auto-process messages and preserve attachments" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    login_user(jack)
    visit room_path(room)
    open_message_settings_from_launcher
    click_button "Room settings"
    assert_no_selector "#ai-room-settings .sd-room-settings-fold--display", visible: :all
    click_button "Close writing settings"
    # The close action must complete synchronously, including focus restoration.
    # No waiting for a CSS transition: typing immediately is a real user flow.
    assert_equal false, page.evaluate_script('document.querySelector("#ai-room-settings").open')
    assert_equal false, page.evaluate_script('document.querySelector("#ai-room-settings").hasAttribute("data-closing")')
    fill_in "chat-text", with: "This is my private unsent draft"
    assert_field "chat-text", with: "This is my private unsent draft"
    attach_file "message_attachments", Rails.root.join("test/fixtures/files/upload_note.txt"), make_visible: true
    original_count = room.messages.count

    assert_no_selector "#ai-room-settings-toggle", visible: :all
    open_message_settings_from_launcher
    click_button "Room settings"
    within "#ai-room-settings" do
      find("button.sd-ai-room-switch--locked[aria-checked='false']").click
    end
    open_personal_writing_from_room
    within("#ai-draft-panel .sd-ai-draft-presets") { click_button "Concise" }
    # The modal owns the top layer; inspect the underlying status without
    # sending a pointer click through the open settings dialog.
    assert_selector ".sd-composer-inspector--message [data-ai-draft-target='aiIndicator']",
      text: "AI OFF", visible: :all
    assert_selector ".sd-composer-inspector--room [data-ai-draft-target='autoIndicator']", text: "AUTO OFF", visible: :all
    assert_field "chat-text", with: "This is my private unsent draft"
    assert_selector ".composer-preview", text: "upload_note.txt"
    assert_equal original_count, room.messages.count
    stored = page.evaluate_script(
      "localStorage.getItem('turbo-chat:writing:v1:user:#{jack.id}:room:#{room.id}')"
    )
    assert_not_includes stored, "private unsent draft"
    assert_not_includes stored, "attachment"
  end

  test "a successful explicit Send closes stale AI preview but follows normal message path" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    login_user(jack)
    visit room_path(room)
    fill_in "chat-text", with: "Only the ordinary Send action persists this"
    open_message_settings_from_launcher
    assert_field "Editable working copy", with: "Only the ordinary Send action persists this"
    click_button "Close draft review"
    assert_difference("Message.count", 1) do
      click_button "Send"
      assert_selector "#messages-container", text: "Only the ordinary Send action persists this", wait: 15
    end
    assert_selector "#ai-draft-panel[hidden]", visible: :all
    assert_field "chat-text", with: ""
  end
  test "writing panels stay bounded on desktop and inside the narrow mobile viewport" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    page.current_window.resize_to(1440, 900)
    login_user(jack)
    visit room_path(room)
    fill_in "chat-text", with: "A draft that must remain unchanged"
    before = room.messages.count

    open_message_settings_from_launcher
    assert_selector "#ai-draft-panel:not([hidden])"
    assert_equal "dialog", find("#ai-draft-panel").tag_name
    assert_equal true, page.evaluate_script("document.querySelector('#ai-draft-panel').open")
    assert_selector ".sd-ai-sheet-backdrop[hidden]", visible: :all
    assert_equal false, page.evaluate_script("document.querySelector('#ai-draft-panel').matches(':modal')")
    editor_width = page.evaluate_script(
      "document.querySelector('#ai-draft-panel').getBoundingClientRect().width"
    )
    room_width = page.evaluate_script("document.querySelector('#room_container').getBoundingClientRect().width")
    assert_operator editor_width, :<=, room_width
    assert_operator editor_width, :>=, room_width - 56
    editor_height = page.evaluate_script("document.querySelector('#ai-draft-panel').getBoundingClientRect().height")
    assert_operator editor_height, :<, 650
    assert_equal "1px", page.evaluate_script(
      "getComputedStyle(document.querySelector('#ai-draft-panel')).borderTopWidth")

    within "#ai-draft-panel" do
      click_button "Room settings"
    end
    assert_selector "#ai-room-settings:not([hidden])"
    assert_equal "dialog", find("#ai-room-settings").tag_name
    assert_equal true, page.evaluate_script("document.querySelector('#ai-room-settings').open")
    assert_equal false, page.evaluate_script("document.querySelector('#ai-draft-panel').open")
    desktop_metrics = page.evaluate_script(<<~JS)
      (() => {
        const rect = document.querySelector('#ai-room-settings').getBoundingClientRect()
        const hint = document.querySelector('.sd-ai-room-option--auto p')
        return {
          width: rect.width,
          left: rect.left,
          right: rect.right,
          viewport: window.innerWidth,
          hintSize: parseFloat(getComputedStyle(hint).fontSize)
        }
      })()
    JS
    assert_operator desktop_metrics["width"], :<=, room_width
    assert_operator desktop_metrics["width"], :>=, room_width - 56
    assert_equal "1px", page.evaluate_script(
      "getComputedStyle(document.querySelector('#ai-room-settings')).borderTopWidth")
    assert_operator desktop_metrics["left"], :>=, 0
    assert_operator desktop_metrics["right"], :<=, desktop_metrics["viewport"] + 1
    assert_operator desktop_metrics["hintSize"], :>=, 11

    page.current_window.resize_to(390, 844)
    mobile_metrics = page.evaluate_script(<<~JS)
      (() => {
        const rect = document.querySelector('#ai-room-settings').getBoundingClientRect()
        return { width: rect.width, left: rect.left, right: rect.right, viewport: window.innerWidth, scrollHeight: document.querySelector("#ai-room-settings").scrollHeight, clientHeight: document.querySelector("#ai-room-settings").clientHeight }
      })()
    JS
    assert_operator mobile_metrics["width"], :>=, 350
    assert_operator mobile_metrics["left"], :>=, -1
    assert_operator mobile_metrics["right"], :<=, mobile_metrics["viewport"] + 1
    assert_no_selector "#ai-room-settings .sd-ai-room-context", visible: :all
    # A viewport sheet intentionally contains its own single scroll when larger
    # icon targets and writing options exceed a short mobile viewport.
    assert_operator mobile_metrics["clientHeight"], :<=, 824
    assert_equal "auto", page.evaluate_script(
      "getComputedStyle(document.querySelector('#ai-room-settings')).overflowY")
    assert_equal "false", page.evaluate_script(
      "document.body.classList.contains('sd-ai-sheet-open').toString()")
    assert_no_selector "#ai-room-settings .sd-ai-room-group--style", visible: :all
    assert_no_selector "#ai-room-settings [data-ai-draft-target='preset']", visible: :all
    assert_no_selector "#ai-room-settings", text: "Only style/spelling settings stay here."

    within "#ai-room-settings" do
      find(".sd-workspace-tabs button[data-workspace-tab='message']").click
    end
    assert_selector "#ai-draft-panel:not([hidden])"
    mobile_editor = page.evaluate_script(<<~JS)
      (() => {
        const rect = document.querySelector('#ai-draft-panel').getBoundingClientRect()
        return { left: rect.left, right: rect.right, viewport: window.innerWidth, scrollHeight: document.querySelector("#ai-draft-panel").scrollHeight, clientHeight: document.querySelector("#ai-draft-panel").clientHeight }
      })()
    JS
    assert_operator mobile_editor["left"], :>=, -1
    assert_operator mobile_editor["right"], :<=, mobile_editor["viewport"] + 1
    assert_operator mobile_editor["clientHeight"], :<=, 824
    assert_equal "auto", page.evaluate_script(
      "getComputedStyle(document.querySelector('#ai-draft-panel')).overflowY")
    assert_no_selector "#ai-draft-panel .sd-ai-style-summary", visible: :all
    assert_selector "#ai-draft-panel .sd-ai-draft-presets > button", count: 5
    assert_field "chat-text", with: "A draft that must remain unchanged"
    assert_equal before, room.messages.count
  ensure
    # Selenium/Capybara may reuse Chrome across test scenarios. An intentionally
    # narrow viewport must not leak into unrelated desktop navigation tests.
    page.current_window.resize_to(1400, 1000)
  end

  test "local preview renders the editable Markdown draft without a provider or a Send" do
    jack, eric = users(:one), users(:two)
    room = dm_for(jack, eric)
    text = "# Review\n- Check **Rails** [M999999]\n<script>window.__unsafePreview = true</script>"
    login_user(jack)
    visit room_path(room)
    fill_in "chat-text", with: text
    before = room.messages.count
    open_message_settings_from_launcher
    click_button "Preview locally"
    assert_selector "#ai-draft-panel .sd-ai-deliverable-preview[open]"
    assert_selector "#ai-draft-panel .sd-ai-deliverable-preview h4", text: "Review"
    assert_selector "#ai-draft-panel .sd-ai-deliverable-preview li strong", text: "Rails"
    assert_selector "#ai-draft-panel .sd-ai-deliverable-preview", text: "<script>window.__unsafePreview = true</script>"
    assert_no_selector "#ai-draft-panel .sd-ai-deliverable-preview script, #ai-draft-panel .sd-ai-deliverable-preview a", visible: :all
    assert_nil page.evaluate_script("window.__unsafePreview")
    assert_field "chat-text", with: text
    assert_equal before, room.messages.count

    fill_in "Editable working copy", with: "# Revised\n- Inspect logs"
    assert_selector "#ai-draft-panel .sd-ai-deliverable-preview h4", text: "Revised"
    click_button "Apply to message"
    assert_field "chat-text", with: "# Revised\n- Inspect logs"
    assert_equal before, room.messages.count
  end

end
