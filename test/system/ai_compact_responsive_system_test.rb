require "application_system_test_case"
require "minitest/mock"

class AiCompactResponsiveSystemTest < ApplicationSystemTestCase
  def sign_in_jack
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    fill_in "Email", with: users(:one).email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
  end

  def room
    @room ||= Room.create_private_room([users(:one), users(:two)],
      "private_#{[users(:one).id, users(:two).id].sort.join('_')}")
  end

  test "mobile composer and editor grow to fit actual draft length without leaving the viewport" do
    page.current_window.resize_to(390, 844)
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in_jack
      visit room_path(room)
      assert_selector "textarea#chat-text"
      # Composer drafts are restored per browser: normalize its input to
      # empty before testing the auto-grow delta, not an inherited tall draft.
      fill_in "chat-text", with: ""
      page.execute_script(<<~JS)
        const field = document.querySelector('#chat-text')
        delete field.dataset.manualHeight
        field.dispatchEvent(new Event('input', {bubbles:true}))
      JS
      initial = page.evaluate_script("document.querySelector('#chat-text').getBoundingClientRect().height")
      fill_in "chat-text", with: "A longer test draft with several sections. " * 13
      grown = page.evaluate_script("document.querySelector('#chat-text').getBoundingClientRect().height")
      assert_operator grown, :>, initial
      assert_operator grown, :<=, 190

      find(".sd-g1-workspace-launch").click
      find("#sd-mobile-workspace .sd-workspace-tabs [data-workspace-tab='message']").click
      assert_selector "#ai-draft-panel:not([hidden])"
      expand_ai_style(:draft)
      assert_selector "#ai-draft-panel .sd-ai-draft-presets button", count: 5
      assert_selector "#ai-draft-panel .sd-ai-provider-details:not([open])", visible: :all
      assert_no_selector "#ai-draft-panel .sd-ai-manual-generate .sd-ai-consent-note"
      assert_selector "#ai-draft-panel .sd-ai-policy-card--cost li", text: /Each paid action is explicit/, visible: :all
      assert_no_selector "#ai-draft-panel .sd-ai-manual-consent input"

      metrics = page.evaluate_script(<<~JS)
        (() => {
          const panel = document.querySelector('#ai-draft-panel').getBoundingClientRect()
          const editor = document.querySelector('#ai-draft-edit').getBoundingClientRect()
          return { left: panel.left, right: panel.right, width: panel.width,
            height: panel.height, innerHeight: window.innerHeight,
            editorHeight: editor.height, windowWidth: window.innerWidth }
        })()
      JS
      assert_operator metrics.fetch("left"), :>=, -1
      assert_operator metrics.fetch("right"), :<=, metrics.fetch("windowWidth") + 1
      assert_operator metrics.fetch("height"), :<=, metrics.fetch("innerHeight") - 16
      # getBoundingClientRect may report fractional CSS pixels (236.000015).
      # Allow 0.01px numerical noise, not an extra layout pixel.
      assert_operator metrics.fetch("editorHeight"), :<=, 236.01
      assert_equal 0, room.messages.count
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "mobile task sheets reclaim long draft height and restore manual composer size without sending" do
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in_jack
      [ [360, 800, "light"], [400, 793, "dark"] ].each do |width, height, theme|
        page.current_window.resize_to(width, height)
        visit room_path(room)
        page.execute_script("document.documentElement.setAttribute('data-theme', arguments[0])", theme)
        draft = "Eric, verify that quantity 2 creates an order and missing, zero or negative quantities fail validation. " \
          "Separate confirmed QA findings from production assumptions. The proposed USD 1,200 budget and Friday report are not approved. " \
          "The catalogue remains outside phase one.\n\n" \
          "Please document reproduction steps, automated tests, remaining risks and estimated effort before implementation."
        fill_in "chat-text", with: draft
        page.execute_script(<<~JS)
          const field = document.querySelector("#chat-text")
          field.dataset.manualHeight = "true"
          field.style.height = "175px"
          field.setSelectionRange(6, 18)
        JS
        reservations = AiUsageReservation.count
        expanded = page.evaluate_script("document.querySelector('#chat-text').getBoundingClientRect().height")
        assert_operator expanded, :>=, 170

        find(".sd-g1-workspace-launch").click
        find("#sd-mobile-workspace .sd-workspace-tabs [data-workspace-tab='message']").click
        assert_selector "#ai-draft-panel[open]"
        assert_selector "#chat-text", wait: 10 do
          page.evaluate_script("document.querySelector('#chat-text').getBoundingClientRect().height") <= 45
        end
        assert_selector "#ai-draft-panel[open]", wait: 10 do
          page.evaluate_script(<<~JS)
            (() => {
              const panel = document.querySelector("#ai-draft-panel").getBoundingClientRect()
              const dock = document.querySelector(".composer-controls").getBoundingClientRect()
              return panel.height >= innerHeight * .58 &&
                panel.bottom <= dock.top + 2 && panel.left >= -1 && panel.right <= innerWidth + 1
            })()
          JS
        end
        assert_field "chat-text", with: draft
        assert_field "Editable working copy", with: draft
        assert_equal "175px", page.evaluate_script("document.querySelector('#chat-text').style.height")
        find("#ai-draft-panel [data-workspace-tab='room']").click
        assert_selector "#ai-room-settings[open]"
        assert_selector "#chat-text", wait: 10 do
          page.evaluate_script("document.querySelector('#chat-text').getBoundingClientRect().height") <= 45
        end
        find("#ai-room-settings [data-workspace-tab='message']").click
        assert_selector "#ai-draft-panel[open]"
        find("#ai-draft-panel .sd-ai-sheet-close").click
        assert_no_selector "#ai-draft-panel[open]"
        assert_selector "#chat-text", wait: 10 do
          page.evaluate_script("document.querySelector('#chat-text').getBoundingClientRect().height") >= expanded - 1
        end
        assert_field "chat-text", with: draft
        assert_equal "true", page.evaluate_script("document.querySelector('#chat-text').dataset.manualHeight")
        assert_equal 0, room.messages.count
        assert_equal reservations, AiUsageReservation.count
      end
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "narrow mobile composer has one six-sheet entry beside input and human Send" do
    page.current_window.resize_to(390, 844)
    sign_in_jack
    visit room_path(room)
    fill_in "chat-text", with: "Human draft remains private"
    assert_selector ".sd-g1-workspace-launch", visible: true
    assert_selector ".sd-g1-attachments-launch", visible: true
    assert_no_selector ".sd-mobile-composer-toolbar", visible: true
    assert_no_selector "#sd-mobile-workspace[open]"

    metrics = page.evaluate_script(<<~JS)
      (() => {
        const rect = selector => document.querySelector(selector).getBoundingClientRect()
        const input = rect(".composer-controls #chat-text")
        const send = rect(".composer-controls .composer-send")
        const ai = rect(".composer-controls .sd-adaptive-ai-action")
        const workspace = rect(".composer-controls .sd-g1-workspace-launch")
        const attachments = rect(".composer-controls .sd-g1-attachments-launch")
        const bubble = document.createElement("div")
        bubble.className = "sd-message-bubble"
        document.querySelector("#messages-container").appendChild(bubble)
        const bubbleFont = parseFloat(getComputedStyle(bubble).fontSize)
        bubble.remove()
        return {width:input.width,left:input.left,right:input.right,top:input.top,
          bottom:input.bottom,sendBottom:send.bottom,sendRight:send.right,
          aiBottom:ai.bottom,workspaceBottom:workspace.bottom,
          attachmentsBottom:attachments.bottom,viewport:innerWidth,
          documentWidth:document.documentElement.scrollWidth,bubbleFont}
      })()
    JS
    assert_operator metrics["width"], :>=, 170
    assert_operator metrics["left"], :>=, 0
    assert_operator metrics["right"], :<=, metrics["viewport"] + 1
    assert_in_delta metrics["bottom"], metrics["sendBottom"], 2
    assert_in_delta metrics["bottom"], metrics["aiBottom"], 8
    # B19 owner contract: Settings and Tools belong in a dedicated
    # full-width row ABOVE the human input, not beside it.
    assert_operator metrics["workspaceBottom"], :<, metrics["top"]
    assert_operator metrics["attachmentsBottom"], :<, metrics["top"]
    assert_in_delta metrics["workspaceBottom"], metrics["attachmentsBottom"], 2
    assert_operator metrics["sendRight"], :<=, metrics["viewport"] + 1
    assert_operator metrics["documentWidth"], :<=, metrics["viewport"] + 2

    find(".sd-g1-workspace-launch").click
    assert_selector "#sd-mobile-workspace[open][data-mode='status']"
    assert_selector "#sd-mobile-workspace .sd-composer-status-pill", count: 4
    assert_selector "#sd-mobile-workspace .sd-workspace-tabs [data-workspace-tab='plan']", visible: true
    appearance = page.evaluate_script(<<~JS)
      (() => {
        const sheet = document.querySelector("#sd-mobile-workspace")
        const pills = [...sheet.querySelectorAll(".sd-composer-status-pill")]
        const rectangles = pills.map(p => p.getBoundingClientRect())
        const rail = sheet.querySelector(".sd-composer-status-strip")
        const bounds = rail.getBoundingClientRect()
        const equalRow = rectangles.every(r => Math.abs(r.top - rectangles[0].top) < 2 &&
          Math.abs(r.width - rectangles[0].width) < 2 &&
          Math.abs(r.height - rectangles[0].height) < 2)
        const reachable = pills.every(p => {
          p.scrollIntoView({block:"nearest",inline:"nearest"})
          const r = p.getBoundingClientRect()
          return r.left >= bounds.left - 2 && r.right <= bounds.right + 2
        })
        rail.scrollLeft = 0
        return {aligned:equalRow, reachable,
          localScroll:["auto","scroll"].includes(getComputedStyle(rail).overflowX) &&
            document.documentElement.scrollWidth <= innerWidth + 1,
          minTap:rectangles.every(r => r.height >= 43.5 && r.width >= 43.5),
          radius:parseFloat(getComputedStyle(pills[0]).borderTopLeftRadius)}
      })()
    JS
    assert_equal true, appearance.fetch("aligned")
    assert_equal true, appearance.fetch("reachable")
    assert_equal true, appearance.fetch("localScroll")
    assert_equal true, appearance.fetch("minTap")
    assert_operator appearance.fetch("radius"), :>=, 9
    find("#sd-mobile-workspace .sd-mobile-workspace__close").click

    find(".sd-g1-attachments-launch").click
    assert_selector "#sd-mobile-attachments[open]"
    assert_selector "#sd-mobile-attachments .sd-mobile-attachment-grid > button", count: 3
    find("#sd-mobile-attachments .sd-mobile-workspace__close").click
    find(".sd-g1-workspace-launch").click
    assert_selector "#sd-mobile-workspace[open][data-mode='status']"
    find("#sd-mobile-workspace .sd-mobile-workspace__close").click
    assert_equal 14, metrics["bubbleFont"]
    assert_field "chat-text", with: "Human draft remains private"
    assert_equal 0, room.messages.count
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "mobile workspace tabs share canonical screens without sending a draft" do
    page.current_window.resize_to(390, 844)
    sign_in_jack
    visit room_path(room)
    fill_in "chat-text", with: "Do not send, G1 workspace QA"
    find(".sd-g1-workspace-launch").click
    assert_selector "#sd-mobile-workspace[open]", wait: 10
    find("#sd-mobile-workspace [data-workspace-tab='context']").click
    assert_selector "#sd-ai-context-studio[open]", wait: 10
    assert_no_selector "#sd-mobile-workspace[open]"
    # All contextual inputs preserve native functionality and accessible labels.
    context_geometry = page.evaluate_script(<<~JS)
      (() => {
        const find = selector => document.querySelector('#sd-ai-context-studio ' + selector)
        const start = find("[data-ai-context-studio-target='from']").getBoundingClientRect()
        const finish = find("[data-ai-context-studio-target='to']").getBoundingClientRect()
        const author = find(".sd-ai-context-studio__filter--author").getBoundingClientRect()
        const tabs = find(".sd-workspace-tabs > button[data-workspace-tab]")
        return {datesInline: Math.abs(start.top - finish.top) <= 2,
          authorBelowDates: author.top >= start.bottom - 2,
          linkDecoration: getComputedStyle(tabs).textDecorationLine}
      })()
    JS
    assert_equal true, context_geometry.fetch("datesInline")
    assert_equal true, context_geometry.fetch("authorBelowDates")
    assert_equal "none", context_geometry.fetch("linkDecoration")
    context_design = page.evaluate_script(<<~JS)
      (() => {
        const dialog = document.querySelector('#sd-ai-context-studio')
        const apply = dialog.querySelector('.sd-ai-context-studio__apply')
        const probe = document.createElement('span')
        probe.style.background = 'var(--sd-surface-3)'
        dialog.append(probe)
        const neutral = getComputedStyle(probe).backgroundColor
        probe.remove()
        const style = getComputedStyle(apply)
        return {muted:style.backgroundColor === neutral,
          outlined:parseFloat(style.borderTopWidth) >= 1,
          rounded:parseFloat(style.borderTopLeftRadius) >= 10,
          sheetExit:getComputedStyle(dialog).transitionProperty.includes('overlay')}
      })()
    JS
    assert_equal true, context_design.fetch("muted")
    assert_equal true, context_design.fetch("outlined")
    assert_equal true, context_design.fetch("rounded")
    assert_equal true, context_design.fetch("sheetExit")
    find("#sd-ai-context-studio [data-workspace-tab='message']").click
    assert_selector "#ai-draft-panel[open]", wait: 10
    assert_no_selector "#sd-ai-context-studio[open]"
    find("#ai-draft-panel [data-workspace-tab='room']").click
    assert_selector "#ai-room-settings[open][data-view='room']", wait: 10
    assert_no_selector "#ai-draft-panel[open]"
    find("#ai-room-settings [data-workspace-tab='instructions']").click
    assert_selector "#ai-room-settings[open][data-view='instructions']", wait: 10
    find("#ai-room-settings [data-workspace-tab='plan']").click
    assert_selector "#sd-ai-effective-plan:not([hidden])", wait: 10
    assert_no_selector "#ai-room-settings[open]"
    assert_field "chat-text", with: "Do not send, G1 workspace QA"
    assert_equal 0, room.messages.count
    assert_equal 0, AiUsageReservation.count
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "desktop Enter is deliberate Send while Shift Enter preserves newline with no premature send" do
    page.current_window.resize_to(1440, 900)
    sign_in_jack
    visit room_path(room)
    field = find("#chat-text")
    assert_equal "textarea", field.tag_name
    fill_in "chat-text", with: "First line"
    field.send_keys([:shift, :enter])
    assert_includes field.value, "\n"
    assert_equal 0, room.messages.count
    field.send_keys("Second line")
    assert_includes field.value, "Second line"
    field.send_keys(:enter)
    assert_selector "#messages-container", text: "First line", wait: 15
    assert_equal 1, room.messages.reload.count
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "wide sheet owns focus and Escape returns to composer without sending" do
    page.current_window.resize_to(1024, 768)
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in_jack
      visit room_path(room)
      fill_in "chat-text", with: "Synthetic unsent text"
      open_message_settings_from_launcher
      assert_selector "#ai-draft-panel[role='dialog'][aria-modal='false']:not([hidden])"
      assert_equal "dialog", find("#ai-draft-panel").tag_name
      assert_equal true, page.evaluate_script("document.querySelector('#ai-draft-panel').open")
      assert_selector ".sd-ai-sheet-backdrop[hidden]", visible: :all
      assert_equal false, page.evaluate_script("document.querySelector('#ai-draft-panel').matches(':modal')")
      metrics = page.evaluate_script(<<~JS)
        (() => {
          const sheet = document.querySelector('#ai-draft-panel').getBoundingClientRect()
          const room = document.querySelector('#room_container').getBoundingClientRect()
          return { left: sheet.left, right: sheet.right, roomLeft: room.left,
            roomRight: room.right, height: sheet.height, viewportHeight: innerHeight }
        })()
      JS
      assert_operator metrics["left"], :>=, metrics["roomLeft"]
      assert_operator metrics["right"], :<=, metrics["roomRight"]
      assert_operator metrics["height"], :<, metrics["viewportHeight"] * 0.85
      expand_ai_style(:draft)
      assert_selector "#ai-draft-panel .sd-ai-preset-glyph", count: 5
      find("#ai-draft-panel .sd-ai-draft-presets [data-preset-id='polish_clarity']").send_keys(:escape)
      assert_selector "#ai-draft-panel[hidden]", visible: :all
      assert_selector ".sd-ai-sheet-backdrop[hidden]", visible: :all
      assert_equal "ai-draft-toggle", page.evaluate_script("document.activeElement.id")
      assert_equal 0, room.messages.count
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end
  test "three setting explanations stay closed until arrow activation and details animate" do
    page.current_window.resize_to(1440, 900)
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      sign_in_jack
      visit room_path(room)
      open_message_settings_from_launcher
      find("#ai-draft-panel .sd-workspace-tabs [data-workspace-tab='room']").click
      assert_selector "#ai-room-settings .sd-ai-option-disclosure:not([open])", count: 3
      assert_no_selector "#ai-room-settings [data-ai-draft-target='preset']", visible: :all
      assert_no_selector "#ai-room-settings .sd-ai-room-option-description", visible: true
      assert_no_selector "#ai-room-settings .sd-ai-smart-consent-note", visible: true
      assert_no_selector "#ai-room-settings #ai-room-auto-explanation", visible: true
      assert_no_selector "#ai-room-settings .sd-ai-member-list", visible: true
      find("#ai-room-settings .sd-ai-members-permission > summary").click
      assert_selector "#ai-room-settings .sd-ai-member-list", visible: true

      # The members disclosure changes the geometry above Spell. As with
      # the Auto disclosure below, wait for the real unobscured hit area.
      spell = "#ai-room-settings .sd-ai-option-disclosure--spell > summary"
      find(spell).scroll_to(:center)
      assert_selector spell, wait: 5 do |node|
        page.evaluate_script(<<~JS)
          (() => {
            const summary = document.querySelector("#ai-room-settings .sd-ai-option-disclosure--spell > summary")
            const members = document.querySelector("#ai-room-settings .sd-ai-members-permission")
            const rect = summary.getBoundingClientRect()
            const hit = document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2)
            return members.open && !members.getAnimations({subtree:true}).some(a => a.playState === "running") &&
              !!hit && summary.contains(hit)
          })()
        JS
      end
      find(spell).click
      assert_selector "#ai-room-settings .sd-ai-option-disclosure--spell[open]"
      assert_selector "#ai-room-settings .sd-ai-room-option-description",
        text: /Built-in browser dictionary/
      motion = page.evaluate_script(<<~JS)
        (() => getComputedStyle(
          document.querySelector("#ai-room-settings .sd-ai-option-disclosure--spell"),
          "::details-content"
        ).transitionDuration)()
      JS
      assert_match(/0\.28s/, motion)
      find("#ai-room-settings .sd-ai-option-disclosure--spell > summary").click
      assert_selector "#ai-room-settings .sd-ai-option-disclosure--spell:not([open])"
      assert_no_selector "#ai-room-settings .sd-ai-room-option-description", visible: true

      find("#ai-room-settings .sd-ai-option-disclosure--smart > summary").click
      assert_selector "#ai-room-settings .sd-ai-smart-consent-note", visible: true
      find("#ai-room-settings .sd-ai-option-disclosure--smart > summary").click
      assert_selector "#ai-room-settings .sd-ai-option-disclosure--smart:not([open])"
      assert_no_selector "#ai-room-settings .sd-ai-smart-consent-note", visible: true

      # Native details-content close animates layout. Scroll the next real
      # target into the unobscured viewport, then verify its hit area is not
      # behind the sticky workspace header or a still-moving disclosure.
      auto = "#ai-room-settings .sd-ai-option-disclosure--auto > summary"
      find(auto).scroll_to(:center)
      assert_selector auto, wait: 5 do |node|
        page.evaluate_script(<<~JS)
          (() => {
            const summary = document.querySelector("#ai-room-settings .sd-ai-option-disclosure--auto > summary")
            const smart = document.querySelector("#ai-room-settings .sd-ai-option-disclosure--smart")
            const rect = summary.getBoundingClientRect()
            const hit = document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2)
            return !smart.open && !smart.getAnimations({subtree:true}).some(a => a.playState === "running") &&
              !!hit && summary.contains(hit)
          })()
        JS
      end
      # One genuine pointer activation; no JS toggle, retry or forced state.
      find(auto).click
      begin
        assert_selector "#ai-room-settings #ai-room-auto-explanation",
          text: /Automatic AI editing is not implemented/
      rescue Minitest::Assertion
        # Keep the original assertion; capture disclosure state for the
        # isolated c599fc81 failure instead of assuming a timing flake.
        diagnostic = page.evaluate_script(<<~JS)
          (() => {
            const detail = document.querySelector("#ai-room-settings .sd-ai-option-disclosure--auto")
            const explanation = document.querySelector("#ai-room-settings #ai-room-auto-explanation")
            const style = explanation && getComputedStyle(explanation)
            return { open: detail?.open, text: explanation?.textContent,
              visibleText: explanation?.innerText, hidden: explanation?.hidden,
              display: style?.display, visibility: style?.visibility,
              height: explanation?.getBoundingClientRect().height,
              activeTag: document.activeElement?.tagName }
          })()
        JS
        warn "AUTO_EXPLANATION_DIAGNOSTIC #{diagnostic.to_json}"
        raise
      end
      find("#ai-room-settings .sd-ai-option-disclosure--auto > summary").click
      assert_selector "#ai-room-settings .sd-ai-option-disclosure:not([open])", count: 3
      assert_equal 0, room.messages.count
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "AI sheets show localized titles and centered recipient context with corner close" do
    page.current_window.resize_to(1440, 900)
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in_jack
      visit room_path(room)
      open_message_settings_from_launcher
      assert_selector "#ai-draft-panel .sd-ai-workspace-topbar"
      assert_selector "#ai-draft-panel .sd-unified-sheet__heading", text: "Message settings", visible: true
      assert_operator page.evaluate_script(
        "document.querySelector('#ai-draft-panel .sd-unified-sheet__heading').getBoundingClientRect().width"), :>, 100
      assert_no_selector "#ai-draft-panel .sd-ai-draft-context", visible: :all
      geometry = page.evaluate_script(<<~JS)
        (() => {
          const dialog = document.querySelector("#ai-draft-panel").getBoundingClientRect()
          const close = document.querySelector("#ai-draft-panel .sd-ai-sheet-close").getBoundingClientRect()
          return { closeGap: dialog.right - close.right, closeTop: close.top - dialog.top }
        })()
      JS
      assert_operator geometry.fetch("closeGap"), :<, 56
      assert_operator geometry.fetch("closeTop"), :<, 76

      find("#ai-draft-panel .sd-workspace-tabs [data-workspace-tab='room']").click
      assert_selector "#ai-room-settings .sd-unified-sheet__heading", text: "Room settings", visible: true
      assert_operator page.evaluate_script(
        "document.querySelector('#ai-room-settings .sd-unified-sheet__heading').getBoundingClientRect().width"), :>, 100
      assert_no_selector "#ai-room-settings .sd-room-settings-snapshot__item", visible: true
      assert_selector "#ai-room-settings .sd-room-settings-snapshot__item", count: 3, visible: :all
      assert_no_selector "#ai-room-settings .sd-room-ai-instructions__summary", visible: true
      find("#ai-room-settings .sd-workspace-tabs [data-workspace-tab='instructions']").click
      assert_selector "#ai-room-settings[data-view='instructions'] .sd-room-ai-instructions__summary", visible: true
      find("#ai-room-settings .sd-workspace-tabs [data-workspace-tab='room']").click
      assert_selector "#ai-room-settings[data-view='room']", visible: true
      assert_no_selector "#ai-room-settings .sd-ai-conversation-goal", visible: :all
      assert_no_selector "#ai-room-settings .sd-ai-room-context", visible: :all
      assert_selector "#ai-room-settings .sd-ai-sheet-close"
      assert_equal 0, room.messages.count
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "compact actions, collapsed settings style and neutral composer focus" do
    page.current_window.resize_to(1440, 900)
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      sign_in_jack
      visit room_path(room)
      fill_in "chat-text", with: "Rails 422: inspect validation errors."
      focus_state = page.evaluate_script(<<~JS)
        (() => {
          const input = document.querySelector("#chat-text")
          input.focus()
          const css = getComputedStyle(input)
          return { outline: css.outlineStyle, shadow: css.boxShadow }
        })()
      JS
      assert_equal "none", focus_state.fetch("outline")
      assert_not_equal "none", focus_state.fetch("shadow")

      open_message_settings_from_launcher
      metrics = page.evaluate_script(<<~JS)
        (() => {
          const sheet = document.querySelector("#ai-draft-panel").getBoundingClientRect()
          const action = document.querySelector("#ai-draft-panel .sd-ai-manual-generate .sd-ai-generate-button").getBoundingClientRect()
          return { sheetWidth: sheet.width, actionWidth: action.width }
        })()
      JS
      assert_operator metrics.fetch("actionWidth"), :<, metrics.fetch("sheetWidth") / 2
      find("#ai-draft-panel .sd-workspace-tabs [data-workspace-tab='room']").click
      assert_no_selector "#ai-room-settings .sd-ai-room-group--style", visible: :all
      open_personal_writing_from_room
      assert_selector "#ai-draft-panel [data-preset-id='polish_clarity'][aria-pressed='true']"
      within "#ai-draft-panel .sd-ai-draft-presets" do
        click_button "Friendly"
      end
      assert_selector "#ai-draft-panel [data-preset-id='friendly'][aria-pressed='true']"
      assert_equal 0, room.messages.count
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "G1 B16 desktop Status navigates to Plan-shaped modeless Context without touching draft" do
    page.current_window.resize_to(1440, 900)
    sign_in_jack
    visit room_path(room)
    fill_in "chat-text", with: "QA — DO NOT SEND"

    # One real composer status strip temporarily moves into the six-tab shell.
    find(".sd-g1-workspace-launch").click
    assert_selector "#sd-mobile-workspace[open][data-mode='status']"
    assert_selector "#sd-mobile-workspace .sd-composer-status-pill", count: 4
    assert_selector "#sd-mobile-workspace .sd-workspace-tabs [data-workspace-tab='context']", visible: true

    find("#sd-mobile-workspace .sd-workspace-tabs [data-workspace-tab='context']").click
    assert_selector "#sd-ai-context-studio[open]", wait: 10
    assert_no_selector "#sd-mobile-workspace[open]"
    dimensions = page.evaluate_script(<<~JS)
      (() => {
        const sheet = document.querySelector('#sd-ai-context-studio')
        const room = document.querySelector('#room_container').getBoundingClientRect()
        const bounds = sheet.getBoundingClientRect()
        return {
          modal: sheet.matches(':modal'),
          left: bounds.left, right: bounds.right,
          roomLeft: room.left, roomRight: room.right,
          height: bounds.height, viewportHeight: window.innerHeight,
          backdrop: getComputedStyle(sheet,'::backdrop').display
        }
      })()
    JS
    assert_equal false, dimensions.fetch("modal")
    assert_equal "none", dimensions.fetch("backdrop")
    # B17 owner wants a taller, uniformly anchored bottom workspace rather
    # than B16's former 42dvh / 420px cap. Keep a meaningful viewport bound.
    assert_operator dimensions.fetch("height"), :>=, dimensions.fetch("viewportHeight") * 0.53
    assert_operator dimensions.fetch("height"), :<=, dimensions.fetch("viewportHeight") * 0.78 + 2
    assert_operator dimensions.fetch("left"), :>=, dimensions.fetch("roomLeft") - 2
    assert_operator dimensions.fetch("right"), :<=, dimensions.fetch("roomRight") + 2

    find("#sd-ai-context-studio .sd-workspace-tabs [data-workspace-tab='message']").click
    assert_selector "#ai-draft-panel[open][aria-modal='false']", wait: 10
    assert_no_selector "#sd-ai-context-studio[open]"
    assert_field "chat-text", with: "QA — DO NOT SEND"
    assert_equal 0, room.messages.count
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "message origin marks remain visible and labeled across narrow viewports and themes" do
    actor = users(:one)
    conversation = room
    records = {
      "manual" => ["manual", false],
      "ai_edited" => ["ai_edited", true],
      "ai_generated" => ["ai_generated", true],
      "ai_assisted_legacy" => [nil, true],
      "synthetic" => ["synthetic", true],
      "unknown" => [nil, false]
    }.transform_values.with_index do |(origin, assisted), index|
      conversation.messages.create!(user: actor, body: "Origin example #{index}",
        origin: origin, ai_assisted: assisted)
    end
    sign_in_jack
    [360, 390, 400].each do |width|
      page.current_window.resize_to(width, 844)
      %w[light dark].each do |theme|
        page.execute_script("localStorage.setItem('turbo-chat:signal-deck-theme', arguments[0])", theme)
        visit room_path(conversation, ui_locale: "en")
        assert_selector "html[data-theme='#{theme}']", visible: :all, wait: 10
        records.each do |kind, message|
          label = I18n.t("ui.chat_messages.origin.#{kind}", locale: :en)
          selector = "#message_#{message.id} [data-message-origin='#{kind}']"
          mark = find(selector, visible: true)
          assert_equal "img", mark["role"]
          assert_equal label, mark["aria-label"]
          assert_equal label, mark["title"]
          assert_selector "#{selector} svg", visible: true
          geometry = page.evaluate_script(<<~JS, selector)
            ((selector) => {
              const mark = document.querySelector(selector)
              const rect = mark.getBoundingClientRect()
              return {left: rect.left, right: rect.right, width: rect.width,
                height: rect.height, viewport: innerWidth}
            })(arguments[0])
          JS
          assert_operator geometry.fetch("width"), :>, 0
          assert_operator geometry.fetch("height"), :>, 0
          assert_operator geometry.fetch("left"), :>=, -1
          assert_operator geometry.fetch("right"), :<=, geometry.fetch("viewport") + 1
        end
      end
    end
  ensure
    page.execute_script("localStorage.removeItem('turbo-chat:signal-deck-theme')")
    page.current_window.resize_to(1400, 1000)
  end

end
