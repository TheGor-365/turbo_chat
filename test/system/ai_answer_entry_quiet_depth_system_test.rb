require "application_system_test_case"

# Quiet Depth acceptance: the single room purpose is the existing saved
# instruction revision; no duplicate goal form or extra consent card.
class AiAnswerEntryQuietDepthSystemTest < ApplicationSystemTestCase
  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @room.messages.create!(user: @bob,
      body: "Can we confirm the Rails signup acceptance criteria?")
  end

  def login
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    fill_in "Email", with: @alice.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
  end

  def open_room
    login
    visit room_path(@room, ui_locale: :en)
    assert_selector ".composer-controls .sd-ai-answer-entry", text: "AI Answer", wait: 10
    assert_selector ".sd-quick-beautify-trigger", visible: :all
    assert_no_selector ".sd-ai-conversation-goal", visible: :all
    assert_no_selector ".sd-ai-answer-consent", visible: :all
    assert_equal "answer", page.evaluate_script("document.querySelector('.msg-form').dataset.aiComposerMode")
  end

  # B18 moves the six-workspace navigation to one visible button by input.
  # Preserve the exact Plan/Context assertions, never bypass the UI with
  # clicks on hidden legacy controls.
  def open_plan_via_workspace
    unless has_css?("#sd-mobile-workspace[open]", visible: :all, wait: 0)
      find(".sd-g1-workspace-launch", visible: true).click
    end
    find("#sd-mobile-workspace [data-workspace-tab='plan']").click
    assert_selector ".sd-ai-effective-plan:not([hidden])", wait: 10
  end

  def open_context_via_workspace
    unless has_css?("#sd-mobile-workspace[open]", visible: :all, wait: 0)
      find(".sd-g1-workspace-launch", visible: true).click
    end
    find("#sd-mobile-workspace [data-workspace-tab='context']").click
    assert_selector "#sd-ai-context-studio[open]", wait: 10
  end

  def open_message_selection
    find("[data-ai-context-studio-target='conversationToggle']").click
    assert_selector "#sd-ai-context-conversation-panel:not([inert])"
  end

  def prepare_answer_from_entry
    find(".composer-controls .sd-ai-answer-entry").click
    assert_selector ".sd-ai-effective-plan:not([hidden])", wait: 10
    assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
    assert_no_selector ".sd-ai-answer-result[data-mode='candidate']"
  end

  def grant_all
    [@alice, @bob].each do |person|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: person).grant!
    end
  end

  def save_instruction
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1, content: "Clarify scope before agreeing to work")
  end

  test "missing purpose shows a compact blocker and opens instructions only on explicit action" do
    open_room
    assert_selector ".sd-ai-answer-status", visible: :all,
      text: "save room instructions", wait: 10
    find(".composer-controls .sd-ai-answer-entry").click
    assert_selector ".sd-ai-answer-readiness[data-state='goal']:not([hidden])",
      text: "save room instructions", wait: 10
    assert_no_selector "#ai-room-settings[open]"
    click_button "Set room purpose"
    assert_selector "#ai-room-settings[open]", wait: 10
    assert_selector ".sd-room-ai-instructions__fold[open]", wait: 10
    within ".sd-room-ai-instructions" do
      fill_in "room-ai-instruction-text-#{@room.id}", with: "Clarify the Rails signup scope."
      click_button "Save version"
      assert_selector ".sd-room-ai-instructions__status",
        text: "Version saved for room members", wait: 10
    end
    assert_equal "Clarify the Rails signup scope.",
      RoomAiInstructionRevision.where(room: @room).order(:revision_number).last.content
    assert_equal 0, AiConversationGoal.where(room: @room).count
    assert_equal 1, @room.messages.count
  end

  test "saved room purpose and unanimous grant permit only provider-free preview" do
    save_instruction
    grant_all
    open_room
    assert_selector ".sd-ai-answer-status", visible: :all,
      text: "Live AI generation is not enabled", wait: 10
    find(".composer-controls .sd-ai-answer-entry").click
    assert_selector ".sd-ai-answer-readiness[data-state='provider']:not([hidden])",
      text: "Live AI generation is not enabled", wait: 10
    assert_no_selector ".sd-ai-answer-result:not([hidden])"
    click_button "Preview context without AI"
    assert_selector ".sd-ai-answer-result:not([hidden])",
      text: "Can we confirm the Rails signup acceptance criteria?", wait: 10
    assert_selector ".sd-ai-answer-result", text: "Clarify scope before agreeing to work"
    # Preview has no editable AI composer and no Send affordance.
    assert_no_selector ".sd-ai-answer-composer:not([hidden])", visible: :all
    assert_equal 1, @room.messages.count
    assert_field "chat-text", with: ""
  end

  test "Russian AI plan localizes inherited account enum values without changing provider data" do
    save_instruction
    grant_all
    AiAccountWritingPreference.create!(user: @alice,
      profile_id: "business", writing_style: "professional_client_reply",
      language: "ru", tone: "professional")
    login
    visit room_path(@room, ui_locale: :ru)
    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan__status", text: "Готово", wait: 10
    assert_selector ".sd-ai-plan-card--violet", text: "Эффективные настройки"
    assert_selector ".sd-ai-plan-card--violet", text: "Бизнес"
    assert_selector ".sd-ai-plan-card--violet", text: "Ответ клиенту"
    assert_selector ".sd-ai-plan-card--violet", text: "Русский"
    assert_selector ".sd-ai-plan-card--violet", text: "Деловой"
    assert_selector ".sd-ai-plan-card--blue", text: "Аккаунт"
    assert_no_selector ".sd-ai-plan-card--violet", text: "professional_client_reply"
    assert_equal 0, AiUsageReservation.count
    assert_equal 1, @room.messages.count
    assert_field "chat-text", with: ""
  end

  test "one shared inspector previews Answer and Beautify without model requests or Send" do
    save_instruction
    grant_all
    open_room
    assert_selector ".sd-g1-workspace-launch", visible: true

    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan:not([hidden])", wait: 10
    assert_selector ".sd-ai-effective-plan__status",
      text: "Prepared locally", wait: 10
    assert_selector ".sd-ai-effective-plan__body",
      text: "Draft a reply for review"
    # Plan cards can be replaced by the asynchronous inspected payload while
    # its cancellable entrance is still running. Interact with the settled
    # canonical panel, not a summary from an intermediate animation frame.
    assert_selector ".sd-ai-effective-plan[data-motion='open']", wait: 10
    assert_selector ".sd-ai-plan-task-details:not(.sd-ai-plan-one-shot):not([open])", wait: 10
    find(".sd-ai-plan-task-details summary", text: "What this model task means").click
    assert_selector ".sd-ai-plan-task-details:not(.sd-ai-plan-one-shot)[open]",
      text: "suggest_reply_for_human_review", wait: 10
    # Source excerpts are no longer duplicated inside AI Plan: the one
    # read/write source surface is Context Studio, while Plan stays a dry-run.
    assert_no_selector ".sd-ai-plan-source-editor", visible: :all
    assert_selector ".sd-ai-effective-plan__body", text: "Included / scanned"
    assert_selector ".sd-ai-effective-plan__body",
      text: "NOT full room history"
    # Default free Plan opened through settings, not the AI Answer action.
    # Capacity must be discoverable BEFORE a potentially long source list.
    assert_selector "[data-plan-capacity] + [data-plan-reviewed-sources]"
    within "[data-plan-capacity]" do
      assert_text "Local context capacity"
      assert_text "1 / 16"
      assert_text "Knowledge (sources · characters)"
      assert_text "0 · 0"
    end
    assert_equal 0, AiUsageReservation.count
    assert_equal 1, @room.messages.count

    fill_in "chat-text", with: "Please fix Rails copy."
    assert_selector ".sd-ai-effective-plan[hidden]", visible: :all
    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan__status",
      text: "Prepared locally", wait: 10
    assert_selector ".sd-ai-effective-plan__body",
      text: "Polish your unsent draft"
    assert_selector ".sd-ai-effective-plan[data-motion='open']", wait: 10
    assert_selector ".sd-ai-plan-task-details:not(.sd-ai-plan-one-shot):not([open])", wait: 10
    find(".sd-ai-plan-task-details:not(.sd-ai-plan-one-shot) > summary", text: "What this model task means").click
    assert_selector ".sd-ai-plan-task-details:not(.sd-ai-plan-one-shot)[open]",
      text: "beautify_own_unsent_draft", wait: 10
    assert_selector ".sd-ai-effective-plan__body",
      text: "Please fix Rails copy."
    assert_selector ".sd-ai-effective-plan__body",
      text: "room instructions are not sent in this mode"
    assert_no_selector ".sd-ai-answer-result[data-mode='candidate']:not([hidden])"
    assert_equal 0, AiUsageReservation.count
    assert_equal 1, @room.messages.count
    assert_field "chat-text", with: "Please fix Rails copy."
  end

  test "AI plan is dismissible by toggle, close button, Escape and outside pointer" do
    save_instruction
    grant_all
    open_room
    trigger = ".sd-ai-plan-inspect-button"
    assert_selector "#{trigger}[aria-expanded='false']", visible: :all

    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
    assert_selector "#{trigger}[aria-expanded='true']", visible: :all
    assert_selector ".sd-ai-plan-grid .sd-ai-plan-card", minimum: 5
    assert_selector ".sd-ai-plan-card--amber"
    find(".sd-g1-workspace-launch").click
    assert_selector "#sd-mobile-workspace[open][data-mode='status']"
    assert_selector ".sd-ai-effective-plan[hidden]", visible: :all
    assert_selector "#{trigger}[aria-expanded='false']", visible: :all

    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan:not([hidden])", wait: 10
    assert_selector ".sd-ai-effective-plan[data-motion='open']", wait: 10
    before = page.evaluate_script(
      "document.querySelector('.sd-ai-effective-plan').getBoundingClientRect().height")
    find(".sd-ai-effective-plan__grip").send_keys(:arrow_up)
    after = page.evaluate_script(
      "document.querySelector('.sd-ai-effective-plan').getBoundingClientRect().height")
    assert_operator after, :>, before

    find(".sd-ai-effective-plan__close").click
    assert_selector ".sd-ai-effective-plan[hidden][data-motion='closed']",
      visible: :all, wait: 10
    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan:not([hidden])", wait: 10
    find(".sd-ai-effective-plan__close").send_keys(:escape)
    assert_selector ".sd-ai-effective-plan[hidden]", visible: :all

    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan:not([hidden])", wait: 10
    # The tall owner-requested Plan can cover the *entire* message pane.
    # Exercise a real outside pointer on the safe, visible, non-interactive
    # edge of the desktop sidebar instead of clicking through the panel.
    outside = page.evaluate_script(<<~JS)
      (() => {
        const sidebar = document.querySelector("#side_panel").getBoundingClientRect()
        const plan = document.querySelector(".sd-ai-effective-plan").getBoundingClientRect()
        const point = {x: sidebar.left + 8, y: sidebar.top + 8}
        return {sidebarWidth:sidebar.width,
          isOutsidePlan:point.x < plan.left || point.x > plan.right ||
            point.y < plan.top || point.y > plan.bottom,
          offsetX: Math.round(8 - sidebar.width / 2),
          offsetY: Math.round(8 - sidebar.height / 2)}
      })()
    JS
    assert_operator outside.fetch("sidebarWidth"), :>, 100
    assert_equal true, outside.fetch("isOutsidePlan")
    find("#side_panel").click(x: outside.fetch("offsetX"),
      y: outside.fetch("offsetY"))
    assert_selector ".sd-ai-effective-plan[hidden]", visible: :all
    assert_equal 0, AiUsageReservation.count
    assert_equal 1, @room.messages.count
    assert_field "chat-text", with: ""
  end

  test "rapid AI plan toggles reverse animations without spending or losing the human draft" do
    save_instruction
    grant_all
    open_room
    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10

    # A pair of same-frame clicks must end closed; an old animation cannot
    # hide a subsequently reopened panel.
    page.execute_script(<<~JS)
      const button = document.querySelector(".sd-ai-plan-inspect-button")
      button.click()
      button.click()
    JS
    assert_selector ".sd-ai-plan-inspect-button[aria-expanded='true']", visible: :all, wait: 10
    assert_selector ".sd-ai-effective-plan[data-motion='open']", wait: 10
    find(".sd-ai-effective-plan__close").click
    assert_selector ".sd-ai-effective-plan[hidden][data-motion='closed']",
      visible: :all, wait: 10
    assert_field "chat-text", with: ""
    assert_equal 0, AiUsageReservation.count
    assert_equal 1, @room.messages.count
  end

  test "Context choice rails remain equal and reachable and Plan retains its safe data layout" do
    save_instruction
    grant_all
    open_room
    page.current_window.resize_to(1440, 1000)
    assert_no_difference ["AiUsageReservation.count", "Message.count"] do
      open_plan_via_workspace
      assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
      # Cards have staggered entrance transforms. Measure their real
      # final rectangles, not two different phases of that animation.
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
      loop do
        settled = page.evaluate_script(<<~JS)
          (() => {
            const cards = [...document.querySelectorAll(".sd-ai-effective-plan__body .sd-ai-plan-grid > .sd-ai-plan-card")].slice(0,2)
            return cards.length === 2 && cards.every(c => c.getAnimations().every(a => a.playState === "finished"))
          })()
        JS
        break if settled
        flunk "Plan pair entrance did not settle" if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        sleep 0.05
      end
      pair = page.evaluate_script(<<~JS)
        (() => {
          const cards = [...document.querySelectorAll(".sd-ai-effective-plan__body .sd-ai-plan-grid > .sd-ai-plan-card")].slice(0,2)
          return cards.map(c => { const r = c.getBoundingClientRect(); return {width:r.width,height:r.height,top:r.top} })
        })()
      JS
      assert_equal 2, pair.length
      assert_in_delta pair[0].fetch("width"), pair[1].fetch("width"), 1
      assert_in_delta pair[0].fetch("height"), pair[1].fetch("height"), 1
      assert_in_delta pair[0].fetch("top"), pair[1].fetch("top"), 1
      find(".sd-ai-effective-plan__close").click
      assert_selector ".sd-ai-effective-plan[hidden]", visible: :all

      original = "Please confirm the Rails signup acceptance criteria in staging. Production is not approved; no delivery date or price has been agreed."
      fill_in "chat-text", with: original
      open_context_via_workspace
      assert_selector ".sd-ai-context-studio__scope", count: 5
      assert_selector ".sd-ai-context-studio__preset", count: 4
      [320, 360, 390, 400, 430, 600, 768, 1440].each do |width|
        page.current_window.resize_to(width, 844)
        rails = page.evaluate_script(<<~JS)
          (() => {
            const dialog = document.querySelector("#sd-ai-context-studio")
            const rect = el => { const r=el.getBoundingClientRect(); return {left:r.left,right:r.right,top:r.top,width:r.width,height:r.height} }
            const rail = selector => {
              const el = dialog.querySelector(selector)
              return {box:rect(el), scrollWidth:el.scrollWidth, clientWidth:el.clientWidth,
                buttons:[...el.querySelectorAll(":scope > button")].map(rect)}
            }
            return {viewport:innerWidth, scrollWidth:document.documentElement.scrollWidth,
              body:rect(dialog.querySelector(".sd-ai-context-studio__body")),
              scopes:rail(".sd-ai-context-studio__scopes"), presets:rail(".sd-ai-context-studio__presets"),
              footer:rail(".sd-ai-context-studio__footer-actions")}
          })()
        JS
        assert_operator rails.fetch("scrollWidth"), :<=, rails.fetch("viewport") + 1, rails.inspect
        %w[scopes presets].each do |name|
          rail = rails.fetch(name)
          assert_operator rail.dig("box", "left"), :>=, rails.dig("body", "left") - 1, rails.inspect
          assert_operator rail.dig("box", "right"), :<=, rails.dig("body", "right") + 1, rails.inspect
          buttons = rail.fetch("buttons")
          assert_equal(name == "scopes" ? 5 : 4, buttons.length)
          buttons.each do |button|
            assert_in_delta buttons.first.fetch("top"), button.fetch("top"), 1, rails.inspect
            assert_in_delta buttons.first.fetch("width"), button.fetch("width"), 1, rails.inspect
            assert_in_delta buttons.first.fetch("height"), button.fetch("height"), 1, rails.inspect
            assert_operator button.fetch("width"), :>=, 44
            assert_operator button.fetch("height"), :>=, 44
          end
        end
        if width <= 600
          footer = rails.dig("footer", "buttons")
          assert_equal 2, footer.length
          assert_in_delta footer[0].fetch("width"), footer[1].fetch("width"), 1, rails.inspect
          assert_in_delta footer[0].fetch("top"), footer[1].fetch("top"), 1, rails.inspect
          assert_in_delta footer[0].fetch("height"), footer[1].fetch("height"), 1, rails.inspect
        end
      end
      page.current_window.resize_to(400, 793)
      first = find(".sd-ai-context-studio__scope[data-scope='shared']")
      first.click
      4.times { page.driver.browser.action.send_keys(:tab).perform }
      assert_equal "finalize", page.evaluate_script("document.activeElement.dataset.scope")
      assert_selector ".sd-ai-context-studio__scope[data-scope='finalize']:focus", wait: 5 do
        page.evaluate_script(<<~JS)
          (() => {
            const el = document.activeElement, rail = el.parentElement
            const a=el.getBoundingClientRect(), b=rail.getBoundingClientRect()
            return a.left >= b.left - 1 && a.right <= b.right + 1
          })()
        JS
      end
      page.driver.browser.action.send_keys(:enter).perform
      assert_selector ".sd-ai-context-studio__scope[data-scope='finalize'][aria-pressed='true']"
      assert_selector ".sd-ai-context-board__row[data-mode='finalize'] .sd-ai-context-board__state"
      find(".sd-ai-context-studio__scope[data-scope='shared']").click
      assert_selector ".sd-ai-context-studio__scope[data-scope='shared'][aria-pressed='true']"
      find(".sd-ai-context-studio__close").click
      assert_no_selector "#sd-ai-context-studio[open]", visible: :all
      assert_field "chat-text", with: original
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "reduced motion keeps Plan and Context Studio keyboard closure and draft isolation on mobile" do
    save_instruction
    grant_all
    open_room
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia",
      features: [{name: "prefers-reduced-motion", value: "reduce"}])
    page.current_window.resize_to(390, 844)
    assert_equal true, page.evaluate_script("matchMedia('(prefers-reduced-motion: reduce)').matches")
    original = "Please confirm two staging signup validation cases. Production is not approved; USD 1,200 remains a proposed estimate."
    assert_no_difference ["AiUsageReservation.count", "Message.count"] do
      open_plan_via_workspace
      assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
      assert_selector ".sd-ai-effective-plan[data-motion='open']"
      assert_equal 0, page.evaluate_script(
        "document.querySelector('.sd-ai-effective-plan').getAnimations().length")
      find(".sd-ai-effective-plan__close").send_keys(:escape)
      assert_selector ".sd-ai-effective-plan[hidden][data-motion='closed']", visible: :all
      assert_equal false, page.evaluate_script(
        "document.querySelector('.sd-ai-effective-plan').contains(document.activeElement)")

      fill_in "chat-text", with: original
      open_context_via_workspace
      open_message_selection
      assert_selector ".sd-ai-context-message__switch", wait: 10
      assert_selector "[data-ai-context-studio-target='instructionPanel'][inert]", visible: :all
      geometry = page.evaluate_script(<<~JS)
        (() => {
          const dialog = document.querySelector("#sd-ai-context-studio")
          const rect = dialog.getBoundingClientRect()
          const scope = dialog.querySelector(".sd-ai-context-studio__scope")
          return {left: rect.left, right: rect.right, viewport: innerWidth,
            animation: getComputedStyle(dialog).animationName,
            transition: getComputedStyle(scope).transitionDuration}
        })()
      JS
      assert_operator geometry.fetch("left"), :>=, -1
      assert_operator geometry.fetch("right"), :<=, geometry.fetch("viewport") + 1
      assert_equal "none", geometry.fetch("animation")
      # Signal Deck's global reduced-motion rule intentionally uses
      # 0.01ms (Chrome serializes this as 1e-05s), not literal zero.
      # Keep the bound at the actual design contract; reject normal motion.
      geometry.fetch("transition").split(",").each do |duration|
        seconds = Float(duration.strip.delete_suffix("s"))
        assert_operator seconds, :>=, 0
        assert_operator seconds, :<=, 0.00001
      end
      find(".sd-ai-context-studio__close").send_keys(:enter)
      assert_no_selector "#sd-ai-context-studio[open]", visible: :all
      assert_equal false, page.evaluate_script(
        "document.querySelector('#sd-ai-context-studio').contains(document.activeElement)")
      assert_field "chat-text", with: original
      open_context_via_workspace
      open_message_selection
      assert_selector ".sd-ai-context-message__switch", wait: 10
      find(".sd-ai-context-studio__close").click
      assert_no_selector "#sd-ai-context-studio[open]", visible: :all
      assert_field "chat-text", with: original
    end
  ensure
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [])
    page.current_window.resize_to(1400, 1000)
  end

  test "AI plan previews the saved room revision read-only and opens canonical editor" do
    RoomAiInstructionRevision.create!(room: @room, editor: @alice,
      revision_number: 1,
      content: "**Rules:**\n1. Clarify work scope\n2. Confirm requirements")
    grant_all
    open_room
    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
    within ".sd-ai-effective-plan__body" do
      assert_no_selector ".sd-ai-plan-goal-editor", visible: :all
      assert_no_selector ".sd-ai-plan-preferences", visible: :all
      assert_selector ".sd-ai-plan-instruction-text", text: "Clarify work scope"
      assert_selector ".sd-ai-plan-instruction-text", text: "Confirm requirements"
      assert_no_selector ".sd-ai-plan-goal-editor", visible: :all
      assert_no_selector "script"
      assert_selector ".sd-ai-plan-card--amber"
      assert_selector ".sd-ai-plan-card--green"
      click_button "Edit AI instructions"
    end
    assert_selector "#ai-room-settings[open]"
    assert_selector ".sd-room-ai-instructions__fold[open]", wait: 10
    assert_equal "**Rules:**\n1. Clarify work scope\n2. Confirm requirements",
      @room.ai_instruction_revisions.order(:revision_number).last.content
    assert_equal 0, AiUsageReservation.count
  end

  test "AI plan links to canonical personal writing preferences instead of duplicate editor" do
    save_instruction
    grant_all
    open_room
    open_plan_via_workspace
    assert_no_selector ".sd-ai-plan-preferences", visible: :all
    within ".sd-ai-effective-plan__body" do
      click_button "Message settings"
    end
    assert_selector "#ai-draft-panel[open]", wait: 10
    expand_writing_profiles
    find(".sd-ai-experience-profiles__choice[data-profile-id='business']").click
    page.execute_script(<<~JS)
      const language = document.querySelector(
        '#ai-draft-panel select[data-ai-draft-target="languageSelect"]')
      language.value = 'ru'
      language.dispatchEvent(new Event('change', {bubbles:true}))
      language.dispatchEvent(new Event('ui-select:sync'))
    JS
    assert_selector ".sd-ai-room-preference-sync",
      text: "Saved to your account for this room", visible: :all, wait: 10
    assert_selector "#ai-draft-panel [data-profile-id='business'][aria-pressed='true']"
    assert_selector "#ai-draft-panel [data-ai-draft-target='profileCurrent']", text: "Business"
    assert_equal "business",
      AiRoomWritingPreference.find_by!(room: @room, user: @alice).profile_id
    assert_equal "professional_client_reply",
      AiRoomWritingPreference.find_by!(room: @room, user: @alice).writing_style
    assert_equal "ru",
      AiRoomWritingPreference.find_by!(room: @room, user: @alice).language
    assert_equal 0, AiUsageReservation.count
    assert_equal 1, @room.messages.count
  end

  test "Beautify Plan shows only actual writing settings and prompt sections without Send" do
    save_instruction
    grant_all
    open_room
    fill_in "chat-text", with: "Review my human draft but do not send."
    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
    within ".sd-ai-effective-plan__body" do
      assert_selector ".sd-ai-plan-card--violet", text: "Effective preferences"
      assert_no_selector ".sd-ai-plan-card--violet", text: "One-shot overrides"
      assert_no_selector ".sd-ai-plan-instruction-text"
      assert_selector ".sd-prompt-tree [data-prompt-section='scope']"
      assert_selector ".sd-prompt-tree [data-prompt-section='fidelity']"
      find(".sd-prompt-tree [data-prompt-section='fidelity'] summary").click
      assert_selector ".sd-prompt-tree [data-prompt-section='fidelity'][open]", text: "Preserve given facts"
      click_button "Message settings"
    end
    assert_selector "#ai-draft-panel[open]", wait: 10
    assert_no_selector "#sd-ai-effective-plan:not([hidden])"
    assert_field "chat-text", with: "Review my human draft but do not send."
    assert_equal 1, @room.messages.count
    assert_equal 0, AiUsageReservation.count
  end

  test "Plan to Instructions and back uses one sheet at a time with no Send" do
    save_instruction
    grant_all
    open_room
    fill_in "chat-text", with: "This draft must stay unsent"
    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
    assert_no_selector ".sd-ai-effective-plan__body .sd-ai-plan-instruction-text"
    find("#sd-ai-effective-plan [data-workspace-tab='instructions']").click
    assert_selector "#ai-room-settings[open][data-view='instructions']", wait: 10
    assert_no_selector "#sd-ai-effective-plan:not([hidden])"
    find("#ai-room-settings .sd-workspace-tabs [data-workspace-tab='plan']").click
    assert_selector "#sd-ai-effective-plan:not([hidden])", wait: 10
    assert_no_selector "#ai-room-settings[open]"
    assert_field "chat-text", with: "This draft must stay unsent"
    assert_equal 1, @room.messages.count
    assert_equal 0, AiUsageReservation.count
  end

  test "AI Plan forwards instruction revisions to canonical append-only room editor" do
    save_instruction
    grant_all
    open_room
    open_plan_via_workspace
    assert_no_selector ".sd-ai-plan-goal-editor", visible: :all
    within ".sd-ai-effective-plan__body" do
      click_button "Edit AI instructions"
    end
    assert_selector "#ai-room-settings[open]", wait: 10
    assert_selector ".sd-room-ai-instructions__fold[open]", wait: 10
    within ".sd-room-ai-instructions" do
      fill_in "room-ai-instruction-text-#{@room.id}",
        with: "Reply to the latest incoming Rails request, without inventing a price."
      click_button "Save version"
      assert_selector ".sd-room-ai-instructions__status",
        text: "Version saved for room members", wait: 10
    end
    assert_equal 2, @room.ai_instruction_revisions.count
    assert_equal "Reply to the latest incoming Rails request, without inventing a price.",
      @room.ai_instruction_revisions.order(:revision_number).last.content
    assert_equal 0, AiUsageReservation.count
    assert_equal 1, @room.messages.count
  end

  test "clicking Context Studio while AI Plan is open closes Plan then opens modal" do
    save_instruction
    grant_all
    open_room
    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan[data-motion='open']", wait: 10
    open_context_via_workspace
    assert_selector "#sd-ai-context-studio[open]", wait: 10
    assert_selector ".sd-ai-effective-plan[hidden][data-motion='closed']",
      visible: :all, wait: 10
    assert_selector ".sd-ai-context-studio__board .sd-ai-context-board__row",
      count: 5, wait: 10
    columns = page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll(".sd-ai-context-board__selection"),
        el => el.getBoundingClientRect().left)
    JS
    assert_equal 5, columns.length
    assert_operator columns.max - columns.min, :<=, 1, columns.inspect
    assert_selector "[data-ai-context-studio-target='conversationToggle'][aria-expanded='false']"
    assert_no_selector ".sd-ai-context-message__switch"
    assert_selector "#sd-ai-context-conversation-panel[inert]", visible: :all
    assert_equal "0", page.evaluate_script(<<~JS)
      getComputedStyle(document.querySelector(".sd-ai-context-studio__conversation")).flexShrink
    JS
    open_message_selection
    assert_selector ".sd-ai-context-studio__stats .sd-ai-context-stat",
      count: 4, wait: 10
    assert_equal 0, AiUsageReservation.count
    assert_equal 1, @room.messages.count
  end

  test "Context Studio is the only source editor and revalidates Answer without a provider" do
    save_instruction
    grant_all
    older = @room.messages.first
    newer = @room.messages.create!(user: @bob,
      body: "Please send the updated homepage layout.")
    open_room
    assert_selector ".sd-g1-workspace-launch", visible: true
    open_plan_via_workspace
    assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
    assert_no_selector ".sd-ai-plan-source-editor", visible: :all
    find(".sd-ai-effective-plan__close").click
    # This case tests source-editor exclusivity, not simultaneous transitions.
    # Finish the explicit close before opening the separate native dialog.
    # Rapid Plan->Context handoff is already covered by its own system test.
    assert_selector ".sd-ai-effective-plan[hidden][data-motion='closed']",
      visible: :all, wait: 10

    open_context_via_workspace
    assert_selector "#sd-ai-context-studio[open]", wait: 10
    assert_selector "[data-ai-context-studio-target='conversationToggle'][aria-expanded='false']"
    open_message_selection
    assert_selector ".sd-ai-context-message__switch[data-id='#{newer.id}']", wait: 10
    assert_selector ".sd-ai-context-message__switch[data-id='#{older.id}']"
    assert_selector ".sd-ai-context-studio__scope[data-scope='shared'][aria-pressed='true']"
    find(".sd-ai-context-message__switch[data-id='#{newer.id}']").click
    assert_selector ".sd-ai-context-message--excluded"
    find("[data-ai-context-studio-target='conversationToggle']").click
    assert_selector "#sd-ai-context-conversation-panel[inert]", visible: :all
    assert_selector "[data-ai-context-studio-target='conversationCount']", text: "1"
    open_message_selection
    assert_selector ".sd-ai-context-message__switch[data-id='#{newer.id}'][aria-checked='false']"
    find("[data-ai-context-studio-target='conversationToggle']").click
    click_button "Apply selection"
    assert_selector "[data-ai-context-studio-target='notice']",
      text: "Applied to AI Answer", wait: 10
    find(".sd-ai-context-studio__close").click
    open_plan_via_workspace
    assert_selector ".sd-ai-plan-card--amber", text: "M#{older.id}", wait: 10
    assert_equal 0, AiUsageReservation.count
    assert_equal 2, @room.messages.count
  end

  test "Refused last-incoming preset retains explicit local selection and inherited scope" do
    # Synthetic own-only conversation: the requested incoming preset is
    # unavailable, but a previously selected own source remains a valid draft.
    @room.messages.first.destroy!
    own = @room.messages.create!(user: @alice,
      body: "I can review Rails signup validation in staging. Production access and price remain unapproved.")
    save_instruction
    grant_all
    open_room
    assert_no_difference ["AiUsageReservation.count", "Message.count"] do
      open_context_via_workspace
      open_message_selection
      assert_selector ".sd-ai-context-message__switch[data-id='#{own.id}']", wait: 10
      find(".sd-ai-context-studio__scope[data-scope='shared']").click
      find(".sd-ai-context-message__solo[data-id='#{own.id}']").click
      assert_selector ".sd-ai-context-message__switch[data-id='#{own.id}'][aria-checked='true']"
      find(".sd-ai-context-studio__scope[data-scope='answer']").click
      assert_selector ".sd-ai-context-studio__scope[data-scope='answer'][data-custom='false']"
      before = page.evaluate_script(<<~JS)
        localStorage.getItem(Object.keys(localStorage).find(key => key.includes("context-studio:v1:")))
      JS
      assert before.present?
      find(".sd-ai-context-studio__preset[data-preset='last']").click
      assert_selector "[data-ai-context-studio-target='notice']",
        text: I18n.t("ui.ai_context_studio.noIncoming", locale: :en)
      # Re-render instead of trusting the unchanged DOM from the refused click.
      find(".sd-ai-context-studio__scope[data-scope='shared']").click
      find(".sd-ai-context-studio__scope[data-scope='answer']").click
      assert_selector ".sd-ai-context-studio__scope[data-scope='answer'][data-custom='false']"
      assert_selector ".sd-ai-context-message__switch[data-id='#{own.id}'][aria-checked='true']"
      assert_equal before, page.evaluate_script(<<~JS)
        localStorage.getItem(Object.keys(localStorage).find(key => key.includes("context-studio:v1:")))
      JS
      find(".sd-ai-context-studio__scope[data-scope='shared']").click
      find(".sd-ai-context-studio__preset[data-preset='last']").click
      assert_selector "[data-ai-context-studio-target='notice']",
        text: I18n.t("ui.ai_context_studio.noIncoming", locale: :en)
      find(".sd-ai-context-studio__scope[data-scope='answer']").click
      find(".sd-ai-context-studio__scope[data-scope='shared']").click
      assert_selector ".sd-ai-context-message__switch[data-id='#{own.id}'][aria-checked='true']"
      assert_field "chat-text", with: ""
      find(".sd-ai-context-studio__close").click
    end
  end

  test "Context Studio refuses an empty incoming selection and all history resets safely" do
    save_instruction
    grant_all
    older = @room.messages.first
    own = @room.messages.create!(user: @alice, body: "We need a clear scope.")
    open_room
    open_context_via_workspace
    open_message_selection
    assert_selector ".sd-ai-context-message__switch[data-id='#{older.id}']", wait: 10
    assert_selector ".sd-ai-context-message__switch[data-id='#{own.id}']"
    find(".sd-ai-context-message__switch[data-id='#{older.id}']").click
    click_button "Apply selection"
    assert_selector "[data-ai-context-studio-target='notice']",
      text: "No eligible incoming message", wait: 10
    assert_equal 0, AiUsageReservation.count
    find(".sd-ai-context-studio__preset[data-preset='all']").click
    click_button "Apply selection"
    assert_selector "[data-ai-context-studio-target='notice']",
      text: "Applied to AI Answer", wait: 10
    assert_equal 2, @room.messages.count
    assert_field "chat-text", with: ""
  end

  test "Context Studio author scope uses permitted older messages beyond the visible page for Answer" do
    save_instruction
    grant_all
    older = @room.messages.first
    26.times do |index|
      @room.messages.create!(user: @alice,
        body: "Staging checklist item #{index + 1}: approval pending; no production commitment.")
    end
    recent = @room.messages.create!(user: @bob,
      body: "Confirm both Rails signup validation cases before accepting the USD 1,200 estimate.")
    open_room
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      open_context_via_workspace
      open_message_selection
      assert_selector ".sd-ai-context-message__switch[data-id='#{recent.id}']", wait: 10
      assert_no_selector ".sd-ai-context-message__switch[data-id='#{older.id}']"
      find(".sd-ai-context-studio__scope[data-scope='answer']").click
      find(".sd-ai-context-studio__preset[data-preset='author']").click
      click_button "Apply selection"
      assert_selector "[data-ai-context-studio-target='notice']", text: "Applied to AI Answer", wait: 10
      find(".sd-ai-context-studio__close").click
      open_plan_via_workspace
      within "[data-plan-reviewed-sources]" do
        assert_selector "[data-source-ref='M#{older.id}'] .sd-ai-plan-source__exact",
          text: older.body, exact_text: true, wait: 10
        assert_selector "[data-source-ref='M#{recent.id}'] .sd-ai-plan-source__exact",
          text: recent.body, exact_text: true
        assert_selector ".sd-ai-plan-source", count: 2
        assert_selector ".sd-ai-plan-source--target[data-source-ref='M#{recent.id}']"
      end
      assert_field "chat-text", with: ""
    end
  end

  test "Finalizer context entry opens independent local scope and returns to ordinary context" do
    save_instruction
    grant_all
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      open_room
      page.current_window.resize_to(400, 793)
      open_context_via_workspace
      find(".sd-ai-context-studio__scope[data-scope='answer']").click
      assert_selector ".sd-ai-context-studio__scope[data-scope='answer'][aria-pressed='true']"
      page.send_keys(:escape)
      assert_no_selector "#sd-ai-context-studio[open]"
      find(".sd-g1-workspace-launch").click
      find("#sd-mobile-workspace [data-workspace-tab='message']").click
      assert_selector "#ai-draft-panel[open]"
      find(".sd-ai-context-redirect[data-context-scope='finalize']").click
      assert_selector "#sd-ai-context-studio[open]"
      assert_selector ".sd-ai-context-studio__scope[data-scope='finalize'][aria-pressed='true']"
      assert_selector ".sd-ai-context-studio__scope[data-scope='finalize'][data-custom='false']"
      open_message_selection
      assert_selector ".sd-ai-context-message", minimum: 1, wait: 10
      find(".sd-ai-context-studio [data-preset='custom']").click
      assert_selector ".sd-ai-context-studio__scope[data-scope='finalize'][data-custom='true']"
      assert_selector ".sd-ai-context-studio__scope[data-scope='answer'][data-custom='false']"
      assert_selector ".sd-ai-context-studio__scope[data-scope='shared'][data-custom='false']"
      click_button "Apply selection"
      assert_selector "[data-ai-context-studio-target='notice'] .sd-ai-context-local-save", text: "Saved locally · not applied", wait: 10
      page.send_keys(:escape)
      assert_no_selector "#sd-ai-context-studio[open]"
      open_context_via_workspace
      assert_selector ".sd-ai-context-studio__scope[data-scope='answer'][aria-pressed='true']"
      assert_selector ".sd-ai-context-studio__scope[data-scope='answer'][data-custom='false']"
      assert_selector ".sd-ai-context-studio__scope[data-scope='finalize'][data-custom='true']"
      assert_equal 1, @room.messages.count
      assert_equal 0, AiUsageReservation.count
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "Context Studio autosaves distinct shared and Answer selections and restores only drafts" do
    save_instruction
    grant_all
    newer = @room.messages.create!(user: @bob,
      body: "Second authorized request with a different target")
    open_room
    open_context_via_workspace
    assert_selector "#sd-ai-context-saved-library[hidden]", visible: :hidden
    assert_equal 0, page.evaluate_script("document.getElementById('sd-ai-context-saved-library').getClientRects().length")
    assert page.evaluate_script("document.querySelector('#sd-ai-context-studio .sd-ai-context-studio__body').lastElementChild.classList.contains('sd-ai-knowledge')")
    assert_selector ".sd-ai-context-studio__library-shortcut[aria-expanded='false']"
    open_message_selection
    refs = all(".sd-ai-context-message__ref", minimum: 2, wait: 10).map(&:text)
    # These two messages share one author; participant order is stable
    # per room but need not equal a fixed fixture ID.
    assert_equal 1, refs.map { |ref| ref.split(".").first }.uniq.size
    assert_equal %w[1 2], refs.map { |ref| ref.split(".").last }.sort
    assert_selector ".sd-ai-context-studio__stats .sd-ai-context-stat",
      count: 4
    find(".sd-ai-context-studio__scope[data-scope='answer']").click
    find(".sd-ai-context-message__switch[data-id='#{newer.id}']").click
    click_button "Apply selection"
    assert_selector "[data-ai-context-studio-target='notice']",
      text: "Applied to AI Answer", wait: 10
    saved_state = page.evaluate_script(<<~JS)
      (() => {
        const node = document.querySelector(".sd-ai-context-studio__saved-count")
        const root = document.querySelector("[data-controller~='ai-context-studio']")
        const controller = window.Stimulus?.getControllerForElementAndIdentifier?.(root, "ai-context-studio")
        let stored = null
        try {
          const key = Object.keys(localStorage).find(k => k.includes("context-studio:v1:"))
          stored = key ? JSON.parse(localStorage.getItem(key))?.namedSets?.length : null
        } catch (_) {}
        return {countText: node?.textContent, displayed: node?.innerText,
          countInController: controller?.namedSets?.length, stored,
          notice: document.querySelector("[data-ai-context-studio-target='notice']")?.textContent}
      })()
    JS
    assert_equal "1", saved_state.fetch("countText"), saved_state.inspect
    # The accordion counter is offscreen in the modal's scroll viewport.
    # Selenium#getText returns empty there even though DOM textContent is "1".
    # Assert actual DOM value and the always-visible header library badge.
    assert_selector ".sd-ai-context-studio__library-shortcut[data-count='1']"
    assert_selector ".sd-ai-context-board__row[data-mode='answer'][data-override='true']"
    assert_selector ".sd-ai-context-board__row[data-mode='answer'] .sd-ai-context-board__state",
      text: "Applied"
    find(".sd-ai-context-studio__scope[data-scope='shared']").click
    find(".sd-ai-context-message__solo[data-id='#{newer.id}']").click
    click_button "Apply selection"
    assert_selector "[data-ai-context-studio-target='notice'] .sd-ai-context-local-save",
      text: "Saved locally · not applied", wait: 10
    assert_selector ".sd-ai-context-local-save .sd-icon"
    assert_no_selector ".sd-ai-context-studio__apply[data-apply-feedback='success']", visible: :all
    assert_selector ".sd-ai-context-board__row[data-mode='answer'] .sd-ai-context-board__state", text: "Applied"
    assert_selector ".sd-ai-context-studio__library-shortcut[data-count='2']"
    assert_equal "2", page.evaluate_script(
      "document.querySelector('.sd-ai-context-studio__saved-count').textContent")
    assert_selector ".sd-ai-context-board__row[data-mode='answer'][data-override='true']",
      text: "All except 1"
    assert_selector ".sd-ai-context-board__row[data-mode='shared']",
      text: "Messages: 1"
    edges = page.evaluate_script(<<~JS)
      Array.from(document.querySelectorAll(".sd-ai-context-studio__scope"),
        card => getComputedStyle(card).boxShadow)
    JS
    assert_equal 5, edges.length
    assert_equal 1, edges.uniq.length
    refute_equal "none", edges.first
    assert_selector ".sd-ai-context-studio__scope[data-scope='answer'][data-custom='true']"
    assert_selector ".sd-ai-context-studio__scope[data-scope='shared'][aria-pressed='true']"
    find(".sd-ai-context-studio__library-shortcut").click
    assert_selector ".sd-ai-context-studio__saved[data-open='true']"
    # Contents are expanded but may be below the modal scroll viewport.
    assert_selector ".sd-ai-context-saved__entry", count: 2, visible: :all
    assert_equal true, page.evaluate_script(<<~JS)
      document.activeElement === document.querySelector(
        "#sd-ai-context-saved-library [data-ai-context-studio-target='savedToggle']")
    JS
    # Capture the actual pointer target, not a synthetic DOM click. A lost
    # click during scroll must fail with useful hit geometry.
    page.execute_script(<<~JS)
      window.__savedLibraryCloseHit = null
      document.addEventListener("click", event => {
        const toggle = document.querySelector(
          "#sd-ai-context-saved-library [data-ai-context-studio-target='savedToggle']")
        const r = toggle.getBoundingClientRect()
        window.__savedLibraryCloseHit = {
          hit: toggle.contains(event.target), target: event.target.tagName,
          x: event.clientX, y: event.clientY,
          rect: {left:r.left, top:r.top, right:r.right, bottom:r.bottom},
          open: document.getElementById("sd-ai-context-saved-library").dataset.open
        }
      }, {capture:true, once:true})
    JS
    find("#sd-ai-context-saved-library [data-ai-context-studio-target='savedToggle']").click
    close_hit = page.evaluate_script("window.__savedLibraryCloseHit")
    assert close_hit && close_hit.fetch("hit"), close_hit.inspect
    assert_selector "#sd-ai-context-saved-library[hidden]", visible: :hidden
    assert_equal 0, page.evaluate_script("document.getElementById('sd-ai-context-saved-library').getClientRects().length")
    assert_selector ".sd-ai-context-studio__library-shortcut[data-count='2'][aria-expanded='false']"
    find(".sd-ai-context-studio__library-shortcut").click
    assert_selector "#sd-ai-context-saved-library:not([hidden])[data-open='true']"
    assert_selector ".sd-ai-context-saved__entry", count: 2, visible: :all
    assert_selector ".sd-ai-context-saved__entry > .sd-ai-context-studio__reveal[inert]", count: 2, visible: :all
    within all(".sd-ai-context-saved__entry", minimum: 2).first do
      header = find(".sd-ai-context-saved__header")
      header.click
      assert_selector ".sd-ai-context-studio__reveal:not([inert])", visible: :all
      assert_selector ".sd-ai-context-saved__actions button > svg.sd-icon", count: 2
      actions = page.evaluate_script(<<~JS)
        [...document.querySelectorAll(".sd-ai-context-saved__entry[data-open='true'] .sd-ai-context-saved__actions > button")].map(el => {
          const r=el.getBoundingClientRect()
          return {width:r.width,height:r.height,top:r.top}
        })
      JS
      assert_equal 2, actions.length
      assert_in_delta actions[0].fetch("top"), actions[1].fetch("top"), 1
      assert_in_delta actions[0].fetch("width"), actions[1].fetch("width"), 1
      actions.each { |action| assert_operator action.fetch("height"), :>=, 44 }
      header.click
      assert_selector ".sd-ai-context-studio__reveal[inert]", visible: :all
    end
    assert_equal 0, AiUsageReservation.count
    assert_equal 2, @room.messages.count

    # The library must scroll only its body; the title/close and trailing
    # card metadata must remain within the sheet at narrow widths.
    original_size = page.current_window.size
    begin
      [320, 400].each do |width|
        page.current_window.resize_to(width, 793)
        assert_selector "#sd-ai-context-saved-library:not([hidden])[data-open='true']"
        geometry = page.evaluate_script(<<~JS)
          (() => {
            const dialog = document.getElementById("sd-ai-context-studio")
            const rect = el => el.getBoundingClientRect()
            const bounds = rect(dialog)
            const header = rect(dialog.querySelector(".sd-ai-context-studio__header"))
            const close = rect(dialog.querySelector(".sd-ai-context-studio__close"))
            const library = document.getElementById("sd-ai-context-saved-library")
            const cards = [...library.querySelectorAll(".sd-ai-context-saved__entry")]
            return {pinned: dialog.scrollTop===0 && header.top>=bounds.top &&
                close.top>=header.top && close.bottom<=header.bottom+1 &&
                close.right<=bounds.right,
              contained: cards.length===2 && cards.every(card => {
                const r=rect(card), count=rect(card.querySelector(".sd-ai-context-saved__count"))
                const title=card.querySelector(".sd-ai-context-saved__title")
                return r.right<=rect(library).right+1 &&
                  count.right<=r.right+1 && title.scrollWidth<=title.clientWidth+1 &&
                  card.scrollWidth<=card.clientWidth+1
              })}
          })()
        JS
        %w[pinned contained].each do |key|
          assert geometry.fetch(key), "#{width}px saved library #{key}: #{geometry.inspect}"
        end
      end
    ensure
      page.current_window.resize_to(*original_size)
    end

    # Escape remains a user-facing close path.
    page.send_keys(:escape)
    assert_no_selector "#sd-ai-context-studio[open]", visible: :all
    visit room_path(@room, ui_locale: :en)
    open_context_via_workspace
    assert_selector ".sd-ai-context-studio__library-shortcut[data-count='2']"
    assert_equal "2", page.evaluate_script(
      "document.querySelector('.sd-ai-context-studio__saved-count').textContent"), wait: 10
    assert_selector ".sd-ai-context-board__row[data-mode='answer'] .sd-ai-context-board__state",
      text: "Apply required"
    assert_equal 0, AiUsageReservation.count
  end

  test "typed text switches to Beautify without removing the ordinary Send action" do
    open_room
    assert_selector ".composer-controls .sd-ai-answer-entry", visible: true
    assert_selector ".composer-controls .sd-quick-beautify-trigger", visible: false
    fill_in "chat-text", with: "Please clarify the Rails signup."
    assert_selector ".composer-controls .sd-quick-beautify-trigger", visible: true, wait: 10
    assert_selector ".composer-controls .sd-ai-answer-entry", visible: false
    within "form.message-composer" do
      find("button.composer-send").click
    end
    assert_selector ".sd-message", text: "Please clarify the Rails signup.", wait: 10
    assert_equal 2, @room.messages.count
    assert_equal false, @room.messages.order(:id).last.ai_assisted?
    assert_field "chat-text", with: ""
    assert_selector ".composer-controls .sd-ai-answer-entry", visible: true, wait: 10
  end

  test "existing smart replies switch is the single place to manage own context grant" do
    save_instruction
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      open_room
      find(".composer-controls .sd-ai-answer-entry").click
      assert_selector ".sd-ai-answer-readiness[data-state='consent']:not([hidden])",
        text: "grants", wait: 10
      assert_no_selector "#ai-room-settings[open]"
      click_button "Manage room consent"
      assert_selector "#ai-room-settings[open]", wait: 10
      assert_selector ".sd-ai-room-option--smart", wait: 10
      within ".sd-ai-room-option--smart" do
        find("button[data-ai-draft-target='smartReplyToggle']").click
        assert_selector "button[data-ai-draft-target='smartReplyToggle'][aria-checked='true']", wait: 10
      end
      assert AiRoomContextConsent.find_by!(room: @room, user: @alice).enabled?
      assert_nil AiRoomContextConsent.find_by(room: @room, user: @bob)
      assert_equal 1, @room.messages.count
    end
  end
  test "F2 mobile room instruction footer and template rails preserve draft and revision" do
    save_instruction
    page.current_window.resize_to(400, 793)
    login
    visit room_path(@room, ui_locale: :en)
    assert_selector ".composer-controls .sd-ai-answer-entry[aria-label^='AI Answer · '][data-state] .sd-icon", wait: 10
    find(".sd-g1-workspace-launch", visible: true).click
    find("#sd-mobile-workspace [data-workspace-tab='instructions']").click
    assert_selector "#ai-room-settings[open][data-view='instructions']", wait: 10
    assert_no_difference ["Message.count", "AiUsageReservation.count", "RoomAiInstructionRevision.count"] do
      assert_selector ".sd-room-ai-instructions__fold[open]", wait: 10
      find("[data-room-ai-instructions-target='historyToggle']").click
      assert_selector ".sd-room-ai-instructions__history-entry summary small", text: "Version 1", wait: 10
      find(".sd-room-ai-instructions__history-entry summary small", text: /\AVersion 1\z/).find(:xpath, "../..").find("summary").click
      assert_selector ".sd-room-ai-instructions__history-entry[open] .sd-room-ai-instructions__history-rail", wait: 10
      expected = [%w[save cancel_draft history], %w[copy_version apply_template_now rename_template]].map do |keys|
        keys.map { |key| I18n.t("ui.room_ai_instructions.#{key}", locale: :en) }
      end
      [320, 360, 390, 400, 430, 600].each do |width|
        page.current_window.resize_to(width, 793)
        rails = page.evaluate_script(<<~JS)
          (() => {
            const root = document.querySelector("#ai-room-settings")
            const footer = root.querySelector(".sd-room-ai-instructions__actions")
            const template = root.querySelector(".sd-room-ai-instructions__history-entry[open] .sd-room-ai-instructions__history-rail")
            return [footer, template].map(rail => {
              const all = [...rail.querySelectorAll(":scope > button")]
              const buttons = all.filter(b => !b.hidden)
              const rects = buttons.map(b => b.getBoundingClientRect())
              const css = getComputedStyle(rail)
              return {
                labels:buttons.map(b => b.getAttribute("aria-label")),
                row:css.display === "flex" && css.flexWrap === "nowrap" &&
                  Math.max(...rects.map(r => r.top)) - Math.min(...rects.map(r => r.top)) < 2,
                sizes:rects.every(r => r.width >= 43.5 && r.height >= 43.5),
                equalWidths:Math.max(...rects.map(r => r.width)) - Math.min(...rects.map(r => r.width)) <= 1,
                captions:buttons.every(b => {
                  const short = b.querySelector(".sd-mobile-action-caption")
                  const glyph = b.querySelector(".sd-icon")
                  return short?.textContent.trim() && short.getAttribute("aria-hidden") === "true" &&
                    getComputedStyle(short).display !== "none" &&
                    glyph.getBoundingClientRect().height > parseFloat(getComputedStyle(short).fontSize)
                }),
                hidden:all.filter(b => b.hidden).every(b => getComputedStyle(b).display === "none"),
                scroll:["auto","scroll"].includes(css.overflowX),
                railBounds:[rail.getBoundingClientRect().left,rail.getBoundingClientRect().right],
                rootBounds:[root.getBoundingClientRect().left,root.getBoundingClientRect().right],
                scrollWidth:document.documentElement.scrollWidth, viewport:innerWidth,
                contained:rail.getBoundingClientRect().left >= root.getBoundingClientRect().left - 1 &&
                  rail.getBoundingClientRect().right <= root.getBoundingClientRect().right + 1 &&
                  document.documentElement.scrollWidth <= window.innerWidth + 1
              }
            })
          })()
        JS
        assert_equal 2, rails.length
        rails.each_with_index do |rail, index|
          assert_equal expected[index], rail.fetch("labels")
          %w[row sizes equalWidths captions hidden scroll contained].each do |key|
            assert rail.fetch(key), "#{key} at #{width}: #{rail.inspect}"
          end
        end
        assert_selector "[data-room-ai-instructions-target='save']:disabled"
        assert_selector "[data-room-ai-instructions-target='conflict'][inert][aria-hidden='true']", visible: :all
      end
      storage_key = "turbo-chat:room-instruction-templates:v2:user:#{@alice.id}"
      before_storage = page.evaluate_script("localStorage.getItem(arguments[0])", storage_key)
      within ".sd-room-ai-instructions__history-entry[open]" do
        original_name = find(".sd-room-ai-instructions__history-name").text
        find(".sd-room-ai-instructions__rename-button").click
        assert_selector ".sd-room-ai-instructions__history-tools > input:not([hidden])"
        input = find(".sd-room-ai-instructions__history-tools > input")
        input.set("Rails signup scope — uncommitted name")
        input.send_keys(:escape)
        assert_selector ".sd-room-ai-instructions__history-tools > input[hidden]", visible: :all
        assert_selector ".sd-room-ai-instructions__rename-button:not([hidden])"
        assert_selector "button[aria-label='Save name'][hidden]", visible: :all
        assert_selector ".sd-room-ai-instructions__rename-button:focus"
        assert_equal original_name, find(".sd-room-ai-instructions__history-name").text
      end
      assert_selector "#ai-room-settings[open][data-view='instructions']"
      assert_selector ".sd-room-ai-instructions__history-entry[open]"
      assert_equal before_storage, page.evaluate_script("localStorage.getItem(arguments[0])", storage_key)
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "room instruction editing can be cancelled without changing the saved revision" do
    save_instruction
    page.current_window.resize_to(400, 793)
    login
    visit room_path(@room, ui_locale: :en)
    assert_selector ".sd-g1-workspace-launch", visible: true, wait: 10
    find(".sd-g1-workspace-launch", visible: true).click
    find("#sd-mobile-workspace [data-workspace-tab='instructions']").click
    assert_selector "#ai-room-settings[open][data-view='instructions']", wait: 10
    assert_selector ".sd-room-ai-instructions__fold[open]"
    # Activate the native disclosure with the keyboard, not a pointer aimed
    # at its changing mobile entrance geometry. Assert the actual open state.
    # The product schedule also reuses the disclosure styling, but is
    # not the actual versioned instruction editor.
    current = ".sd-room-ai-instructions__fold .sd-room-ai-instructions__current"
    unless has_css?("#{current}[open]", visible: :all, wait: 0)
      find("#{current} > summary", visible: true).send_keys(:space)
    end
    assert_selector "#{current}[open]", wait: 10
    assert_button "Edit saved version", wait: 10
    editor = "room-ai-instruction-text-#{@room.id}"
    revision = RoomAiInstructionRevision.where(room: @room).last
    storage_key = "turbo-chat:room-instruction-templates:v2:user:#{@alice.id}"
    before_storage = page.evaluate_script("localStorage.getItem(arguments[0])", storage_key)
    assert_no_difference ["Message.count", "AiUsageReservation.count", "RoomAiInstructionRevision.count"] do
      assert_button "Cancel editing", disabled: true
      click_button "Edit saved version"
      assert_field editor, with: revision.content
      assert_button "Save version", disabled: true
      click_button "Cancel editing"
      assert_field editor, with: ""
      assert_button "Cancel editing", disabled: true
      assert_no_selector "#sd-confirm-dialog[open]", visible: :all
      click_button "Edit saved version"
      draft = "Confirm Rails signup acceptance criteria before quoting. Preserve validation errors and do not promise an unapproved deadline."
      fill_in editor, with: draft
      click_button "Cancel editing"
      assert_selector "#sd-confirm-dialog[open]", wait: 10
      page.document.find("#sd-confirm-dialog[open] [data-confirm-cancel]").click
      assert_no_selector "#sd-confirm-dialog[open]", visible: :all
      assert_field editor, with: draft
      assert_selector "#ai-room-settings[open][data-view='instructions']"
      click_button "Cancel editing"
      assert_selector "#sd-confirm-dialog[open]", wait: 10
      page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
      assert_field editor, with: ""
      assert_button "Save version", disabled: true
      assert_button "Cancel editing", disabled: true
      assert_selector "##{editor}:focus"
      assert_selector "#ai-room-settings[open][data-view='instructions']"
      assert_selector ".sd-room-ai-instructions__revision", text: "Version 1"
      assert_equal revision.content, revision.reload.content
      assert_equal before_storage, page.evaluate_script("localStorage.getItem(arguments[0])", storage_key)
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "saved template can explicitly activate a new room instruction revision" do
    open_room
    find(".composer-controls .sd-ai-answer-entry").click
    assert_selector ".sd-ai-answer-readiness[data-state='goal']:not([hidden])", wait: 10
    click_button "Set room purpose"
    assert_selector "#ai-room-settings[open]", wait: 10
    within ".sd-room-ai-instructions" do
      fill_in "room-ai-instruction-text-#{@room.id}", with: "Clarify the first scope."
      click_button "Save version"
      assert_selector ".sd-room-ai-instructions__status",
        text: "Version saved for room members", wait: 10

      fill_in "room-ai-instruction-text-#{@room.id}", with: "Clarify the second scope."
      click_button "Save version"
      assert_selector ".sd-room-ai-instructions__revision", text: "Version 2", wait: 10

      click_button "Custom instruction templates"
      assert_selector ".sd-room-ai-instructions__history-entry", minimum: 2, wait: 10
      # The count can be satisfied by existing local templates before the
      # asynchronous room history is reconciled. Wait for the exact saved
      # version and verify its text rather than scanning an early snapshot.
      version_label = find(".sd-room-ai-instructions__history-entry summary small",
        text: /\AVersion 1\z/, wait: 10)
      entry = version_label.find(:xpath, "../..")
      assert_equal "Clarify the first scope.",
        entry.find("pre", visible: :all).text(:all).strip
      entry.find("summary").click
      entry.click_button "Apply to room now"
      assert_selector ".sd-room-ai-instructions__revision", text: "Version 3", wait: 10
    end
    assert_equal "Clarify the first scope.",
      RoomAiInstructionRevision.where(room: @room).order(:revision_number).last.content
    assert_equal 1, @room.messages.count
  end



  test "paid answer requires confirmation and review before a separate signed Send" do
    save_instruction
    grant_all
    fake = Object.new
    # A fake result exercises the full browser submission without network/fees.
    source_id = @room.messages.first.id
    paid_requests = []
    fake.define_singleton_method(:call) do |**opts|
      paid_requests << opts.slice(:request_id, :prepared_review_token)
      request = AiWorkspace::GenerationOrchestrator::Request.new(
        mode: "answer", actor: opts.fetch(:actor), room: opts.fetch(:room),
        draft_text: "", request_id: opts.fetch(:request_id),
        expected_goal_revision: 1, confirmed: "1",
        goal_source: "room_instructions")
      plan = AiWorkspace::GenerationOrchestrator.new.prepare(request: request)
      input = AiWorkspace::GenerationInputContract.build!(plan: plan, request: request)
      AiWorkspace::PreparedSpendReview.verify_answer!(token: opts.fetch(:prepared_review_token),
        actor: opts.fetch(:actor), room: opts.fetch(:room), compiled: input,
        request_id: request.request_id,
        personal_revision: AiWorkspace::PersonalEnablement.authorize!(actor: opts.fetch(:actor)).revision)
      AiWorkspace::AnswerGeneration::Result.new(
        text: "Please share the Rails validation log and expected form behavior.",
        model: "grok-4.3", cost_ticks: 20_000_000,
        source_ids: [source_id], goal_revision: 1,
        request_id: request.request_id, fingerprint: input.fingerprint)
    end

    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:new, -> { fake }) do
        open_room
        assert_selector ".sd-ai-answer-status", text: "ready for a one-shot generation", visible: :all
        before = @room.messages.count
        page.execute_script(<<~JS)
          window.__answerReviews = []
          const nativeFetch = window.fetch.bind(window)
          const form = document.querySelector(".msg-form")
          window.fetch = async (url, options) => {
            const response = await nativeFetch(url, options)
            if (String(url).includes(form.dataset.aiAnswerEntryPreviewUrlValue)) {
              window.__answerReviews.push(await response.clone().json())
            }
            return response
          }
        JS
        prepare_answer_from_entry
        assert_empty paid_requests
        assert_equal before, @room.messages.count
        assert_equal 0, AiUsageReservation.count
        assert_equal 1, page.evaluate_script("window.__answerReviews.length")
        first_review = page.evaluate_script("window.__answerReviews[0]")
        find(".composer-controls .sd-ai-answer-entry").click
        page.document.find("#sd-confirm-dialog[open] [data-confirm-cancel]").click
        assert_empty paid_requests
        assert_equal 1, page.evaluate_script("window.__answerReviews.length")
        find(".composer-controls .sd-ai-answer-entry").click
        page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
        assert_field "AI draft (editable before sending)",
          with: "Please share the Rails validation log and expected form behavior.", wait: 10
        assert_equal [{request_id: first_review.fetch("prepared_request_id"),
          prepared_review_token: first_review.fetch("prepared_review_token")}], paid_requests
        assert_equal 1, page.evaluate_script("window.__answerReviews.length")
        assert_selector ".sd-ai-answer-result[data-mode='candidate'][data-cost-usd='0.002000']"
        assert_no_selector ".sd-ai-answer-result[data-mode='candidate'] pre", visible: true
        assert_selector ".sd-ai-answer-composer:not([hidden]) .sd-ai-answer-send", visible: true
        assert_selector ".sd-ai-answer-composer:not([hidden]) .sd-ai-answer-candidate", visible: true
        assert_field "chat-text", with: ""
        assert_equal before, @room.messages.count
        fill_in "AI draft (editable before sending)",
          with: "Please share the Rails validation error and a reproducible example."
        click_button "Send this AI version"
        assert_selector ".sd-message",
          text: "Please share the Rails validation error and a reproducible example.", wait: 10
        assert_equal before + 1, @room.messages.count
        assert_equal true, @room.messages.order(:id).last.ai_assisted?
      end
    end
  end


  test "synthetic no-cost Answer requires explicit Send and stays labelled as a test" do
    save_instruction
    grant_all

    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        open_room
        assert_selector ".sd-ai-answer-status", text: "SYNTHETIC demo", visible: :all, wait: 10
        before = @room.messages.count
        prepare_answer_from_entry
        assert_equal before, @room.messages.count
        assert_equal 0, AiUsageReservation.count
        find(".composer-controls .sd-ai-answer-entry").click
        page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
        assert_field "Test draft (not an AI model answer; editable)",
          with: /СИНТЕТИЧЕСКИЙ ТЕСТ/, wait: 10
        assert_selector ".sd-ai-answer-result[data-mode='candidate'][data-cost-usd='0.000000']", wait: 10
        assert_no_selector ".sd-ai-answer-result[data-mode='candidate'] pre", visible: true
        assert_no_selector ".sd-ai-answer-result[data-mode='candidate'] .sd-ai-answer-result-head", visible: true
        assert_no_selector ".sd-ai-answer-regenerate", visible: :all
        assert_selector ".sd-ai-answer-result[data-mode='candidate'] .sd-ai-answer-composer:not([hidden])", wait: 10
        # Pixel-accurate twin: fields, two paper planes and top-edge resize
        # handles share X coordinates. The AI toolbar is confined LEFT of text.
        assert_selector ".sd-ai-answer-grip", visible: true
        layout = page.evaluate_script(<<~JS)
          (() => {
            const rect = selector => document.querySelector(selector).getBoundingClientRect()
            const ai = rect(".sd-ai-answer-candidate")
            const human = rect(".composer-controls #chat-text")
            const plane = rect(".sd-ai-answer-composer .sd-ai-answer-send")
            const native = rect(".composer-controls .composer-send")
            const aiGrip = rect(".sd-ai-answer-grip")
            const humanGrip = rect(".composer-controls .sd-quick-beautify-grip")
            return {aiLeft:ai.left, humanLeft:human.left,
              aiRight:ai.right, humanRight:human.right,
              planeLeft:plane.left, nativeLeft:native.left,
              planeRight:plane.right, nativeRight:native.right,
              aiGripCenter:aiGrip.left + aiGrip.width/2,
              humanGripCenter:humanGrip.left + humanGrip.width/2,
              planeHeight:plane.height, nativeHeight:native.height}
          })()
        JS
        assert_in_delta layout.fetch("humanLeft"), layout.fetch("aiLeft"), 1.0
        assert_in_delta layout.fetch("humanRight"), layout.fetch("aiRight"), 1.0
        assert_in_delta layout.fetch("nativeLeft"), layout.fetch("planeLeft"), 1.0
        assert_in_delta layout.fetch("nativeRight"), layout.fetch("planeRight"), 1.0
        # Chrome fractional layout occasionally differs by 1.00006px at device scale.
        assert_in_delta layout.fetch("nativeHeight"), layout.fetch("planeHeight"), 1.25
        assert_in_delta layout.fetch("humanGripCenter"), layout.fetch("aiGripCenter"), 1.0
        initial = page.evaluate_script(
          "document.querySelector('.sd-ai-answer-candidate').getBoundingClientRect().height")
        find(".sd-ai-answer-grip").send_keys(:arrow_up)
        assert_operator page.evaluate_script(
          "document.querySelector('.sd-ai-answer-candidate').getBoundingClientRect().height"), :>, initial
        assert_equal before, @room.messages.count
        assert_equal 0, AiUsageReservation.count
        assert_field "chat-text", with: ""
        # Both editors remain independent until the user selects an airplane.
        fill_in "chat-text", with: "Human alternative, do not send."
        assert_field "Test draft (not an AI model answer; editable)",
          with: /СИНТЕТИЧЕСКИЙ ТЕСТ/
        assert_field "chat-text", with: "Human alternative, do not send."
        assert_selector ".sd-ai-answer-composer .sd-ai-answer-send", visible: true
        click_button "Send test answer"
        assert_selector ".sd-message", text: "СИНТЕТИЧЕСКИЙ ТЕСТ", wait: 10
        assert_equal before + 1, @room.messages.count
        assert_equal true, @room.messages.order(:id).last.ai_assisted?
        assert_equal 0, AiUsageReservation.count
      end
    end
  end

  test "temporary Answer choices use free preview and synthetic receipt without persisting or leaking to Beautify" do
    save_instruction
    grant_all
    active = AiRoomWritingPreference.create!(user: @alice, room: @room,
      profile_id: "business", writing_style: "professional_client_reply", language: "en", tone: "professional")
    custom = AiRoomCustomWritingPreference.create!(user: @alice, room: @room,
      writing_style: "technical_summary", language: "hy", tone: "technical")
    before = [active.attributes, custom.attributes]
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        open_room
        open_plan_via_workspace
        assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
        find(".sd-ai-plan-one-shot[data-request-mode='answer'] > summary").click
        [320, 360, 390, 400, 430, 600].each do |width|
          page.current_window.resize_to(width, 793)
          rail = page.evaluate_script(<<~JS)
            (() => {
              const root = document.querySelector("#sd-ai-effective-plan")
              const rail = root.querySelector(".sd-ai-plan-one-shot__actions")
              const buttons = [...rail.querySelectorAll(":scope > button")]
              const rects = buttons.map(b => b.getBoundingClientRect())
              const css = getComputedStyle(rail)
              return {
                labels:buttons.map(b => b.getAttribute("aria-label")),
                row:css.display === "flex" && css.flexWrap === "nowrap" &&
                  Math.abs(rects[0].top - rects[1].top) < 2,
                hits:rects.every(r => r.width >= 43.5 && r.height >= 43.5),
                glyphs:buttons.every(b => {
                  const caption = b.querySelector(".sd-mobile-action-caption")
                  return caption?.textContent.trim() && caption.getAttribute("aria-hidden") === "true" &&
                    getComputedStyle(caption).display !== "none" &&
                    getComputedStyle(b.querySelector(".sd-mobile-action-full")).display === "none" &&
                    b.querySelector(".sd-icon").getBoundingClientRect().height > parseFloat(getComputedStyle(caption).fontSize)
                }),
                contained:rail.getBoundingClientRect().right <= root.getBoundingClientRect().right + 1 &&
                  document.documentElement.scrollWidth <= innerWidth + 1,
                scroll:["auto","scroll"].includes(css.overflowX)
              }
            })()
          JS
          assert_equal ["Apply temporary choices", "Use saved settings"], rail.fetch("labels")
          %w[row hits glyphs contained scroll].each do |key|
            assert rail.fetch(key), "#{key} at #{width}: #{rail.inspect}"
          end
        end
        page.current_window.resize_to(1400, 1000)
        {"writing_style" => "Concise", "language" => "Russian", "tone" => "Warm"}.each do |key, label|
          find("#sd-next-answer-#{key} + .sd-ui-select .sd-ui-select__trigger").click
          find("#sd-next-answer-#{key} + .sd-ui-select .sd-ui-select__option", text: label, exact_text: true).click
        end
        click_button "Apply temporary choices"
        assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
        within ".sd-ai-effective-plan__body" do
          assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "Concise"
          assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "Russian"
          assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "Warm"
        end
        assert_equal before, [active.reload.attributes, custom.reload.attributes]
        assert_equal 0, AiUsageReservation.count
        assert_equal 1, @room.messages.count
        find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click
        find(".composer-controls .sd-ai-answer-entry").click
        page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
        assert_selector ".sd-ai-answer-result[data-mode='candidate'][data-cost-usd='0.000000']", wait: 10
        find(".sd-ai-answer-settings").click
        assert_selector "[data-answer-generation-field=writing_language]", text: /Russian|ru/
        assert_button "Send test answer", disabled: false
        assert_equal before, [active.reload.attributes, custom.reload.attributes]
        fill_in "chat-text", with: "A separate human draft."
        open_plan_via_workspace
        assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
        assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "Professional Client Reply"
        assert_no_selector ".sd-ai-plan-one-shot[data-request-mode='answer']", visible: :all
        find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click
        find(".sd-ai-answer-discard").click
        fill_in "chat-text", with: ""
        open_plan_via_workspace
        assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
        assert_selector ".sd-ai-plan-card--violet .sd-ai-plan-pair__value", text: "English"
        assert_selector ".sd-ai-plan-one-shot[data-request-mode='answer']:not([open])"
        assert_equal before, [active.reload.attributes, custom.reload.attributes]
        assert_equal 1, @room.messages.count
        assert_equal 0, AiUsageReservation.count
      end
    end
  end

  test "A4 Answer confirmation cannot spend an expired review and requires a fresh explicit review" do
    save_instruction
    grant_all
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        open_room
        page.execute_script(<<~JS)
          const form = document.querySelector(".msg-form")
          const nativeFetch = window.fetch.bind(window)
          window.__a4ExpiryReviews = []
          window.__a4ExpiryDispatches = 0
          window.__a4RealNow = Date.now
          window.fetch = async (url, options) => {
            if (String(url) === form.dataset.aiAnswerEntryGenerateUrlValue) {
              window.__a4ExpiryDispatches++
              return new Response("{}", {status: 409})
            }
            const response = await nativeFetch(url, options)
            if (String(url) === form.dataset.aiAnswerEntryPreviewUrlValue && options?.method === "POST") {
              const review = await response.clone().json()
              if (response.ok) window.__a4ExpiryReviews.push(review.prepared_request_id)
            }
            return response
          }
        JS
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          prepare_answer_from_entry
          assert_equal 1, page.evaluate_script("window.__a4ExpiryReviews.length")
          find(".composer-controls .sd-ai-answer-entry").click
          assert_selector "#sd-confirm-dialog[open] [data-confirm-accept]"
          # Move only the client clock past its nine-minute review window.
          # Real server expiration is independently covered in service tests.
          page.execute_script("Date.now = () => window.__a4RealNow() + 541000")
          page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
          assert_no_selector "#sd-confirm-dialog[open]", visible: :all
          assert_equal 0, page.evaluate_script("window.__a4ExpiryDispatches")
          assert_no_selector ".sd-ai-answer-result[data-mode='candidate']:not([hidden])"
          assert_field "chat-text", with: ""

          # The next explicit click prepares a new free receipt, not a dispatch.
          find(".composer-controls .sd-ai-answer-entry").click
          assert_selector ".sd-ai-effective-plan__status", text: "Prepared locally", wait: 10
          assert_selector "html", visible: :all, wait: 10 do
            page.evaluate_script("window.__a4ExpiryReviews.length === 2")
          end
          assert page.evaluate_script("window.__a4ExpiryReviews.every(Boolean) && new Set(window.__a4ExpiryReviews).size === 2")
          assert_no_selector "#sd-confirm-dialog[open]", visible: :all
          assert_equal 0, page.evaluate_script("window.__a4ExpiryDispatches")
          find(".composer-controls .sd-ai-answer-entry").click
          page.document.find("#sd-confirm-dialog[open] [data-confirm-cancel]").click
          assert_no_selector "#sd-confirm-dialog[open]", visible: :all
          assert_equal 0, page.evaluate_script("window.__a4ExpiryDispatches")
          assert_field "chat-text", with: ""
        end
      ensure
        page.execute_script("if (window.__a4RealNow) Date.now = window.__a4RealNow")
      end
    end
  end

  test "Answer review is invalidated by a settings change even after closing the Plan" do
    save_instruction
    grant_all
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        open_room
        prepare_answer_from_entry
        find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click
        page.execute_script(<<~JS)
          document.querySelector(".msg-form").dispatchEvent(
            new CustomEvent("ai-draft:preferences-saved", {bubbles:true}))
        JS
        prepare_answer_from_entry
        assert_equal 1, @room.messages.count
        assert_equal 0, AiUsageReservation.count
        assert_field "chat-text", with: ""
      end
    end
  end

  test "completed Answer inspector stays read-only and stale settings require discard" do
    save_instruction
    grant_all
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        open_room
        prepare_answer_from_entry
        find(".composer-controls .sd-ai-answer-entry").click
        page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
        assert_selector ".sd-ai-answer-result[data-mode='candidate']", wait: 10
        assert_no_selector ".sd-ai-answer-regenerate", visible: :all
        find(".sd-ai-answer-settings").click
        assert_selector "#answer-generation-inspector:not([hidden])"
        assert_selector "[data-answer-generation-field=model]", text: "synthetic-local-no-ai"
        assert_selector "[data-answer-generation-field=synthetic]", text: "Yes"
        assert_selector "[data-answer-generation-field=goal_revision]", text: "1"
        assert_no_selector "#answer-generation-inspector select", visible: :all
        assert_no_selector "#ai-room-settings[open]"
        assert_button "Send test answer", disabled: false
        page.execute_script(<<~JS)
          document.querySelector(".msg-form").dispatchEvent(
            new CustomEvent("ai-draft:preferences-saved", {bubbles:true}))
        JS
        assert_button "Send test answer", disabled: true
        assert_selector ".sd-ai-answer-stale-notice", visible: true
        assert_selector "[data-answer-generation-field=goal_revision]", text: "1"
        assert_no_selector ".sd-ai-answer-regenerate", visible: :all
        assert_equal 1, @room.messages.count
        assert_equal 0, AiUsageReservation.count
        find(".sd-ai-answer-discard").click
        assert_selector "#answer-generation-inspector[hidden]", visible: :all
        assert_no_selector ".sd-ai-answer-result[data-mode='candidate']:not([hidden])"
      end
    end
  end

  test "Context Studio history blocks are free paginated review and clear on permission change and close" do
    save_instruction
    grant_all
    8.times do |i|
      @room.messages.create!(user: @bob, body: "Checkout milestone #{i}: no confirmed deadline.")
    end
    newest = @room.messages.order(:id).last
    open_room
    assert_selector "[data-inbox-sync-connected='true']", wait: 15
    open_context_via_workspace
    open_message_selection
    assert_selector ".sd-ai-context-message__switch", count: 9, wait: 10
    assert_no_selector "[data-ai-context-studio-target='summaryList'] article"
    within "#sd-ai-context-studio" do
      click_button "History blocks"
      within ".sd-ai-context-summary" do
        assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 1/2", wait: 10
        assert_selector "article", count: 8
        assert_selector "a[href='#{room_path(@room, focus: @room.messages.order(:id).first.id)}'][target='_blank']"
        assert_selector "#sd-ai-context-summary-policy.visually-hidden", visible: :all
        assert_no_selector "p.sd-ai-context-studio__hint", text: I18n.t("ui.ai_context_studio.summaryScope")
        assert_button "Previous block", disabled: true
        assert_selector "button[data-ai-context-studio-target='summaryPrevious'] svg.sd-icon[aria-hidden='true']"
        assert_selector "button[data-ai-context-studio-target='summaryNext'] svg.sd-icon[aria-hidden='true']"
        click_button "Next block"
        assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 2/2", wait: 10
        assert_selector "article", count: 1
        assert_text newest.body
        assert_button "Next block", disabled: true
        click_button "Previous block"
        assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 1/2", wait: 10
      end
      assert_selector "[data-ai-context-studio-target='list'] .sd-ai-context-message__switch", count: 9
    end
    assert_equal 0, AiUsageReservation.count
    assert_equal 9, @room.messages.count
    @room.messages.order(:id).last.update_columns(body: "Checkout scope changed; no deadline.")
    within ".sd-ai-context-summary" do
      click_button "Next block"
      assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Review unavailable or expired", wait: 10
      assert_no_selector "article"
      click_button "Reload review"
      assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 1/2", wait: 10
    end
    # Consent revoke already broadcasts a real account-scoped invalidation.
    # Do not inject a duplicate event that can race with reopening the fold.
    # Observe real input, invalidation and response timing without changing
    # dispatch, requests, waits or the permission assertions below.
    page.execute_script(<<~JS)
      (() => {
        const section = document.querySelector(".sd-ai-context-summary")
        const toggle = section.querySelector("[data-ai-context-studio-target='summaryToggle']")
        const root = section.closest("[data-controller~='ai-context-studio']")
        const started = performance.now()
        const events = []
        const abort = new AbortController()
        const record = (kind, detail = {}) => {
          if (events.length >= 120) events.shift()
          const r = toggle.getBoundingClientRect()
          events.push({ms: Math.round(performance.now()-started), kind,
            open: section.dataset.open, expanded: toggle.getAttribute("aria-expanded"),
            rect: [r.left,r.top,r.width,r.height].map(Math.round), ...detail})
        }
        const options = {capture:true, signal:abort.signal}
        for (const kind of ["pointerdown", "pointerup", "click"]) {
          document.addEventListener(kind, event => record(kind, {
            hit: toggle.contains(event.target),
            x: event.clientX, y: event.clientY
          }), options)
        }
        document.addEventListener("ai-room-context:updated", event => record("invalidation", {
          origin: event.detail?.origin === "realtime" ? "realtime" : "other",
          recovery: event.detail?.recovery === true
        }), options)
        const observer = new MutationObserver(records => {
          for (const change of records) record("state", {previous:change.oldValue})
        })
        observer.observe(section, {attributes:true, attributeFilter:["data-open"], attributeOldValue:true})
        const endpoint = name => {
          const value = root?.getAttribute("data-ai-context-studio-" + name + "-value")
          return value ? new URL(value, location.origin).pathname : null
        }
        const inventory = endpoint("url"), summary = endpoint("summary-url")
        window.__qaHistoryTrace = {
          read: () => ({events, resources:performance.getEntriesByType("resource")
            .filter(entry => entry.startTime>=started)
            .map(entry => {
              const path = new URL(entry.name).pathname
              return {kind:path===summary?"summary":path===inventory?"inventory":null,
                start:Math.round(entry.startTime-started),
                duration:Math.round(entry.duration), status:entry.responseStatus??null}
            }).filter(entry => entry.kind).slice(-30),
            final:{open:section.dataset.open, inert:section.querySelector("[data-ai-context-studio-target='summaryPanel']").inert,
              articles:section.querySelectorAll("article").length,
              statusPresent:Boolean(section.querySelector("[data-ai-context-studio-target='summaryStatus']").textContent.trim())}}),
          stop: () => {abort.abort(); observer.disconnect()}
        }
        record("start")
      })()
      document.documentElement.removeAttribute("data-qa-history-revoked")
      document.addEventListener("ai-room-context:updated", event => {
        if (event.detail?.origin === "realtime" && !event.detail.recovery)
          document.documentElement.dataset.qaHistoryRevoked = "true"
      })
    JS
    begin
      AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
      assert_selector "html[data-qa-history-revoked='true']", visible: :all, wait: 15
      assert_selector ".sd-ai-context-summary[data-open='false']", visible: :all
      assert_no_selector "[data-ai-context-studio-target='summaryList'] article", visible: :all
      click_button "History blocks"
      within ".sd-ai-context-summary" do
        assert_text "No eligible messages.", wait: 10
        assert_no_selector "article"
      end
    rescue Minitest::Assertion, Capybara::ElementNotFound
      begin
        warn "HISTORY_REOPEN_TRACE=#{page.evaluate_script('window.__qaHistoryTrace.read()').to_json}"
      rescue StandardError => trace_error
        warn "HISTORY_REOPEN_TRACE unavailable: #{trace_error.class}"
      end
      raise
    ensure
      page.execute_script("window.__qaHistoryTrace?.stop(); delete window.__qaHistoryTrace")
    end
    find(".sd-ai-context-studio__close").click
    assert_no_selector "#sd-ai-context-studio[open]", visible: :all
    assert_no_selector "[data-ai-context-studio-target='summaryList'] article", visible: :all
    assert_equal 0, AiUsageReservation.count
    assert_equal 9, @room.messages.count
  end
  test "A4 realtime invalidation cancels Knowledge confirmation without a write and permits fresh explicit review" do
    save_instruction
    grant_all
    own = AiWorkspace::KnowledgeAssets.new.create!(room: @room, actor: @alice,
      text: "Staging quantity validation only; production and budget remain unapproved.")
    revision = own.lock_version
    row = "[data-knowledge-id='#{own.id}']"
    open_room
    open_context_via_workspace
    click_button "Knowledge"
    assert_selector "#{row} .sd-ai-knowledge__state[data-state=private]", wait: 10
    page.execute_script(<<~JS)
      window.__a4ShareRequests = 0
      const nativeFetch = window.fetch.bind(window)
      window.fetch = (url, options) => {
        if (String(url).endsWith("/#{own.id}/share") && options?.method === "POST")
          window.__a4ShareRequests++
        return nativeFetch(url, options)
      }
    JS
    assert_no_difference ["Message.count", "AiUsageReservation.count", "AiKnowledgeAsset.count"] do
      find(row).click_button "Share knowledge"
      assert_selector "#sd-confirm-dialog[open] [data-confirm-accept]", wait: 10
      # Controlled delivery of an account-context signal, not a claim about
      # actual Cable timing. No permission or revision is changed here.
      page.execute_script(<<~JS)
        document.dispatchEvent(new CustomEvent("ai-room-context:updated",
          {detail: {origin: "realtime", recovery: false}}))
      JS
      assert_no_selector "#sd-confirm-dialog[open]", visible: :all
      assert_selector "#{row} .sd-ai-knowledge__state[data-state=private]", wait: 10
      assert_equal revision, own.reload.lock_version
      assert_nil own.shared_membership_id
      assert_equal 0, page.evaluate_script("window.__a4ShareRequests")
      # A second user gesture must open a fresh confirmation, not resume
      # or approve the earlier operation. Cancel remains an explicit no-op.
      find(row).click_button "Share knowledge"
      assert_selector "#sd-confirm-dialog[open] [data-confirm-accept]", wait: 10
      page.document.find("#sd-confirm-dialog[open] [data-confirm-cancel]").click
      assert_no_selector "#sd-confirm-dialog[open]", visible: :all
      assert_equal 0, page.evaluate_script("window.__a4ShareRequests")
      assert_equal revision, own.reload.lock_version
      assert_nil own.shared_membership_id
    end
  end

  test "A4 History blocks ignore an old authorized response after revoke and explicit reopen" do
    save_instruction
    grant_all
    old_body = @room.messages.first.body
    open_room
    open_context_via_workspace
    open_message_selection
    assert_selector ".sd-ai-context-message__switch", count: 1, wait: 10
    assert_selector ".sd-ai-member-chip.is-on", text: @bob.chat_label, visible: :all, wait: 10
    page.execute_script(<<~JS)
      const studio = document.querySelector("[data-ai-context-studio-summary-url-value]")
      // Controlled race only: leave the real Cable/poll regression separate.
      // Hold the periodic read until the explicit post-revoke reopen below,
      // then use the actual canonical GET/consent-signature producer.
      const draft = window.Stimulus.getControllerForElementAndIdentifier(studio, "ai-draft")
      clearInterval(draft.consentTimer)
      document.addEventListener("ai-room-context:updated", event => {
        if (event.detail?.origin === "consent-status")
          document.documentElement.dataset.qaA4ConsentStatus = "true"
      })
      const target = new URL(studio.dataset.aiContextStudioSummaryUrlValue, location.origin).href
      const nativeFetch = window.fetch.bind(window)
      let capture = true
      const panel = studio.querySelector("[data-ai-context-studio-target='summarySection']")
      const trace = window.__a4HistoryReopenTrace = []
      const record = (kind, detail = {}) => {
        if (trace.length >= 50) return
        const controller = window.Stimulus.getControllerForElementAndIdentifier(studio, "ai-context-studio")
        trace.push({kind, ...detail, open: panel?.dataset.open,
          serial: controller?.summarySerial, loading: controller?.summaryLoading,
          reopen: controller?.summaryReopenAfterRealtime})
      }
      document.addEventListener("ai-room-context:updated", event => record("context", {
        origin: event.detail?.origin || null, recovery: !!event.detail?.recovery
      }))
      if (panel) new MutationObserver(() => record("panel")).observe(panel, {
        attributes: true, attributeFilter: ["data-open"]
      })
      window.fetch = async (url, options) => {
        if (new URL(url, location.origin).href !== target) return nativeFetch(url, options)
        if (!capture) {
          record("fresh_request")
          const pending = nativeFetch(url, options)
          pending.then(response => record("fresh_response", {status: response.status}),
            error => record("fresh_error", {name: error.name}))
          return pending
        }
        capture = false
        record("held_request")
        // Capture the real authorized response before invalidation, then
        // deliberately deliver its body after the controller aborts it.
        const response = await nativeFetch(url, options)
        const data = await response.json()
        return new Promise(resolve => {
          window.__a4ReleaseHistory = () => resolve({
            ok: response.ok,
            json: () => {
              setTimeout(() => { document.documentElement.dataset.qaA4Delivered = "true" }, 0)
              return Promise.resolve(data)
            }
          })
          document.documentElement.dataset.qaA4Held = response.ok ? "true" : "failed"
        })
      }
    JS
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      click_button "History blocks"
      assert_selector "html[data-qa-a4-held='true']", visible: :all, wait: 10
      # Isolate the exact event ordering from asynchronous Cable delivery.
      # The existing permission-change test separately exercises real Cable.
      consent = AiRoomContextConsent.find_by!(room: @room, user: @bob)
      consent.update_columns(granted_at: nil, revoked_at: Time.current)
      assert_not consent.reload.enabled?
      page.execute_script(<<~JS)
        document.dispatchEvent(new CustomEvent("ai-room-context:updated",
          {detail: {origin: "realtime", recovery: false}}))
      JS
      assert_selector ".sd-ai-context-summary[data-open='false']", visible: :all
      assert_no_selector "[data-ai-context-studio-target='summaryList'] article", visible: :all
      click_button "History blocks"
      begin
        within ".sd-ai-context-summary" do
          assert_text "No eligible messages.", wait: 10
          assert_no_selector "article", visible: :all
        end
      rescue Minitest::Assertion
        begin
          trace = page.evaluate_script("window.__a4HistoryReopenTrace")
          warn "A4_HISTORY_REOPEN_DIAGNOSTIC #{JSON.generate(trace)}"
        rescue StandardError => error
          warn "A4_HISTORY_REOPEN_DIAGNOSTIC_UNAVAILABLE #{error.class}"
        end
        raise
      end
      page.execute_script(<<~JS)
        const root = document.querySelector("[data-ai-context-studio-summary-url-value]")
        void window.Stimulus.getControllerForElementAndIdentifier(root, "ai-draft").loadSmartReplyStatus()
      JS
      assert_selector "html[data-qa-a4-consent-status='true']", visible: :all, wait: 10
      assert_selector ".sd-ai-context-summary[data-open='true']"
      within ".sd-ai-context-summary" do
        assert_text "No eligible messages.", wait: 10
        assert_no_selector "article", visible: :all
      end
      page.execute_script("window.__a4ReleaseHistory()")
      assert_selector "html[data-qa-a4-delivered='true']", visible: :all, wait: 10
      within ".sd-ai-context-summary" do
        assert_text "No eligible messages."
        assert_no_selector "article", visible: :all
        assert_no_text old_body
      end
      assert_field "chat-text", with: ""
    end
  end

  test "History blocks select exact older sources across pages and require canonical review before synthetic Answer" do
    save_instruction
    grant_all
    older = @room.messages.first
    16.times do |i|
      @room.messages.create!(user: @bob, body: "Weather forecast discussion checkpoint #{i}.")
    end
    recent = @room.messages.create!(user: @bob, body: "Checkout scope requires confirmed validation evidence.")
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        open_room
        open_context_via_workspace
        open_message_selection
        assert_selector "[data-ai-context-studio-target='list'] .sd-ai-context-message__switch", minimum: 1, wait: 10
        click_button "History blocks"
        within ".sd-ai-context-summary" do
          assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 1/3", wait: 10
          find(".sd-ai-context-message__solo[data-id='#{older.id}']").click
          assert_selector ".sd-ai-context-message__switch[data-id='#{older.id}'][aria-checked='true']"
          click_button "Next block"
          assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 2/3", wait: 10
          click_button "Next block"
          assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 3/3", wait: 10
          find(".sd-ai-context-message__switch[data-id='#{recent.id}']").click
          assert_selector ".sd-ai-context-message__switch[data-id='#{recent.id}'][aria-checked='true']"
        end
        click_button "Apply selection"
        assert_selector "[data-ai-context-studio-target='notice']", text: "Applied to AI Answer", wait: 10
        assert_selector "[data-ai-context-studio-target=apply][data-apply-feedback=success]", wait: 2
        assert_equal 0, AiUsageReservation.count
        assert_equal 18, @room.messages.count
        find(".sd-ai-context-studio__close").click
        prepare_answer_from_entry
        within "[data-plan-reviewed-sources]" do
          assert_selector ".sd-ai-plan-source", count: 2, visible: :all
          assert_selector ".sd-ai-plan-source[data-source-ref='M#{older.id}'][open] .sd-ai-plan-source__exact",
            text: older.body, exact_text: true
          assert_selector ".sd-ai-plan-source[data-source-ref='M#{recent.id}'][open] .sd-ai-plan-source__exact",
            text: recent.body, exact_text: true
          assert_selector ".sd-ai-plan-source--target[data-source-ref='M#{recent.id}']"
          assert_no_text "Weather forecast discussion checkpoint"
          assert_no_selector "input, select", visible: :all
        end
        assert_equal 0, AiUsageReservation.count
        find(".composer-controls .sd-ai-answer-entry").click
        page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
        assert_selector ".sd-ai-answer-result[data-mode='candidate']", wait: 10
        assert_equal 0, AiUsageReservation.count
        assert_equal 18, @room.messages.count
        assert_field "chat-text", with: ""
        assert_no_selector "[data-plan-reviewed-sources]", visible: :all
      end
    end
  end

  test "multiple long Knowledge cards disclose exact text without changing selection or data" do
    save_instruction
    grant_all
    service = AiWorkspace::KnowledgeAssets.new
    original = Array.new(6, "Staging diagnostic only; production and budget remain unapproved.").join("\n")
    first = service.create!(room: @room, actor: @alice, text: original)
    second = service.create!(room: @room, actor: @alice, text: "Separate reference:\n" + original)
    open_room
    open_context_via_workspace
    assert_no_difference ["Message.count", "AiUsageReservation.count", "AiKnowledgeAsset.count"] do
      within ".sd-ai-knowledge" do
        click_button "Knowledge"
        assert_selector ".sd-ai-knowledge__disclosure[aria-expanded='false']", count: 2, wait: 10
        assert_selector ".sd-ai-knowledge__excerpt", count: 2
        row = "[data-knowledge-id='#{first.id}']"
        other = "[data-knowledge-id='#{second.id}']"
        assert_selector "#{row} .sd-ai-context-studio__reveal[inert][aria-hidden='true']", visible: :all
        assert_selector "#{row} > footer button", count: 3
        assert_no_selector "#{row} [data-select-knowledge]"
        assert_button "Apply Answer knowledge", disabled: true
        find("#{row} .sd-ai-knowledge__disclosure").click
        assert_selector "#{row} .sd-ai-knowledge__disclosure[aria-expanded='true']" do |node|
          page.evaluate_script("getComputedStyle(arguments[0]).backgroundColor === 'rgba(0, 0, 0, 0)'", node.native)
        end
        assert_selector "#{row} .sd-ai-context-studio__reveal[aria-hidden='false']:not([inert])"
        assert_equal original, page.evaluate_script("document.querySelector(#{("#{row} .sd-ai-context-studio__reveal-inner p").to_json}).textContent")
        assert_selector "#{other} .sd-ai-knowledge__disclosure[aria-expanded='false']"
        find("#{row} .sd-ai-knowledge__disclosure").send_keys(:space)
        assert_selector "#{row} .sd-ai-knowledge__disclosure[aria-expanded='false']"
        assert_selector "#{row} .sd-ai-context-studio__reveal[inert]", visible: :all
      end
    end
    assert_equal original, first.reload.body
    assert_nil first.shared_membership_id
    assert_nil second.reload.shared_membership_id
  end

  test "F2 mobile Knowledge and workspace action rails stay one row with full names" do
    save_instruction
    grant_all
    own = AiWorkspace::KnowledgeAssets.new.create!(room: @room, actor: @alice,
      text: "Staging quantity and coupon validation only. Price and production deployment remain unapproved.")
    page.current_window.resize_to(400, 793)
    # The shared desktop helper requires a visible text label; mobile
    # intentionally hides that span while retaining the full accessible name.
    login
    visit room_path(@room, ui_locale: :en)
    # render() appends actual readiness to the accessible name. Test the
    # dynamic contract rather than the transient server-rendered label.
    assert_selector ".composer-controls .sd-ai-answer-entry[aria-label^='AI Answer · '][data-state] .sd-icon", wait: 10
    label = find(".composer-controls .sd-ai-answer-entry")["aria-label"]
    assert_match(/\AAI Answer · \S/, label)
    assert_equal "answer", page.evaluate_script("document.querySelector('.msg-form').dataset.aiComposerMode")
    assert_no_selector ".sd-ai-conversation-goal", visible: :all
    assert_no_selector ".sd-ai-answer-consent", visible: :all
    open_context_via_workspace
    within ".sd-ai-knowledge" do
      click_button "Knowledge"
      assert_selector "[data-knowledge-id='#{own.id}']", text: own.body, wait: 10
    end
    assert_no_difference ["Message.count", "AiUsageReservation.count", "AiKnowledgeAsset.count"] do
      [320, 360, 400, 430, 600].each do |width|
        page.current_window.resize_to(width, 793)
        assert_selector "#sd-ai-context-studio[open] .sd-workspace-tabs"
        metrics = page.evaluate_script(<<~JS)
          (() => {
            const root = document.querySelector("#sd-ai-context-studio")
            return [...root.querySelectorAll(".sd-workspace-tabs, .sd-ai-knowledge__toolbar, .sd-ai-knowledge__selection > .sd-ai-context-saved__actions, .sd-ai-knowledge__row-actions, .sd-ai-context-studio__footer-actions")].map(rail => {
              const buttons = [...rail.querySelectorAll(":scope > button")]
              const rects = buttons.map(b => b.getBoundingClientRect())
              const css = getComputedStyle(rail)
              const footer = rail.matches(".sd-ai-context-studio__footer-actions")
              const layout = footer ? css.display === "grid" :
                css.display === "flex" && css.flexWrap === "nowrap"
              return { count:buttons.length, kind:rail.className,
                row:layout &&
                  Math.max(...rects.map(r => r.top)) - Math.min(...rects.map(r => r.top)) < 2,
                sizes:rects.every(r => r.width >= 43.5 && r.height >= 43.5),
                captions:buttons.every(b => {
                  const short = b.querySelector(".sd-mobile-action-caption")
                  const long = b.querySelector(".sd-mobile-action-full")
                  return b.getAttribute("aria-label")?.trim() && short?.textContent.trim() &&
                    getComputedStyle(short).display !== "none" && getComputedStyle(long).display === "none" &&
                    b.querySelector(".sd-icon").getBoundingClientRect().height > parseFloat(getComputedStyle(short).fontSize)
                }),
                scroll:["auto","scroll"].includes(css.overflowX),
                contained:rail.getBoundingClientRect().right <= root.getBoundingClientRect().right + 1
              }
            })
          })()
        JS
        assert_equal 5, metrics.length
        metrics.each do |rail|
          assert_operator rail.fetch("count"), :>=, 2
          %w[row sizes captions scroll contained].each do |key|
            assert rail.fetch(key), "#{key} at #{width}: #{rail.inspect}"
          end
        end
        assert_field "chat-text", with: ""
      end
      # The visible short caption differs from the full accessible name.
      # Use the actual named button, independent of Capybara aria-label lookup.
      find("[data-knowledge-id='#{own.id}']").find("button[aria-label='Delete knowledge']").click
      assert_selector "#sd-confirm-dialog[open]"
      page.document.find("#sd-confirm-dialog[open] [data-confirm-cancel]").click
      assert_no_selector "#sd-confirm-dialog[open]", visible: :all
      assert_equal 0, own.reload.lock_version
      assert_nil own.shared_membership_id
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "F2 mobile History and saved instruction actions preserve labels and boundaries" do
    save_instruction
    grant_all
    8.times do |i|
      @room.messages.create!(user: @bob, body: "Checkout staging milestone #{i}: delivery not agreed.")
    end
    page.current_window.resize_to(400, 793)
    login
    visit room_path(@room, ui_locale: :en)
    assert_selector ".composer-controls .sd-ai-answer-entry[aria-label^='AI Answer · '][data-state] .sd-icon", wait: 10
    open_context_via_workspace
    assert_no_difference ["Message.count", "AiUsageReservation.count", "RoomAiInstructionRevision.count"] do
      find("[data-ai-context-studio-target='summaryToggle']").click
      assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 1/2", wait: 10
      find("[data-ai-context-studio-target='instructionToggle']").click
      assert_selector "[data-ai-context-studio-target='instructionText']", text: "Clarify scope before agreeing to work", wait: 10
      expected = [
        %w[summaryPrevious summaryNext summaryRetry],
        %w[instructionApply instructionClear instructionRetry]
      ]
      full_labels = [
        %w[ui.ai_context_studio.summaryPrevious ui.ai_context_studio.summaryNext ui.ai_context_studio.summaryRetry],
        %w[ui.ai_generation_preview.instructionsInclude ui.ai_generation_preview.instructionsClear ui.ai_context_studio.instructionRetry]
      ].map { |keys| keys.map { |key| I18n.t(key, locale: :en) } }
      [320, 360, 390, 400, 430, 600].each do |width|
        page.current_window.resize_to(width, 793)
        assert_selector "#sd-ai-context-studio[open]"
        rails = page.evaluate_script(<<~JS)
          (() => {
            const root = document.querySelector("#sd-ai-context-studio")
            return [...root.querySelectorAll(".sd-ai-context-summary .sd-ai-context-saved__actions, .sd-ai-context-instructions .sd-ai-context-saved__actions")].map(rail => {
              const all = [...rail.querySelectorAll(":scope > button")]
              const buttons = all.filter(b => !b.hidden)
              const rects = buttons.map(b => b.getBoundingClientRect())
              const css = getComputedStyle(rail)
              return {
                targets:all.map(b => b.dataset.aiContextStudioTarget),
                labels:all.map(b => b.getAttribute("aria-label")),
                hidden:all.filter(b => b.hidden).every(b => getComputedStyle(b).display === "none"),
                count:buttons.length,
                row:css.display === "flex" && css.flexWrap === "nowrap" &&
                  Math.max(...rects.map(r => r.top)) - Math.min(...rects.map(r => r.top)) < 2,
                sizes:rects.every(r => r.width >= 43.5 && r.height >= 43.5),
                captions:buttons.every(b => {
                  const short = b.querySelector(".sd-mobile-action-caption")
                  const long = b.querySelector(".sd-mobile-action-full")
                  const glyph = b.querySelector(".sd-icon")
                  return short?.textContent.trim() && short.getAttribute("aria-hidden") === "true" &&
                    getComputedStyle(short).display !== "none" && getComputedStyle(long).display === "none" &&
                    glyph.getBoundingClientRect().height > parseFloat(getComputedStyle(short).fontSize)
                }),
                scroll:["auto","scroll"].includes(css.overflowX),
                contained:rail.getBoundingClientRect().right <= root.getBoundingClientRect().right + 1 &&
                  document.documentElement.scrollWidth <= window.innerWidth + 1
              }
            })
          })()
        JS
        assert_equal 2, rails.length
        rails.each_with_index do |rail, index|
          assert_equal expected[index], rail.fetch("targets")
          assert_equal full_labels[index], rail.fetch("labels")
          assert_equal 2, rail.fetch("count")
          %w[hidden row sizes captions scroll contained].each do |key|
            assert rail.fetch(key), "#{key} at #{width}: #{rail.inspect}"
          end
        end
        assert_selector "button[data-ai-context-studio-target='summaryPrevious']:disabled"
        assert_selector "button[data-ai-context-studio-target='summaryNext']:not(:disabled)"
        assert_selector "button[data-ai-context-studio-target='instructionApply']:disabled"
        assert_selector "button[data-ai-context-studio-target='instructionClear']:disabled"
        assert_field "chat-text", with: ""
      end
      find("button[data-ai-context-studio-target='summaryNext']").send_keys(:space)
      assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 2/2", wait: 10
      assert_selector "button[data-ai-context-studio-target='summaryNext']:disabled"
      find("button[data-ai-context-studio-target='summaryPrevious']").send_keys(:space)
      assert_selector "[data-ai-context-studio-target='summaryStatus']", text: "Block 1/2", wait: 10
      assert_selector "button[data-ai-context-studio-target='summaryPrevious']:disabled"
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "Context Studio knowledge management stays explicit local and clears disclosed text on close" do
    save_instruction
    grant_all
    service = AiWorkspace::KnowledgeAssets.new
    peer = service.create!(room: @room, actor: @bob,
      text: "Peer reference: staging logs only; production scope not agreed.")
    peer = service.share!(room: @room, actor: @bob, id: peer.id,
      expected_revision: peer.lock_version, confirmed: true)
    hidden = service.create!(room: @room, actor: @bob, text: "Private peer draft not shared.")
    original = "Checkout scope: validate quantity on staging only. Price and deadline not approved."
    edited = "Checkout scope: validate quantity and coupon on staging. Production remains excluded."
    open_room
    assert_selector "[data-inbox-sync-connected='true']", wait: 15
    open_context_via_workspace
    # Each successful write broadcasts an account invalidation after commit.
    # Observe actual delivery before beginning the next independent action:
    # a displayed HTTP-refreshed row alone is not a Cable completion barrier.
    # Never suppress events or retry a confirmation/write automatically.
    page.execute_script(<<~JS)
      const root = document.documentElement
      root.dataset.qaKnowledgeWriteEvents = "0"
      document.addEventListener("ai-room-context:updated", event => {
        if (event.detail?.origin !== "realtime" || event.detail.recovery) return
        root.dataset.qaKnowledgeWriteEvents = String(Number(root.dataset.qaKnowledgeWriteEvents) + 1)
      })
    JS
    expected_events = 0
    await_write_event = -> {
      expected_events += 1
      page.document.assert_selector "html[data-qa-knowledge-write-events='#{expected_events}']",
        visible: :all, wait: 15
    }
    assert_selector ".sd-ai-knowledge[data-open='false']", visible: true
    assert_no_selector ".sd-ai-knowledge__entry", visible: :all
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      within ".sd-ai-knowledge" do
        click_button "Knowledge"
        assert_selector ".sd-ai-knowledge__entry", text: peer.body, wait: 10
        assert_no_text hidden.body
        assert_no_text "Knowledge loaded."
        assert_no_text "Manage room reference texts. Nothing is added to AI automatically."
        assert_selector "#sd-ai-knowledge-policy[hidden]", visible: :hidden
        assert_selector "button[aria-describedby='sd-ai-knowledge-policy']"
        assert_equal "Manage room reference texts. Nothing is added to AI automatically.",
          page.evaluate_script("document.getElementById('sd-ai-knowledge-policy').textContent")
        assert_selector ".sd-ai-knowledge__new .sd-icon"
        assert_selector "[data-select-knowledge] .sd-icon"
        click_button "New knowledge"
        assert_selector "#sd-ai-knowledge-text[rows='1']"
        height = -> { page.evaluate_script("document.querySelector('#sd-ai-knowledge-text').getBoundingClientRect().height") }
        assert_selector "#sd-ai-knowledge-text", wait: 5 do
          height.call.between?(43, 45)
        end
        long_text = Array.new(9, "Staging quantity validation only; production and budget unapproved.").join("\n")
        fill_in "Knowledge text", with: long_text
        assert_selector "#sd-ai-knowledge-text", wait: 5 do
          height.call > 90
        end
        assert_operator height.call, :<=, 193
        assert_equal long_text, find_field("Knowledge text").value
        fill_in "Knowledge text", with: "QA only."
        assert_selector "#sd-ai-knowledge-text", wait: 5 do
          height.call.between?(43, 45)
        end
        fill_in "Knowledge text", with: original
        click_button "Knowledge"
        assert_no_selector ".sd-ai-knowledge__entry", visible: :all
        click_button "Knowledge"
        assert_field "Knowledge text", with: original, wait: 10
        assert_selector ".sd-ai-knowledge__entry", text: peer.body, wait: 10
        click_button "Save knowledge"
        await_write_event.call
        assert_selector ".sd-ai-knowledge__entry", text: original, wait: 10
        own = AiKnowledgeAsset.find_by!(room: @room, owner: @alice, body: original)
        row = "[data-knowledge-id='#{own.id}']"
        assert_selector "#{row} .sd-ai-knowledge__state[data-state=private]", text: "Private"
        assert_no_selector "#{row} [data-select-knowledge]"
        assert_selector "#{row} > .sd-ai-knowledge__surface", text: original
        assert_selector "#{row} > footer.sd-ai-knowledge__row-actions button .sd-icon", count: 3
        assert_no_selector "#{row} .sd-ai-knowledge__surface button"
        assert_button "Apply Answer knowledge", disabled: true
        assert page.evaluate_script(<<~JS)
          (() => {
            const panel = document.querySelector("#sd-ai-knowledge-panel")
            const toolbar = panel.querySelector(".sd-ai-knowledge__toolbar")
            const selection = panel.querySelector(".sd-ai-knowledge__selection")
            const list = panel.querySelector(".sd-ai-knowledge__items")
            return toolbar.getBoundingClientRect().bottom < selection.getBoundingClientRect().top &&
              selection.getBoundingClientRect().bottom < list.getBoundingClientRect().top
          })()
        JS
        # Native close is queued: exercise a reopen in the same task before
        # the old close notification arrives. This is an additional lifecycle
        # probe, not a replacement for the physical pointer/Escape checks.
        find(row).click_button "Share knowledge"
        page.document.assert_selector "#sd-confirm-dialog[open]"
        page.execute_script(<<~JS)
          (() => {
            const root = document.documentElement
            const dialog = document.getElementById("sd-confirm-dialog")
            const share = document.querySelector("#{row} button[aria-label='Share knowledge']")
            root.dataset.qaConfirmReopen = "pending"
            dialog.addEventListener("close", () => {
              requestAnimationFrame(() => {
                root.dataset.qaConfirmReopen = dialog.open ? "open" : "closed"
              })
            }, {once:true})
            dialog.querySelector("[data-confirm-cancel]").click()
            queueMicrotask(() => share.click())
          })()
        JS
        page.document.assert_selector "html[data-qa-confirm-reopen='open']", visible: :all, wait: 5
        page.document.assert_selector "#sd-confirm-dialog[open] [data-confirm-accept]"
        # A genuine external native close must still reject the request.
        page.execute_script(<<~JS)
          (() => {
            const root = document.documentElement
            const dialog = document.getElementById("sd-confirm-dialog")
            dialog.addEventListener("close", () => {
              requestAnimationFrame(() => {
                root.dataset.qaConfirmExternalClose = dialog.open ? "open" : "closed"
              })
            }, {once:true})
            dialog.close()
          })()
        JS
        page.document.assert_selector "html[data-qa-confirm-external-close='closed']", visible: :all, wait: 5
        assert_no_selector "#sd-confirm-dialog[open]", visible: :all
        assert_nil own.reload.shared_membership_id
        assert_equal 0, own.lock_version
        assert_equal 1, page.evaluate_script("Number(document.documentElement.dataset.qaKnowledgeWriteEvents)")
        find(row).click_button "Share knowledge"
        page.document.find("#sd-confirm-dialog[open] [data-confirm-cancel]").click
        assert_no_selector "#sd-confirm-dialog[open]", visible: :all
        assert_selector "#{row} .sd-ai-knowledge__state[data-state=private]", text: "Private"
        assert_no_selector "#{row} [data-select-knowledge]"
        assert_nil own.reload.shared_membership_id
        assert_equal 0, own.lock_version
        assert_equal 1, page.evaluate_script("Number(document.documentElement.dataset.qaKnowledgeWriteEvents)")
        find(row).click_button "Share knowledge"
        page.document.find("#sd-confirm-dialog[open] [data-confirm-cancel]").send_keys(:escape)
        assert_no_selector "#sd-confirm-dialog[open]", visible: :all
        assert_selector "#{row} .sd-ai-knowledge__state[data-state=private]", text: "Private"
        assert_nil own.reload.shared_membership_id
        assert_equal 0, own.lock_version
        assert_equal 1, page.evaluate_script("Number(document.documentElement.dataset.qaKnowledgeWriteEvents)")
        find(row).click_button "Share knowledge"
        page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
        await_write_event.call
        assert_selector "#{row} .sd-ai-knowledge__state[data-state=shared]", text: "Shared for selection", wait: 10
        find(row).click_button "Edit knowledge"
        fill_in "Edit knowledge text", with: edited
        click_button "Save knowledge"
        await_write_event.call
        assert_selector row, text: edited, wait: 10
        assert_selector "#{row} .sd-ai-knowledge__state[data-state=private]", text: "Private"
        find(row).click_button "Share knowledge"
        page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
        await_write_event.call
        assert_selector "#{row} .sd-ai-knowledge__state[data-state=shared]", text: "Shared for selection", wait: 10
        find(row).click_button "Revoke sharing"
        assert_selector "#{row} .sd-ai-knowledge__state[data-state=private]", text: "Private", wait: 10
        assert_selector "#{row} .sd-ai-knowledge__state[data-apply-feedback=success] .sd-ai-knowledge__ack svg", wait: 2
        await_write_event.call
        assert_selector "#{row} .sd-ai-knowledge__state[data-state=private]", text: "Private", wait: 10
        find(row).click_button "Delete knowledge"
        page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
        await_write_event.call
        assert_no_selector "[data-knowledge-id='#{own.id}']", wait: 10
        assert_selector "[data-knowledge-id='#{peer.id}']", wait: 10
        assert_not AiKnowledgeAsset.exists?(own.id)

        draft_before_faq = page.evaluate_script("document.getElementById('chat-text').value")
        # A malformed entry looks saved but cannot answer a real inbound.
        page.current_window.resize_to(390, 844)
        find("[data-ai-knowledge-manager-target=faq]:enabled").click
        question = "When are you open on Friday?"
        answer = "On Fridays we open at 10:00 UTC."
        fill_in "sd-ai-knowledge-question", with: question
        assert_selector "[data-ai-knowledge-manager-target=save]:disabled"
        fill_in "sd-ai-knowledge-text", with: "Friday\nA: another answer"
        assert_selector "[data-ai-knowledge-manager-target=save]:disabled"
        fill_in "sd-ai-knowledge-text", with: answer
        save = "[data-ai-knowledge-manager-target=save]:enabled"
        assert_selector save
        if ENV["PILOT_REVIEW_FRAMES"] == "1" && Rails.env.test?
          directory = Rails.root.join("tmp", "pilot-review")
          FileUtils.mkdir_p(directory)
          assert_selector ".sd-ai-knowledge__editor" do
            page.evaluate_script(<<~JS)
              ((node) => {
                const body = node.closest(".sd-ai-context-studio__body").getBoundingClientRect()
                const box = node.getBoundingClientRect()
                return box.top >= body.top && box.bottom <= body.bottom
              })(document.querySelector(".sd-ai-knowledge__editor"))
            JS
          end
          page.driver.browser.save_screenshot(directory.join("faq-editor-en.png").to_s)
        end
        find(save).click
        await_write_event.call
        faq = AiKnowledgeAsset.find_by!(room: @room, owner: @alice, body: "FAQ/1\nQ: #{question}\nA: #{answer}")
        row = "[data-knowledge-id='#{faq.id}']"
        assert_selector "#{row} .sd-ai-knowledge__state[data-state=private]", wait: 10
        assert_selector row, text: question
        assert_no_text "FAQ/1"
        find("#{row} button[aria-label='Share knowledge']:enabled").click
        page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
        await_write_event.call
        assert_selector "#{row} .sd-ai-knowledge__state[data-state=shared]", wait: 10
        find("#{row} button[data-edit]:enabled").click
        assert_field "sd-ai-knowledge-question", with: question
        assert_field "sd-ai-knowledge-text", with: answer
        fill_in "sd-ai-knowledge-text", with: "On Fridays we open at 11:00 UTC."
        find(save).click
        await_write_event.call
        assert_selector "#{row} .sd-ai-knowledge__state[data-state=private]", wait: 10
        assert_equal [question, "On Fridays we open at 11:00 UTC."],
          AiWorkspace::DialogueLiveFaq::FORMAT.match(faq.reload.body).captures
        assert_nil faq.shared_membership_id
        assert_equal draft_before_faq, page.evaluate_script("document.getElementById('chat-text').value")
        page.current_window.resize_to(1400, 1000)
      end
      # Keep CRUD and explicit close independent of the asynchronous consent
      # revocation scenario below. Never inject a second fake Cable event.
      within ".sd-ai-knowledge" do
        click_button "Knowledge"
      end
      assert_selector ".sd-ai-knowledge[data-open='false']", visible: :all
      assert_no_selector ".sd-ai-knowledge__entry", visible: :all
      find(".sd-ai-context-studio__close").click
      assert_no_selector "#sd-ai-context-studio[open]", visible: :all
      assert_no_selector ".sd-ai-knowledge__entry", visible: :all
    end
  end

  test "A4 peer consent revoke purges Knowledge through real Cable and permits an empty fresh review" do
    save_instruction
    grant_all
    service = AiWorkspace::KnowledgeAssets.new
    peer = service.create!(room: @room, actor: @bob,
      text: "Peer reference: staging logs only; production scope not agreed.")
    peer = service.share!(room: @room, actor: @bob, id: peer.id,
      expected_revision: peer.lock_version, confirmed: true)
    open_room
    assert_selector "[data-inbox-sync-connected='true']", wait: 15
    open_context_via_workspace
    within ".sd-ai-knowledge" do
      click_button "Knowledge"
      assert_selector "[data-knowledge-id='#{peer.id}']", text: peer.body, wait: 10
    end
    # Register after Stimulus has opened the inventory. The real signal
    # must synchronously purge the disclosed row before its fresh GET settles.
    # There are no preceding owner writes in this browser and no fake event.
    page.execute_script(<<~JS)
      document.addEventListener("ai-room-context:updated", event => {
        if (event.detail?.origin !== "realtime" || event.detail.recovery) return
        const root = document.documentElement
        const row = document.querySelector("[data-knowledge-id='#{peer.id}']")
        root.dataset.qaKnowledgeRevoked = row ? "not-purged" : "purged"
      })
    JS
    assert_no_difference ["Message.count", "AiUsageReservation.count", "AiKnowledgeAsset.count"] do
      consent = AiRoomContextConsent.find_by!(room: @room, user: @bob)
      consent.revoke!
      assert_not consent.reload.enabled?
      assert_selector "html[data-qa-knowledge-revoked='purged']", visible: :all, wait: 15
      assert_no_selector "[data-knowledge-id='#{peer.id}']", visible: :all
      within ".sd-ai-knowledge" do
        assert_text "No visible knowledge yet.", wait: 10
        assert_no_selector ".sd-ai-knowledge__entry", visible: :all
        click_button "Knowledge"
      end
      assert_selector ".sd-ai-knowledge[data-open='false']", visible: :all
      within ".sd-ai-knowledge" do
        click_button "Knowledge"
        assert_text "No visible knowledge yet.", wait: 10
        assert_no_selector ".sd-ai-knowledge__entry", visible: :all
      end
      assert_equal peer.lock_version, peer.reload.lock_version
      assert_field "chat-text", with: ""
      find(".sd-ai-context-studio__close").click
      assert_no_selector ".sd-ai-knowledge__entry", visible: :all
    end
  end

  test "selected knowledge versions reach exact free Answer plan and synthetic result only after explicit review" do
    save_instruction
    grant_all
    service = AiWorkspace::KnowledgeAssets.new
    first = service.create!(room: @room, actor: @bob,
      text: "Checkout catalogue: two validation cases; price and production deployment not approved.")
    first = service.share!(room: @room, actor: @bob, id: first.id,
      expected_revision: first.lock_version, confirmed: true)
    second = service.create!(room: @room, actor: @alice,
      text: "Scope: staging only. Ask for written acceptance before scheduling.")
    second = service.share!(room: @room, actor: @alice, id: second.id,
      expected_revision: second.lock_version, confirmed: true)
    excluded = service.create!(room: @room, actor: @bob,
      text: "Unselected reference: investigate stock later.")
    excluded = service.share!(room: @room, actor: @bob, id: excluded.id,
      expected_revision: excluded.lock_version, confirmed: true)
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        open_room
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          open_context_via_workspace
          within ".sd-ai-knowledge" do
            click_button "Knowledge"
            assert_selector "[data-knowledge-id='#{first.id}']", wait: 10
            find("[data-select-knowledge='#{first.id}']").click
            find("[data-select-knowledge='#{second.id}']").click
            assert_selector "[data-select-knowledge='#{first.id}'][aria-pressed='true']"
            assert_selector "[data-select-knowledge='#{excluded.id}'][aria-pressed='false']"
            click_button "Apply Answer knowledge"
            assert_text "Applied to AI Answer.", wait: 10
            assert_text "2 chosen, 2 applied."
            assert_selector "[data-ai-knowledge-manager-target=apply][data-apply-feedback=success]", wait: 2
          end
          find(".sd-ai-context-studio__close").click
          prepare_answer_from_entry
          within "[data-plan-reviewed-knowledge]" do
            assert_selector ".sd-ai-plan-source", count: 2
            assert_selector "[data-source-ref='K#{first.id}'][open] .sd-ai-plan-source__exact",
              text: first.body, exact_text: true
            assert_selector "[data-source-ref='K#{second.id}'][open] .sd-ai-plan-source__exact",
              text: second.body, exact_text: true
            assert_no_text excluded.body
            assert_no_selector "input, select", visible: :all
          end
          assert_selector "[data-plan-reviewed-sources] [data-source-ref='M#{@room.messages.first.id}']"
          assert_selector "[data-plan-capacity] + [data-plan-reviewed-sources]"
          within "[data-plan-capacity]" do
            assert_text "Local context capacity"
            assert_text "Characters used"
            assert_text "Knowledge (sources · characters)"
            assert_text "2 · #{first.body.length + second.body.length}"
          end
          original_refs = all("[data-plan-reviewed-sources] [data-source-ref]").map { |node| node["data-source-ref"] }
          page.execute_script(<<~JS)
            Object.defineProperty(document, "hidden", {configurable: true, value: true})
            document.dispatchEvent(new Event("visibilitychange"))
          JS
          assert_no_selector "[data-plan-reviewed-knowledge]", visible: :all
          assert_no_selector "[data-plan-capacity]", visible: :all
          page.execute_script(<<~JS)
            delete document.hidden
            document.dispatchEvent(new Event("visibilitychange"))
          JS
          assert_selector "[data-plan-reviewed-knowledge] [data-source-ref='K#{first.id}']", wait: 10
          assert_selector "[data-plan-reviewed-knowledge] [data-source-ref='K#{second.id}']"
          assert_equal original_refs, all("[data-plan-reviewed-sources] [data-source-ref]").map { |node| node["data-source-ref"] }
          assert_no_text excluded.body
          assert_field "chat-text", with: ""
          find(".composer-controls .sd-ai-answer-entry").click
          page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
          assert_selector ".sd-ai-answer-result[data-mode='candidate']", wait: 10
          assert_no_selector "[data-plan-reviewed-knowledge]", visible: :all
          assert_field "chat-text", with: ""
          find(".sd-ai-answer-discard").click

          # A re-shared newer revision must not replace the chosen version.
          first = service.edit!(room: @room, actor: @bob, id: first.id,
            expected_revision: first.lock_version,
            text: "Revised catalogue: three validation cases. Still no approved price.")
          service.share!(room: @room, actor: @bob, id: first.id,
            expected_revision: first.lock_version, confirmed: true)
          page.execute_script("document.dispatchEvent(new Event('ai-room-context:updated'))")
          find(".composer-controls .sd-ai-answer-entry").click
          assert_selector ".sd-ai-effective-plan__status", text: "Goal, selection or source data changed", wait: 10
          assert_no_selector "[data-plan-reviewed-knowledge]", visible: :all
          assert_no_selector ".sd-ai-answer-result[data-mode='candidate']:not([hidden])"
          open_context_via_workspace
          within ".sd-ai-knowledge" do
            click_button "Knowledge"
            assert_selector "[data-knowledge-id='#{first.id}']", wait: 10
            click_button "Clear Answer knowledge"
            assert_text "Answer knowledge cleared."
            assert_text "0 chosen, 0 applied."
            # Owner editing an applied source must immediately withdraw the
            # selected K set in the UI, without applying the revised text.
            find("[data-select-knowledge='#{second.id}']:not([disabled])").click
            click_button "Apply Answer knowledge"
            assert_text "1 chosen, 1 applied.", wait: 10
            own_row = "[data-knowledge-id='#{second.id}']"
            find(own_row).click_button "Edit knowledge"
            revised = "Revised staging scope: quantity validation only; no approved schedule."
            fill_in "Edit knowledge text", with: revised
            click_button "Save knowledge"
            assert_selector own_row, text: revised, wait: 10
            assert_selector "#{own_row} .sd-ai-knowledge__state[data-state=private]", text: "Private"
            assert_text "0 chosen, 0 applied.", wait: 10
            assert_no_selector "#{own_row} [data-select-knowledge]"
            assert_nil second.reload.shared_membership_id
          end
          find(".sd-ai-context-studio__close").click
          prepare_answer_from_entry
          assert_no_selector "[data-plan-reviewed-knowledge]", visible: :all
        end
      end
    end
  end

  test "A4 a delayed visibility return cannot restore revoked Knowledge or arm Answer generation" do
    save_instruction
    grant_all
    service = AiWorkspace::KnowledgeAssets.new
    peer = service.create!(room: @room, actor: @bob,
      text: "Signup validation: two staging cases; price and production release remain unapproved.")
    peer = service.share!(room: @room, actor: @bob, id: peer.id,
      expected_revision: peer.lock_version, confirmed: true)
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        open_room
        open_context_via_workspace
        within ".sd-ai-knowledge" do
          click_button "Knowledge"
          assert_selector "[data-knowledge-id='#{peer.id}']", wait: 10
          find("[data-select-knowledge='#{peer.id}']").click
          click_button "Apply Answer knowledge"
          assert_text "1 chosen, 1 applied.", wait: 10
        end
        find(".sd-ai-context-studio__close").click
        prepare_answer_from_entry
        assert_selector "[data-plan-reviewed-knowledge] [data-source-ref='K#{peer.id}']", text: peer.body, wait: 10
        # Capture a real authorized free restore response, not a fabricated
        # receipt. Hold only delivery; leave the server and its ACL intact.
        page.execute_script(<<~JS)
          const composer = document.querySelector("[data-ai-answer-entry-preview-url-value]")
          const preview = new URL(composer.dataset.aiAnswerEntryPreviewUrlValue, location.origin).href
          const generate = new URL(composer.dataset.aiAnswerEntryGenerateUrlValue, location.origin).href
          const nativeFetch = window.fetch.bind(window)
          let capture = true
          window.__a4RestoreGenerateCount = 0
          window.fetch = async (url, options) => {
            const target = new URL(url, location.origin).href
            if (target === generate && options?.method === "POST") window.__a4RestoreGenerateCount++
            if (!capture || target !== preview || options?.method !== "POST")
              return nativeFetch(url, options)
            capture = false
            const response = await nativeFetch(url, options)
            const data = await response.json()
            return new Promise(resolve => {
              window.__a4ReleaseRestore = () => resolve({
                ok: response.ok, status: response.status,
                json: () => {
                  setTimeout(() => { document.documentElement.dataset.qaRestoreDelivered = "true" }, 0)
                  return Promise.resolve(data)
                }
              })
              document.documentElement.dataset.qaRestoreHeld =
                response.ok && data.knowledge_sources?.some(row =>
                  row.ref === "K#{peer.id}" && row.revision === #{peer.lock_version}) &&
                data.effective_plan?.provider_called === false &&
                data.effective_plan?.budget_reserved === false ? "authorized" : "failed"
            })
          }
        JS
        assert_no_difference ["Message.count", "AiUsageReservation.count", "AiKnowledgeAsset.count"] do
          page.execute_script(<<~JS)
            Object.defineProperty(document, "hidden", {configurable: true, value: true})
            document.dispatchEvent(new Event("visibilitychange"))
          JS
          assert_no_selector "[data-plan-reviewed-knowledge]", visible: :all
          assert_no_selector "[data-plan-capacity]", visible: :all
          page.execute_script(<<~JS)
            delete document.hidden
            document.dispatchEvent(new Event("visibilitychange"))
          JS
          assert_selector "html[data-qa-restore-held='authorized']", visible: :all, wait: 10

          # Persist real revocation, but control the single delivery order.
          # Independent real Cable scenarios cover actual callback delivery.
          consent = AiRoomContextConsent.find_by!(room: @room, user: @bob)
          consent.update_columns(granted_at: nil, revoked_at: Time.current)
          assert_not consent.reload.enabled?
          page.execute_script(<<~JS)
            document.dispatchEvent(new CustomEvent("ai-room-context:updated",
              {detail: {origin: "realtime", recovery: false}}))
          JS
          assert_selector ".sd-ai-effective-plan__status", text: "Goal, selection or source data changed", wait: 10
          assert_no_selector "[data-plan-reviewed-knowledge]", visible: :all
          page.execute_script("window.__a4ReleaseRestore()")
          assert_selector "html[data-qa-restore-delivered='true']", visible: :all, wait: 10
          assert_no_selector "[data-plan-reviewed-knowledge], [data-plan-reviewed-sources], [data-plan-capacity]", visible: :all
          assert_selector ".sd-ai-effective-plan__status", text: "Goal, selection or source data changed"
          assert_no_selector "#sd-confirm-dialog[open]", visible: :all
          assert_no_selector ".sd-ai-answer-result[data-mode='candidate']:not([hidden])"
          assert_field "chat-text", with: ""
          # A subsequent real click must recheck consent, not dispatch the
          # previously captured signed review or open spend confirmation.
          trigger = ".composer-controls .sd-ai-answer-entry"
          find(trigger).scroll_to(:center)
          assert_selector trigger, wait: 5 do |node|
            page.evaluate_script(<<~JS)
              (() => {
                const button = document.querySelector(".composer-controls .sd-ai-answer-entry")
                const rect = button.getBoundingClientRect()
                const hit = document.elementFromPoint(rect.x + rect.width / 2, rect.y + rect.height / 2)
                return !button.disabled && !!hit && button.contains(hit)
              })()
            JS
          end
          # Record actual activation without forcing a click or waiting for
          # consent refresh to finish. Keep the concurrent-refresh contract.
          page.execute_script(<<~JS)
            window.__a4AnswerClickCount = 0
            const root = document.querySelector("[data-ai-answer-entry-goal-url-value]")
            const goal = new URL(root.dataset.aiAnswerEntryGoalUrlValue, location.origin).href
            const priorFetch = window.fetch.bind(window)
            let armed = false
            document.querySelector(".composer-controls .sd-ai-answer-entry")
              .addEventListener("click", () => { window.__a4AnswerClickCount++; armed = true }, {capture: true, once: true})
            window.fetch = async (url, options) => {
              if (!armed || new URL(url, location.origin).href !== goal ||
                  (options?.method && options.method !== "GET")) return priorFetch(url, options)
              armed = false
              const response = await priorFetch(url, options)
              return new Promise(resolve => {
                window.__a4ReleaseClickGate = () => resolve(response)
                document.documentElement.dataset.qaA4ClickGateHeld = response.ok ? "true" : "failed"
              })
            }
          JS
          find(trigger).click
          assert_selector "html[data-qa-a4-click-gate-held='true']", visible: :all, wait: 10
          # Force the observed overlap using the already committed real
          # revoke. The newer metadata read must win; the old click is
          # allowed only to display the blocking gate, never to spend.
          page.execute_script(<<~JS)
            document.dispatchEvent(new CustomEvent("ai-room-context:updated",
              {detail: {origin: "consent-status"}}))
          JS
          assert_selector ".sd-ai-answer-status[data-state='consent']", visible: :all, wait: 10
          page.execute_script("window.__a4ReleaseClickGate()")
          begin
            assert_selector ".sd-ai-answer-readiness[data-state='consent']:not([hidden])", wait: 10
          rescue Minitest::Assertion
            diagnostic = page.evaluate_script(<<~JS)
              (() => {
                const button = document.querySelector(".composer-controls .sd-ai-answer-entry")
                const readiness = document.querySelector(".sd-ai-answer-readiness")
                const status = document.querySelector(".sd-ai-answer-status")
                return { clicks: window.__a4AnswerClickCount,
                  generatePosts: window.__a4RestoreGenerateCount,
                  buttonState: button?.dataset.state, disabled: button?.disabled,
                  statusState: status?.dataset.state, readinessState: readiness?.dataset.state,
                  readinessHidden: readiness?.hidden,
                  planHidden: document.querySelector(".sd-ai-effective-plan")?.hidden,
                  confirmOpen: document.querySelector("#sd-confirm-dialog")?.open }
              })()
            JS
            warn "A4_REVOKED_RESTORE_DIAGNOSTIC #{diagnostic.to_json}"
            raise
          end
          assert_no_selector "#sd-confirm-dialog[open]", visible: :all
          assert_no_selector ".sd-ai-answer-result[data-mode='candidate']:not([hidden])"
          assert_equal 0, page.evaluate_script("window.__a4RestoreGenerateCount")
          assert_field "chat-text", with: ""
        end
      end
    end
  end

  test "shared knowledge withdrawal propagates through real account cable to peer Plan and candidate" do
    save_instruction
    grant_all
    service = AiWorkspace::KnowledgeAssets.new
    knowledge = service.create!(room: @room, actor: @bob,
      text: "Signup scope: two staging validation cases. Neither price nor production release is approved.")
    knowledge = service.share!(room: @room, actor: @bob, id: knowledge.id,
      expected_revision: knowledge.lock_version, confirmed: true)
    AiWorkspace::AnswerGeneration.stub(:enabled?, true) do
      AiWorkspace::AnswerGeneration.stub(:synthetic_enabled?, true) do
        open_room
        assert_selector "[data-inbox-sync-connected='true']", wait: 15
        page.execute_script(<<~JS)
          window.__knowledgeInvalidations = 0
          document.addEventListener("ai-room-context:updated", event => {
            if (event.detail?.origin === "realtime" && !event.detail.recovery)
              window.__knowledgeInvalidations++
          })
        JS
        Capybara.using_session(:knowledge_author) do
          visit new_user_session_path
          fill_in "Email", with: @bob.email
          fill_in "Password", with: "test-password-123"
          click_button "Log in"
          assert_current_path root_path, ignore_query: true, wait: 10
          visit room_path(@room, ui_locale: :en)
          assert_selector "[data-inbox-sync-connected='true']", wait: 15
          open_context_via_workspace
          within ".sd-ai-knowledge" do
            click_button "Knowledge"
            assert_selector "[data-knowledge-id='#{knowledge.id}']", wait: 10
          end
        end
        assert_no_difference ["Message.count", "AiUsageReservation.count"] do
          open_context_via_workspace
          within ".sd-ai-knowledge" do
            click_button "Knowledge"
            assert_selector "[data-knowledge-id='#{knowledge.id}']", wait: 10
            find("[data-select-knowledge='#{knowledge.id}']").click
            click_button "Apply Answer knowledge"
            assert_text "Applied to AI Answer.", wait: 10
          end
          find(".sd-ai-context-studio__close").click
          prepare_answer_from_entry
          assert_selector "[data-plan-reviewed-knowledge]", text: knowledge.body, wait: 10
          before = page.evaluate_script("window.__knowledgeInvalidations")
          Capybara.using_session(:knowledge_author) do
            within "[data-knowledge-id='#{knowledge.id}']" do
              click_button "Revoke sharing"
              assert_text "Private", wait: 15
            end
          end
          assert_no_selector "[data-plan-reviewed-knowledge]", visible: :all, wait: 15
          assert_operator page.evaluate_script("window.__knowledgeInvalidations"), :>, before
          assert_selector ".sd-ai-effective-plan__status", text: "Goal, selection or source data changed", wait: 10
          assert_no_selector ".sd-ai-answer-result[data-mode='candidate']:not([hidden])"
          assert_field "chat-text", with: ""
          find("#sd-ai-effective-plan .sd-ai-effective-plan__close").click

          Capybara.using_session(:knowledge_author) do
            row = "[data-knowledge-id='#{knowledge.id}']"
            find(row).click_button "Share knowledge"
            page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
            assert_selector "#{row} .sd-ai-knowledge__state[data-state=shared]", text: "Shared for selection", wait: 15
          end
          # Revalidate the new version through the same explicit picker, not
          # an automatically re-armed review or a locally synthesized event.
          open_context_via_workspace
          within ".sd-ai-knowledge" do
            click_button "Knowledge" unless has_css?(".sd-ai-knowledge__entry", wait: 0)
            assert_selector "[data-knowledge-id='#{knowledge.id}']", wait: 15
            click_button "Clear Answer knowledge"
            find("[data-select-knowledge='#{knowledge.id}']").click
            click_button "Apply Answer knowledge"
            assert_text "Applied to AI Answer.", wait: 10
          end
          find(".sd-ai-context-studio__close").click
          prepare_answer_from_entry
          find(".composer-controls .sd-ai-answer-entry").click
          page.document.find("#sd-confirm-dialog[open] [data-confirm-accept]").click
          assert_selector ".sd-ai-answer-result[data-mode='candidate']", wait: 10
          assert_selector "[data-ai-answer-entry-target='sendAi']:not([disabled])"
          before = page.evaluate_script("window.__knowledgeInvalidations")
          Capybara.using_session(:knowledge_author) do
            within "[data-knowledge-id='#{knowledge.id}']" do
              click_button "Revoke sharing"
              assert_text "Private", wait: 15
            end
          end
          assert_selector "[data-ai-answer-entry-target='sendAi'][disabled]", wait: 15
          assert_operator page.evaluate_script("window.__knowledgeInvalidations"), :>, before
          assert_field "chat-text", with: ""
          assert_no_selector "[data-plan-reviewed-knowledge]", visible: :all
        end
      end
    end
  end


  test "Knowledge Apply explains capacity refusal without replacing accepted selection" do
    save_instruction
    grant_all
    service = AiWorkspace::KnowledgeAssets.new
    short = service.create!(room: @room, actor: @bob, text: "Staging only; no approved price.")
    short = service.share!(room: @room, actor: @bob, id: short.id,
      expected_revision: short.lock_version, confirmed: true)
    long = service.create!(room: @room, actor: @bob, text: ("Staging validation. " * 120).strip)
    long = service.share!(room: @room, actor: @bob, id: long.id,
      expected_revision: long.lock_version, confirmed: true)
    open_room
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      open_context_via_workspace
      within ".sd-ai-knowledge" do
        click_button "Knowledge"
        assert_selector "[data-knowledge-id='#{short.id}']", wait: 10
        find("[data-select-knowledge='#{short.id}']").click
        click_button "Apply Answer knowledge"
        assert_text "1 chosen, 1 applied.", wait: 10
        find("[data-select-knowledge='#{long.id}']").click
        click_button "Apply Answer knowledge"
        assert_text "Context capacity exceeded.", wait: 10
        assert_text "2 chosen, 1 applied."
        assert_selector "[data-select-knowledge='#{long.id}'][aria-pressed='true']"
        assert_no_selector "[data-ai-knowledge-manager-target=apply][data-apply-feedback=success]"
      end
      assert_field "chat-text", with: ""
      assert_no_selector ".sd-ai-answer-result[data-mode='candidate']:not([hidden])"
    end
  end

end
