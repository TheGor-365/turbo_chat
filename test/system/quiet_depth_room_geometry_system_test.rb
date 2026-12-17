require "application_system_test_case"

class QuietDepthRoomGeometrySystemTest < ApplicationSystemTestCase
  test "room fills its pane and the original composer grip resizes an unsent draft" do
    original_size = page.driver.browser.manage.window.size
    page.driver.browser.manage.window.resize_to(1440, 900)
    room = Room.create_private_room([users(:one), users(:two)],
      "private_#{[users(:one).id, users(:two).id].sort.join('_')}")

    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    fill_in "Email", with: users(:one).email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
    visit room_path(room)

    assert_selector "#single_room .sd-conversation-header"
    depth = page.evaluate_script(<<~JS)
      (() => {
        const root = document.documentElement
        const original = root.getAttribute("data-theme")
        const viewport = document.querySelector("#messages")
        const composer = document.querySelector(".sd-message-composer")
        try {
          return ["dark", "light"].map(theme => {
            root.setAttribute("data-theme", theme)
            const style = getComputedStyle(viewport)
            return {
              theme,
              color: style.backgroundColor,
              radial: style.backgroundImage.includes("radial-gradient"),
              linear: style.backgroundImage.includes("linear-gradient"),
              scrolls: style.overflowY === "auto",
              singleCanvas: getComputedStyle(document.querySelector("#messages-container")).backgroundImage === "none" &&
                getComputedStyle(document.querySelector("#messages-container")).backgroundColor === "rgba(0, 0, 0, 0)",
              rounded: ["borderTopLeftRadius", "borderTopRightRadius",
                "borderBottomLeftRadius", "borderBottomRightRadius"].every(key => style[key] === "16px"),
              composerUnaffected: !getComputedStyle(composer).backgroundImage.includes("radial-gradient")
            }
          })
        } finally {
          if (original === null) root.removeAttribute("data-theme")
          else root.setAttribute("data-theme", original)
        }
      })()
    JS
    assert_equal ["rgb(5, 8, 16)", "rgb(223, 230, 239)"], depth.map { |row| row.fetch("color") }
    depth.each do |row|
      %w[radial linear scrolls rounded singleCanvas composerUnaffected].each do |key|
        assert_equal true, row.fetch(key), row.inspect
      end
    end

    grip_selector = '.sd-composer-editor-field .sd-quick-beautify-grip[data-resize-editor="manual"]'
    assert_selector grip_selector, visible: true

    metrics = page.evaluate_script(<<~JS)
      (() => {
        const bounds = selector => document.querySelector(selector).getBoundingClientRect()
        const main = bounds("#room_container")
        const room = bounds("#single_room")
        const input = getComputedStyle(document.querySelector("#chat-text"))
        const composer = getComputedStyle(document.querySelector(".sd-message-composer"))
        return {
          roomFillsPane: room.width >= main.width - 72,
          borderlessComposer: parseFloat(composer.borderTopWidth) === 0,
          originalBorderlessInput: parseFloat(input.borderTopWidth) === 0,
          noDocumentOverflow: document.documentElement.scrollWidth <= window.innerWidth
        }
      })()
    JS
    metrics.each { |name, ok| assert_equal true, ok, "#{name} failed: #{metrics.inspect}" }

    before = page.evaluate_script('document.querySelector("#chat-text").getBoundingClientRect().height')
    find(grip_selector).send_keys(:arrow_up)
    after = page.evaluate_script('document.querySelector("#chat-text").getBoundingClientRect().height')
    assert_operator after, :>, before + 10
    fill_in "chat-text", with: "Unsent message — no AI request"
    after_typing = page.evaluate_script('document.querySelector("#chat-text").getBoundingClientRect().height')
    assert_in_delta after, after_typing, 3
    assert_selector ".sd-quick-beautify-panel[hidden]", visible: :all
    assert_equal 0, room.messages.count
  ensure
    if original_size
      page.driver.browser.manage.window.resize_to(original_size.width, original_size.height)
    end
  end

  test "room settings sections use the full dialog content width without overflow" do
    original_size = page.driver.browser.manage.window.size
    page.driver.browser.manage.window.resize_to(1680, 900)
    room = Room.create_private_room([users(:one), users(:two)],
      "private_#{[users(:one).id, users(:two).id].sort.join('_')}")

    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    fill_in "Email", with: users(:one).email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
    visit room_path(room, ui_locale: :en)

    open_message_settings_from_launcher
    click_button "Room settings"
    assert_selector "#ai-room-settings[open]", wait: 10
    assert_selector "#ai-room-settings .sd-ai-room-group--options", visible: true
    assert_selector "#ai-room-settings .sd-room-settings-more", visible: true
    assert_no_selector "#ai-room-settings .sd-ai-experience-profiles", visible: :all
    assert_no_selector "#ai-room-settings [data-ai-draft-target='preset']", visible: :all

    metrics = page.evaluate_script(<<~JS)
      (() => {
        const box = selector => document.querySelector(selector).getBoundingClientRect()
        const dialog = box("#ai-room-settings")
        const content = box("#ai-room-settings .sd-room-settings-content")
        // UX2 moved personal controls to Message settings. Measure the
        // actual remaining room zones, not the deleted profile section.
        const selectors = [".sd-room-settings-content", ".sd-ai-room-group--options", ".sd-room-settings-more"]
        const sectionsAligned = selectors.slice(1).map(selector =>
          box("#ai-room-settings " + selector)).every(rect =>
            Math.abs(rect.left - content.left) <= 4 &&
            Math.abs(rect.width - content.width) <= 4)
        return {
          sectionsAligned,
          widths: selectors.map(selector => {
            const rect = box("#ai-room-settings " + selector)
            return {
              selector, wideEnough: rect.width >= dialog.width - 72,
              contained: rect.left >= dialog.left - 1 && rect.right <= dialog.right + 1
            }
          }),
          noDocumentOverflow: document.documentElement.scrollWidth <= innerWidth + 1
        }
      })()
    JS
    assert_no_selector "#ai-room-settings .sd-room-settings-current", visible: true
    assert_equal true, metrics.fetch("sectionsAligned"), metrics.inspect
    assert_equal true, metrics.fetch("noDocumentOverflow"), metrics.inspect
    assert_selector "#ai-room-settings .sd-unified-sheet__heading", text: "Room settings", visible: true
    metrics.fetch("widths").each do |row|
      assert_equal true, row.fetch("wideEnough"), row.inspect
      assert_equal true, row.fetch("contained"), row.inspect
    end
    find("#ai-room-settings .sd-workspace-tabs button[data-workspace-tab='instructions']").click
    assert_selector "#ai-room-settings[data-view='instructions'] .sd-room-ai-instructions", visible: true
    assert_equal 0, room.messages.count
  ensure
    if original_size
      page.driver.browser.manage.window.resize_to(original_size.width, original_size.height)
    end
  end
end
