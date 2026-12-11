require "application_system_test_case"

class AiEditorClaritySystemTest < ApplicationSystemTestCase
  def login_for_editor(user)
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    fill_in "Email", with: user.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
  end

  def room
    @room ||= Room.create_private_room([users(:one), users(:two)],
      "private_#{[users(:one).id, users(:two).id].sort.join('_')}")
  end

  def open_message_editor
    if page.evaluate_script("window.innerWidth") <= 620
      find(".sd-g1-workspace-launch").click
      find("#sd-mobile-workspace .sd-workspace-tabs [data-workspace-tab='message']").click
    else
      open_message_settings_from_launcher
    end
    assert_selector "#ai-draft-panel[open]"
  end

  test "work styles are visible as five icon cards and a separate translation action, with a clear hierarchy and unchanged writing switches" do
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      AiWorkspace::ContextTaskGeneration.stub(:enabled?, true) do
      login_for_editor(users(:one))
      visit room_path(room)
      fill_in "chat-text", with: "A synthetic message with no AI request"
      open_message_editor

      assert_selector "#ai-draft-panel .sd-ai-ui-section--styles .sd-ai-ui-heading h4",
        text: "Writing style"
      expand_ai_style(:draft)
      assert_selector "#ai-draft-panel .sd-ai-draft-presets button", count: 5, visible: true
      assert_selector "#ai-draft-panel .sd-ai-draft-presets .sd-ai-preset-glyph", count: 5
      assert_selector "#ai-draft-panel .sd-ai-draft-presets .sd-ai-preset-caption", count: 5
      assert_no_selector "#ai-draft-panel .sd-ai-style-shortcuts", visible: :all
      assert_no_selector "#ai-draft-panel .sd-ai-draft-presets [data-preset-id='translate_preserving_tone']", visible: :all
      assert_selector "#ai-draft-panel .sd-writing-translation-action [data-ai-draft-target='translateButton']", count: 1
      # Language flags are decorative: native option labels/values remain exact.
      assert_selector "select[data-ai-draft-target='languageSelect'][data-language-select]", visible: :all
      assert_selector "#ai-draft-panel .sd-ai-room-preference-grid [data-language-select] + .sd-ui-select .sd-ui-select__option [data-language-flag]", count: 4, visible: :all
      assert_selector "#ai-draft-target-locale + .sd-ui-select .sd-ui-select__option [data-language-flag]", count: 4, visible: :all
      %w[en ru hy es].each do |locale|
        assert_selector "#ai-draft-target-locale + .sd-ui-select .sd-ui-select__option [data-language-flag='#{locale}']", count: 1, visible: :all
      end
      assert_no_selector "#ai-draft-panel [data-language-flag='auto']", visible: :all
      assert_selector ".sd-nav__language-menu a[hreflang='en'] [data-language-flag='en'][aria-hidden='true']", visible: :all
      assert_selector "#ai-draft-panel .sd-ai-ui-section--actions", text: "AI actions"
      assert_selector "#ai-draft-panel .sd-ai-ui-action-grid .sd-ai-custom-instructions"
      # Context Studio owns visible source selection; legacy H3 evidence DOM is
      # retained only for old source-token safety regression until D3.4.
      assert_selector "#ai-draft-panel .sd-ai-source-review", visible: :all
      assert_no_selector "#ai-draft-panel .sd-ai-source-review", visible: true
      assert_selector "#ai-draft-panel .sd-ai-dialogue-workflows .sd-ai-context-redirect"
      assert_selector "#ai-draft-panel .sd-ai-dialogue-workflows .sd-h4-composer-link"
      action_geometry = page.evaluate_script(<<~JS)
        (() => {
          const section = document.querySelector("#ai-draft-panel .sd-ai-ui-section--actions")
          const grid = section.querySelector(".sd-ai-ui-action-grid")
          const tiles = [...grid.children].filter(el => getComputedStyle(el).display !== "none")
          const sectionWidth = section.clientWidth
          const width = grid.getBoundingClientRect().width
          const cols = getComputedStyle(grid).gridTemplateColumns.split(" ").filter(Boolean).length
          const rowHeights = tiles.slice(0, 3).map(el => el.offsetHeight)
          return {
            wide: width >= sectionWidth * 0.9,
            columns: cols, viewport: innerWidth,
            firstRowUniform: rowHeights.length < 3 ||
              Math.max(...rowHeights) - Math.min(...rowHeights) <= 3
          }
        })()
      JS
      assert_equal true, action_geometry.fetch("wide"), action_geometry.inspect
      assert_equal 3, action_geometry.fetch("columns"), action_geometry.inspect if
        action_geometry.fetch("viewport") > 920
      assert_equal true, action_geometry.fetch("firstRowUniform"), action_geometry.inspect
      assert_selector "#ai-draft-panel .sd-ai-ui-section--finish", text: "Finish editing"

      within "#ai-draft-panel .sd-ai-draft-presets" do
        click_button "Friendly"
      end
      assert_selector "#ai-draft-panel button[data-preset-id='friendly'][aria-pressed='true']"
      assert_no_selector "#ai-draft-panel .sd-ai-style-summary", visible: :all

      click_button "Room settings"
      assert_no_selector "#ai-room-settings [data-ai-draft-target='preset']", visible: :all
      assert_no_selector "#ai-room-settings [data-ai-draft-target='languageSelect']", visible: :all
      assert_no_selector "#ai-room-settings [data-ai-draft-target='toneSelect']", visible: :all
      assert_selector "#ai-room-settings .sd-ai-room-group--options", text: "Writing assistance"
      assert_selector "#ai-room-settings select[data-incoming-translation-target='locale'] + .sd-ui-select .sd-ui-select__option [data-language-flag]", count: 11, visible: :all
      assert_selector "#ai-room-settings select[data-incoming-translation-target='source'] + .sd-ui-select .sd-ui-select__option [data-language-flag]", count: 10, visible: :all
      assert_selector "#ai-room-settings .sd-ai-room-option--spell [role='switch']", count: 1
      assert_selector "#ai-room-settings .sd-ai-room-option--smart [role='switch']", count: 1
      assert_selector "#ai-room-settings .sd-ai-room-option--auto [role='switch']", count: 1
      assert_selector "#ai-room-settings .sd-ai-option-disclosure:not([open])", count: 3
      assert_field "chat-text", with: "A synthetic message with no AI request"
      assert_equal 0, room.messages.reload.count
      end
    end
  end

  test "320px viewport keeps visible cards contained, editable and dismissible" do
    original = page.current_window.size
    page.current_window.resize_to(320, 720)
    login_for_editor(users(:one))
    visit room_path(room)
    fill_in "chat-text", with: "Unsent preview"
    open_message_editor

    expand_ai_style(:draft)
    assert_selector "#ai-draft-panel .sd-ai-draft-presets button", count: 5, visible: true
    assert_equal true, page.evaluate_script(<<~JS)
      (() => {
        const panel = document.querySelector("#ai-draft-panel")
        const rail = panel.querySelector(".sd-ai-draft-presets")
        const buttons = [...rail.querySelectorAll("button")]
        const box = panel.getBoundingClientRect()
        const bounds = rail.getBoundingClientRect()
        const rects = buttons.map(el => el.getBoundingClientRect())
        const equalRow = rects.every(r => Math.abs(r.top - rects[0].top) < 2 &&
          Math.abs(r.width - rects[0].width) < 2 && Math.abs(r.height - rects[0].height) < 2 &&
          r.width >= 44 && r.height >= 44)
        const reachable = buttons.every(el => {
          el.scrollIntoView({block:"nearest", inline:"nearest"})
          const r = el.getBoundingClientRect()
          return r.left >= bounds.left - 2 && r.right <= bounds.right + 2
        })
        rail.scrollLeft = 0
        return buttons.length === 5 && equalRow && reachable &&
          box.left >= -1 && box.right <= innerWidth + 1 &&
          box.height <= innerHeight - 12 &&
          bounds.left >= box.left - 1 && bounds.right <= box.right + 1 &&
          ["auto","scroll"].includes(getComputedStyle(rail).overflowX) &&
          document.documentElement.scrollWidth <= innerWidth + 1
      })()
    JS
    click_button "Close draft review"
    assert_field "chat-text", with: "Unsent preview"
    assert_equal 0, room.messages.count
  ensure
    page.current_window.resize_to(*original) if original
  end
  test "F2 mobile message tiles and finish actions fill available width without sending" do
    original = page.current_window.size
    page.current_window.resize_to(400, 793)
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      AiWorkspace::ContextTaskGeneration.stub(:enabled?, true) do
        login_for_editor(users(:one))
        visit room_path(room, ui_locale: :en)
        draft = "Please confirm the Rails signup acceptance criteria before estimating implementation."
        fill_in "chat-text", with: draft
        open_message_editor
        expand_ai_style(:draft)
        assert_selector ".sd-ai-room-preference-reset[aria-label][title] > .sd-icon"
        assert_selector ".sd-ai-dialogue-workflows .sd-ai-context-redirect[data-context-scope='finalize']", text: "Finalizer AI Context"
        [320, 390, 400, 540, 541, 600].each do |width|
          page.current_window.resize_to(width, 793)
          geometry = page.evaluate_script(<<~JS)
            (() => {
              const root = document.querySelector("#ai-draft-panel")
              const rect = e => {const r=e.getBoundingClientRect();return {x:r.x,y:r.y,w:r.width,h:r.height,right:r.right}}
              const pref = root.querySelector(".sd-writing-personal-fields .sd-ai-room-preference-grid")
              const tiles = [...pref.querySelectorAll(":scope > label")].map(rect)
              const reset = root.querySelector(".sd-ai-room-preference-reset")
              const rr=rect(reset), ra=rect(reset.parentElement)
              const resetRow=getComputedStyle(reset.parentElement)
              const finish = root.querySelector(".sd-ai-ui-section--finish .sd-ai-draft-action-row")
              const fr=rect(finish)
              const buttons=[...finish.querySelectorAll(":scope > button:not([hidden])")].map(rect)
              const reply=root.querySelector("[data-ai-draft-target='replyButton']")
              const task=root.querySelector(".sd-ai-task-picker-trigger")
              const fills=(child,parent)=>Math.abs(rect(child).w-rect(parent).w)<2
              return {
                tiles:tiles.length===2 && tiles.every(t=>Math.abs(t.w-tiles[0].w)<2 && Math.abs(t.y-tiles[0].y)<2 && t.h>=44),
                reset:rr.w>=43.5 && rr.h>=43.5 && Math.abs(rr.right-ra.right)<2 && reset.textContent.trim()==="" && !!reset.getAttribute("aria-label") && resetRow.flexDirection==="row" && resetRow.flexWrap==="nowrap",
                finish:buttons.length===3 && buttons.every(b=>Math.abs(b.w-buttons[0].w)<2 && Math.abs(b.y-buttons[0].y)<2 && b.h>=43.5) && Math.abs(buttons.at(-1).right-fr.right)<2,
                reply:fills(reply,reply.parentElement),
                task:fills(task,task.parentElement),
                contained:document.documentElement.scrollWidth<=innerWidth+1,
                details:{tiles,rr,ra,resetDirection:resetRow.flexDirection,resetWrap:resetRow.flexWrap,fr,buttons,reply:rect(reply),replyParent:rect(reply.parentElement),task:rect(task),taskParent:rect(task.parentElement)}
              }
            })()
          JS
          %w[tiles reset finish reply task contained].each do |key|
            assert geometry.fetch(key), "#{width}px #{key}: #{geometry.inspect}"
          end
        end
        assert_field "chat-text", with: draft
        assert_equal 0, room.messages.count
        assert_equal 0, AiUsageReservation.count
      end
    end
  ensure
    page.current_window.resize_to(*original) if original
  end

  test "room settings keep distinct assistance and translation; personal styles stay in Message settings" do
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      login_for_editor(users(:one))
      visit room_path(room)
      fill_in "chat-text", with: "Keep this draft"
    open_message_editor
    click_button "Room settings"

    assert_selector "#ai-room-settings .sd-room-settings-content"
    assert_no_selector "#ai-room-settings .sd-room-settings-intro"
    assert_no_selector "#ai-room-settings .sd-ai-room-group--style", visible: :all
    assert_no_selector "#ai-room-settings .sd-ai-experience-profiles", visible: :all
    assert_no_selector "#ai-room-settings [data-ai-draft-target='preset']", visible: :all
    assert_selector "#ai-room-settings .sd-ai-room-group--options", text: "Writing assistance"
    assert_selector "#ai-room-settings .sd-ai-room-option--spell [role='switch']", count: 1
    assert_selector "#ai-room-settings .sd-ai-room-option--smart [role='switch']", count: 1
    assert_selector "#ai-room-settings .sd-ai-room-option--auto [role='switch']", count: 1

    assert_selector "#ai-room-settings .sd-room-settings-fold--translation:not([open])"
    assert_no_selector "#ai-room-settings .sd-room-settings-fold--display", visible: :all
    assert_selector "#ai-room-settings .sd-room-settings-fold--translation > summary .sd-room-settings-fold__icon .sd-icon", count: 1
    assert_selector "#ai-room-settings .sd-room-settings-fold--automation > summary .sd-room-settings-fold__icon .sd-icon", count: 1
    assert_selector "#ai-room-settings .sd-room-settings-fold__icon .sd-icon", count: 2
    open_personal_writing_from_room
    assert_selector "#ai-draft-panel [data-ai-draft-target='languageSelect']", count: 1, visible: :all
    assert_selector "#ai-draft-panel [data-ai-draft-target='toneSelect']", count: 1, visible: :all
    assert_selector "#ai-draft-panel .sd-ai-draft-presets [aria-pressed='true']", count: 1
    assert_equal true, page.evaluate_script(<<~JS)
      (() => {
        const panel = document.querySelector("#ai-draft-panel")
        const grid = panel.querySelector(".sd-ai-draft-presets")
        const cards = [...grid.children]
        const bounds = grid.getBoundingClientRect()
        return cards.length === 5 &&
          cards.every(card => {
            const r = card.getBoundingClientRect()
            return r.width > 0 && r.left >= bounds.left - 1 && r.right <= bounds.right + 1
          }) && grid.scrollWidth <= grid.clientWidth + 1
      })()
    JS
    click_button "Room settings"

    find("#ai-room-settings .sd-room-settings-fold--translation > summary").click
    assert_selector "#ai-room-settings .sd-room-settings-fold--translation[open]"
    assert_selector ".sd-chat-translation-settings__select .sd-ui-select__trigger", visible: true
    # The localized state is synchronized by Stimulus after the settings DOM
    # becomes visible. Wait for initialization, not just for the static select.
    assert_selector "#ai-room-settings [data-incoming-translation-target='summaryState'][data-enabled]", wait: 10
    assert_equal true, page.evaluate_script(<<~JS)
      (() => {
        const room = document.querySelector("#single_room")
        const state = document.querySelector("[data-incoming-translation-target='summaryState']")
        const copy = JSON.parse(room.dataset.incomingTranslationCopyValue)
        return state.textContent.trim() === (state.dataset.enabled === "true" ? copy.on : copy.off)
      })()
    JS
    assert_equal true, page.evaluate_script(<<~JS)
      (() => {
        const state = document.querySelector("[data-incoming-translation-target='summaryState']")
        const toggle = document.querySelector("[data-incoming-translation-target='toggle']")
        return state.dataset.enabled === String(toggle.checked)
      })()
    JS

    assert_no_selector "input[data-simple-chat-target='detailToggle']", visible: :all
    click_button "Close writing settings"
    assert_field "chat-text", with: "Keep this draft"
    assert_equal 0, room.messages.count
    end
  end

  test "320px room settings keep categories inside viewport without duplicate writing controls" do
    original = page.current_window.size
    page.current_window.resize_to(320, 720)
    login_for_editor(users(:one))
    visit room_path(room)
    open_message_editor
    find("#ai-draft-panel .sd-workspace-tabs [data-workspace-tab='room']").click
    assert_selector "#ai-room-settings[open]"

    assert_selector "#ai-room-settings .sd-room-settings-content"
    assert_no_selector "#ai-room-settings [data-ai-draft-target='preset']", visible: :all
    assert_equal true, page.evaluate_script(<<~JS)
      (() => {
        const dialog = document.querySelector("#ai-room-settings")
        const content = dialog.querySelector(".sd-room-settings-content")
        const bounds = dialog.getBoundingClientRect()
        const body = content.getBoundingClientRect()
        return bounds.left >= -1 && bounds.right <= innerWidth + 1 &&
          body.left >= bounds.left - 1 && body.right <= bounds.right + 1 &&
          dialog.scrollWidth <= dialog.clientWidth + 1
      })()
    JS
    click_button "Close writing settings"
  ensure
    page.current_window.resize_to(*original) if original
  end

  test "AI panels scroll without a sticky dark strip and lower settings disclose smoothly" do
    login_for_editor(users(:one))
    visit room_path(room)
    fill_in "chat-text", with: "Keep this message unsent"
    open_message_editor

    assert_equal "sticky", page.evaluate_script(
      "getComputedStyle(document.querySelector('#ai-draft-panel .sd-ai-workspace-topbar')).position"
    )
    click_button "Room settings"
    assert_selector "#ai-room-settings:not([hidden])"
    assert_equal "sticky", page.evaluate_script(
      "getComputedStyle(document.querySelector('#ai-room-settings .sd-ai-workspace-topbar')).position"
    )

    # The sole remaining translation disclosure occupies the full width.
    assert_equal true, page.evaluate_script(<<~JS)
      (() => {
        const group = document.querySelector("#ai-room-settings .sd-room-settings-more")
        const fold = group.querySelector(".sd-room-settings-fold--translation")
        const style = getComputedStyle(fold, "::details-content")
        return getComputedStyle(group).gridTemplateColumns.split(" ").length === 1 &&
          getComputedStyle(fold).gridColumnEnd === "auto" &&
          style.transitionProperty.includes("block-size")
      })()
    JS

    find("#ai-room-settings .sd-room-settings-fold--translation > summary").click
    assert_selector "#ai-room-settings .sd-room-settings-fold--translation[open]"
    assert_selector ".sd-chat-translation-settings__select .sd-ui-select__trigger", visible: true
    find("#ai-room-settings .sd-room-settings-fold--translation > summary").click
    assert_selector "#ai-room-settings .sd-room-settings-fold--translation:not([open])"

    assert_no_selector "#ai-room-settings .sd-room-settings-fold--display", visible: :all
    assert_no_selector "input[data-simple-chat-target='detailToggle']", visible: :all

    assert_field "chat-text", with: "Keep this message unsent"
    assert_equal 0, room.messages.count
  end


  test "writing profile is restored from the server after clearing browser storage" do
    login_for_editor(users(:one))
    visit room_path(room, ui_locale: :en)
    open_message_editor
    expand_writing_profiles
    within("#ai-draft-panel .sd-ai-experience-profiles__choices") do
      click_button "Business"
    end
    assert_selector "#ai-draft-panel .sd-ai-room-preference-sync",
      text: "Saved to your account for this room", visible: :all, wait: 10
    assert_equal "business",
      AiRoomWritingPreference.find_by!(user: users(:one), room: room).profile_id
    assert_equal "professional_client_reply",
      AiRoomWritingPreference.find_by!(user: users(:one), room: room).writing_style
    page.execute_script(<<~JS)
      localStorage.removeItem("turbo-chat:writing:v1:user:#{users(:one).id}:room:#{room.id}")
    JS
    visit rooms_path
    visit room_path(room, ui_locale: :en)
    open_message_editor
    expand_writing_profiles
    assert_selector "#ai-draft-panel button[data-profile-id='business'][aria-pressed='true']"
    expand_ai_style(:draft)
    assert_selector "#ai-draft-panel button[data-preset-id='professional_client_reply'][aria-pressed='true']"
    assert_equal 0, room.messages.count
  end

  test "language and custom tone persist without permission to generate or send" do
    login_for_editor(users(:one))
    visit room_path(room, ui_locale: :en)
    open_message_editor
    expand_writing_profiles
    within("#ai-draft-panel .sd-ai-experience-profiles__choices") do
      click_button "Development"
    end
    assert_selector "#ai-draft-panel .sd-ai-room-preference-sync",
      text: "Saved to your account for this room", visible: :all, wait: 10
    within("#ai-draft-panel .sd-ai-room-preference-grid") do
      find("select[data-ai-draft-target='languageSelect'] + .sd-ui-select .sd-ui-select__trigger").click
      find("select[data-ai-draft-target='languageSelect'] + .sd-ui-select .sd-ui-select__option",
        text: "Russian", visible: true).click
      find("select[data-ai-draft-target='toneSelect'] + .sd-ui-select .sd-ui-select__trigger").click
      find("select[data-ai-draft-target='toneSelect'] + .sd-ui-select .sd-ui-select__option",
        text: "Warm", visible: true).click
    end
    assert_selector "#ai-draft-panel .sd-ai-room-preference-sync",
      text: "Saved to your account for this room", visible: :all, wait: 10
    preference = AiRoomWritingPreference.find_by!(user: users(:one), room: room)
    assert_nil preference.profile_id
    assert_equal "technical_summary", preference.writing_style
    assert_equal "ru", preference.language
    assert_equal "warm", preference.tone
    assert_selector "#ai-draft-panel [data-profile-id='custom'][aria-pressed='true']"
    assert_selector "#ai-draft-panel [data-ai-draft-target='profileCurrent']", text: "Custom"
    assert_no_selector "#ai-draft-panel [data-profile-id='personal']", visible: :all
    assert_equal 0, room.messages.count
    reservations = AiUsageReservation.count
    click_button "Business"
    assert_selector "#ai-draft-panel [data-profile-id='business'][aria-pressed='true']"
    assert_selector "#ai-draft-panel .sd-ai-room-preference-sync", text: "Saved to your account for this room", visible: :all, wait: 10
    within("#ai-draft-panel .sd-ai-room-preference-grid") do
      find("select[data-ai-draft-target='languageSelect'] + .sd-ui-select .sd-ui-select__trigger").click
      find("select[data-ai-draft-target='languageSelect'] + .sd-ui-select .sd-ui-select__option",
        text: "English", exact_text: true, visible: true).click
    end
    assert_selector "#ai-draft-panel [data-profile-id='business'][aria-pressed='true']"
    assert_selector "#ai-draft-panel .sd-ai-room-preference-sync", text: "Saved to your account for this room", visible: :all, wait: 10
    assert_equal "business", preference.reload.profile_id
    assert_equal "en", preference.language
    slot = AiRoomCustomWritingPreference.find_by!(user: users(:one), room: room)
    assert_equal "technical_summary", slot.writing_style
    assert_equal "ru", slot.language
    assert_equal "warm", slot.tone
    # A fresh browser has neither the active cache nor the inactive Custom.
    page.execute_script(<<~JS)
      localStorage.removeItem("turbo-chat:writing:v1:user:#{users(:one).id}:room:#{room.id}")
      localStorage.removeItem("turbo-chat:writing:v1:user:#{users(:one).id}:room:#{room.id}:custom:v1")
    JS
    visit room_path(room, ui_locale: :en)
    open_message_editor
    expand_writing_profiles
    assert_selector "#ai-draft-panel [data-profile-id='business'][aria-pressed='true']"
    click_button "Custom"
    assert_selector "#ai-draft-panel [data-profile-id='custom'][aria-pressed='true']"
    assert_selector "#ai-draft-panel .sd-ai-room-preference-sync", text: "Saved to your account for this room", visible: :all, wait: 10
    assert_equal "technical_summary", preference.reload.writing_style
    assert_equal "ru", preference.language
    assert_equal "warm", preference.tone
    assert_equal reservations, AiUsageReservation.count
    visit room_path(room, ui_locale: :en)
    open_message_editor
    expand_writing_profiles
    assert_equal "ru", find("#ai-draft-panel select[data-ai-draft-target='languageSelect']", visible: :all).value
    assert_equal "warm", find("#ai-draft-panel select[data-ai-draft-target='toneSelect']", visible: :all).value
    expand_ai_style(:draft)
    assert_selector "#ai-draft-panel button[data-preset-id='technical_summary'][aria-pressed='true']"
    assert_equal 0, room.messages.count
  end

end
