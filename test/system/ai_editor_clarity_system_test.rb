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
      click_button "Edit unsent message"
    end
    assert_selector "#ai-draft-panel[open]"
  end

  test "work styles are visible as six icon cards, with a clear hierarchy and unchanged writing switches" do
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
      assert_selector "#ai-draft-panel .sd-writing-translation-action [data-preset-id='translate_preserving_tone']", count: 1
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
      assert_selector "#ai-draft-panel .sd-ai-style-summary", text: "Friendly"
      assert_no_selector "#ai-draft-panel .sd-ai-style-summary", text: "Warm and natural"

      click_button "Room settings"
      expand_ai_style(:room)
      assert_selector "#ai-room-settings .sd-ai-room-presets button", count: 6, visible: true
      assert_selector "#ai-room-settings .sd-ai-room-presets .sd-ai-preset-glyph", count: 6
      assert_selector "#ai-room-settings .sd-ai-room-group--options", text: "Writing assistance"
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
        const buttons = [...panel.querySelectorAll(".sd-ai-draft-presets button")]
        const box = panel.getBoundingClientRect()
        return box.left >= -1 && box.right <= innerWidth + 1 &&
          box.height <= innerHeight - 12 &&
          buttons.every(el => {
            const r = el.getBoundingClientRect()
            return r.left >= box.left - 1 && r.right <= box.right + 1
          }) &&
          document.documentElement.scrollWidth <= innerWidth + 1
      })()
    JS
    click_button "Close draft review"
    assert_field "chat-text", with: "Unsent preview"
    assert_equal 0, room.messages.count
  ensure
    page.current_window.resize_to(*original) if original
  end
  test "room settings show consistent icon sections and a responsive six-column style grid" do
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      login_for_editor(users(:one))
      visit room_path(room)
      fill_in "chat-text", with: "Keep this draft"
    open_message_editor
    click_button "Room settings"

    assert_selector "#ai-room-settings .sd-room-settings-content"
    # The redundant introductory box is intentionally gone. Keep one
    # accessible heading and an icon-led six-card selector instead.
    assert_no_selector "#ai-room-settings .sd-room-settings-intro"
    assert_selector "#ai-room-settings .sd-ai-room-group--style .sd-ai-ui-heading__icon .sd-icon"
    assert_no_selector "#ai-room-settings .sd-ai-room-group--style .sd-ai-ui-heading p"
    expand_ai_style(:room)
    assert_selector "#ai-room-settings .sd-ai-room-presets button", count: 6, visible: true
    assert_selector "#ai-room-settings .sd-ai-room-group--options", text: "Writing assistance"
    assert_selector "#ai-room-settings .sd-ai-room-option--spell [role='switch']", count: 1
    assert_selector "#ai-room-settings .sd-ai-room-option--smart [role='switch']", count: 1
    assert_selector "#ai-room-settings .sd-ai-room-option--auto [role='switch']", count: 1

    assert_selector "#ai-room-settings .sd-room-settings-fold--translation:not([open])"
    assert_selector "#ai-room-settings .sd-room-settings-fold--display:not([open])"
    assert_selector "#ai-room-settings .sd-room-settings-fold__icon .sd-icon", count: 2
    # Verify actual card layout rather than parsing grid-template-columns,
    # which may serialize differently across browser engines and widths.
    layout = page.evaluate_script(<<~JS)
      (() => {
        const content = document.querySelector("#ai-room-settings .sd-room-settings-content")
        const main = document.querySelector("#ai-room-settings")
        const cards = Array.from(document.querySelectorAll("#ai-room-settings .sd-ai-room-presets > button"))
        const rects = cards.map(card => card.getBoundingClientRect())
        // Hover/focus transitions shift individual cards by several pixels.
        // The actual grid column positions and card containment define layout.
        const tolerance = 2
        const expectedColumns = window.innerWidth <= 620 ? 2 : (window.innerWidth <= 920 ? 3 : 6)
        const xPositions = [...new Set(cards.map(card => Math.round(card.offsetLeft)))]
        const columnWidths = getComputedStyle(document.querySelector("#ai-room-settings .sd-ai-room-presets")).gridTemplateColumns.split(" ").filter(Boolean)
        const sameRow = xPositions.length === expectedColumns && columnWidths.length === expectedColumns
        const nextRow = rects.every(rect => rect.left >= content.getBoundingClientRect().left - tolerance &&
          rect.right <= content.getBoundingClientRect().right + tolerance)
        return {
          fitsContent: content.getBoundingClientRect().width <= main.getBoundingClientRect().width + tolerance,
          fitsDialog: content.getBoundingClientRect().right <= main.getBoundingClientRect().right + tolerance,
          sameRow,
          nextRow,
          expectedColumns,
          gridColumns: getComputedStyle(document.querySelector("#ai-room-settings .sd-ai-room-presets")).gridTemplateColumns,
          xPositions,
          paintedTops: rects.map(rect => Math.round(rect.top)),
          viewport: window.innerWidth
        }
      })()
    JS
    assert_equal true, layout.fetch("fitsContent"), layout.inspect
    assert_equal true, layout.fetch("fitsDialog"), layout.inspect
    assert_equal true, layout.fetch("sameRow"), layout.inspect
    assert_equal true, layout.fetch("nextRow"), layout.inspect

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

    find("#ai-room-settings .sd-room-settings-fold--display > summary").click
    assert_selector "input[data-simple-chat-target='detailToggle']", visible: true
    click_button "Close writing settings"
    assert_field "chat-text", with: "Keep this draft"
    assert_equal 0, room.messages.count
    end
  end

  test "320px room settings keep categories and cards inside the viewport" do
    original = page.current_window.size
    page.current_window.resize_to(320, 720)
    login_for_editor(users(:one))
    visit room_path(room)
    open_message_editor
    find("#ai-draft-panel .sd-workspace-tabs [data-workspace-tab='room']").click
    assert_selector "#ai-room-settings[open]"

    assert_selector "#ai-room-settings .sd-room-settings-content"
    expand_ai_style(:room)
    geometry = page.evaluate_script(<<~JS)
      (() => {
        const dialog = document.querySelector("#ai-room-settings").getBoundingClientRect()
        const content = document.querySelector("#ai-room-settings .sd-room-settings-content").getBoundingClientRect()
        const presets = [...document.querySelectorAll("#ai-room-settings .sd-ai-room-presets button")]
        const columns = getComputedStyle(document.querySelector("#ai-room-settings .sd-ai-room-presets")).gridTemplateColumns
        const rowOffsets = presets.map(el => el.offsetTop)
        const distinctLefts = [...new Set(presets.map(el => Math.round(el.offsetLeft)))]
        // Hover/focus moves an individual card by up to 6px; only check
        // that the three pairs occupy successive rows with two columns.
        const twoColumns = presets.length === 6 && distinctLefts.length === 2 &&
          Math.abs(rowOffsets[0] - rowOffsets[1]) <= 9 &&
          Math.abs(rowOffsets[2] - rowOffsets[3]) <= 9 &&
          Math.abs(rowOffsets[4] - rowOffsets[5]) <= 9 &&
          Math.min(rowOffsets[2], rowOffsets[3]) > Math.max(rowOffsets[0], rowOffsets[1]) + 30 &&
          Math.min(rowOffsets[4], rowOffsets[5]) > Math.max(rowOffsets[2], rowOffsets[3]) + 30
        const fits = presets.every(el => {
          const r = el.getBoundingClientRect()
          return r.left >= content.left - 1 && r.right <= content.right + 1
        })
        return {
          valid: dialog.left >= -1 && dialog.right <= innerWidth + 1 &&
            content.left >= dialog.left - 1 && content.right <= dialog.right + 1 &&
            twoColumns && fits,
          viewport: innerWidth, columns, rowOffsets, distinctLefts,
          dialog: [dialog.left, dialog.right],
          content: [content.left, content.right],
          presets: presets.map(el => [el.getBoundingClientRect().left, el.getBoundingClientRect().right])
        }
      })()
    JS
    assert_equal true, geometry.fetch("valid"), geometry.inspect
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

    # Fixed columns avoid sideways repositioning of the other card on expansion.
    assert_equal true, page.evaluate_script(<<~JS)
      (() => {
        const group = document.querySelector("#ai-room-settings .sd-room-settings-more")
        const fold = group.querySelector(".sd-room-settings-fold--translation")
        const style = getComputedStyle(fold, "::details-content")
        return getComputedStyle(group).gridTemplateColumns.split(" ").length === 2 &&
          getComputedStyle(fold).gridColumnEnd === "auto" &&
          style.transitionProperty.includes("block-size")
      })()
    JS

    find("#ai-room-settings .sd-room-settings-fold--translation > summary").click
    assert_selector "#ai-room-settings .sd-room-settings-fold--translation[open]"
    assert_selector ".sd-chat-translation-settings__select .sd-ui-select__trigger", visible: true
    find("#ai-room-settings .sd-room-settings-fold--translation > summary").click
    assert_selector "#ai-room-settings .sd-room-settings-fold--translation:not([open])"

    find("#ai-room-settings .sd-room-settings-fold--display > summary").click
    assert_selector "input[data-simple-chat-target='detailToggle']", visible: true
    find("#ai-room-settings .sd-room-settings-fold--display > summary").click
    assert_selector "#ai-room-settings .sd-room-settings-fold--display:not([open])"

    assert_field "chat-text", with: "Keep this message unsent"
    assert_equal 0, room.messages.count
  end


  test "writing profile is restored from the server after clearing browser storage" do
    login_for_editor(users(:one))
    visit room_path(room, ui_locale: :en)
    open_message_editor
    click_button "Room settings"
    within("#ai-room-settings .sd-ai-experience-profiles__choices") do
      click_button "Business"
    end
    assert_selector "#ai-room-settings .sd-ai-room-preference-sync",
      text: "Saved to your account for this room", wait: 10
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
    click_button "Room settings"
    assert_selector "#ai-room-settings button[data-profile-id='business'][aria-pressed='true']"
    expand_ai_style(:room)
    assert_selector "#ai-room-settings button[data-preset-id='professional_client_reply'][aria-pressed='true']"
    assert_equal 0, room.messages.count
  end

  test "language and custom tone persist without permission to generate or send" do
    login_for_editor(users(:one))
    visit room_path(room, ui_locale: :en)
    open_message_editor
    click_button "Room settings"
    within("#ai-room-settings .sd-ai-experience-profiles__choices") do
      click_button "Development"
    end
    assert_selector "#ai-room-settings .sd-ai-room-preference-sync",
      text: "Saved to your account for this room", wait: 10
    within("#ai-room-settings .sd-ai-room-preference-grid") do
      find("select[data-ai-draft-target='languageSelect'] + .sd-ui-select .sd-ui-select__trigger").click
      find("select[data-ai-draft-target='languageSelect'] + .sd-ui-select .sd-ui-select__option",
        text: "Russian", visible: true).click
      find("select[data-ai-draft-target='toneSelect'] + .sd-ui-select .sd-ui-select__trigger").click
      find("select[data-ai-draft-target='toneSelect'] + .sd-ui-select .sd-ui-select__option",
        text: "Warm", visible: true).click
    end
    assert_selector "#ai-room-settings .sd-ai-room-preference-sync",
      text: "Saved to your account for this room", wait: 10
    preference = AiRoomWritingPreference.find_by!(user: users(:one), room: room)
    assert_nil preference.profile_id
    assert_equal "technical_summary", preference.writing_style
    assert_equal "ru", preference.language
    assert_equal "warm", preference.tone
    assert_equal 0, room.messages.count
    visit room_path(room, ui_locale: :en)
    open_message_editor
    click_button "Room settings"
    assert_equal "ru", find("#ai-room-settings select[data-ai-draft-target='languageSelect']", visible: :all).value
    assert_equal "warm", find("#ai-room-settings select[data-ai-draft-target='toneSelect']", visible: :all).value
    expand_ai_style(:room)
    assert_selector "#ai-room-settings button[data-preset-id='technical_summary'][aria-pressed='true']"
    assert_equal 0, room.messages.count
  end

end
