require "application_system_test_case"

class ConversationToolsSystemTest < ApplicationSystemTestCase
  setup do
    @jack = users(:one)
    @eric = users(:two)
    @room = Room.create_private_room([@jack, @eric],
      "private_#{[@jack.id, @eric.id].sort.join('_')}")
  end

  def sign_in
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    fill_in "Email", with: @jack.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, wait: 10
  end

  test "status and search are always visible; secondary tools open only on click and close on Escape" do
    sign_in
    visit room_path(@room)
    fill_in "chat-text", with: "Unsent draft stays where it is"
    assert_selector ".sd-conversation-toolbar .realtime-health", visible: true
    assert_selector ".sd-conversation-toolbar button[aria-label='Search messages']", visible: true
    assert_selector "#conversation-tools-panel[hidden]", visible: :all
    assert_no_selector "#conversation-tools-panel", visible: true

    trigger = find("button[aria-label='Conversation tools']")
    trigger.hover
    sleep 0.4
    assert_no_selector "#conversation-tools-panel", visible: true
    assert_equal "false", trigger["aria-expanded"]

    trigger.click
    assert_selector "#conversation-tools-panel:not([hidden])", visible: true
    assert_equal "true", trigger["aria-expanded"]
    within "#conversation-tools-panel" do
      assert_button "Mute alerts"
      assert_button "Sync messages"
      assert_link "AI workspace"
      assert_link "Review document"
    end
    assert_field "chat-text", with: "Unsent draft stays where it is"
    find("button[aria-label='Conversation tools']").send_keys(:escape)
    assert_selector "#conversation-tools-panel[hidden]", visible: :all
    assert_equal "false", find("button[aria-label='Conversation tools']")["aria-expanded"]
    assert_equal 0, @room.messages.count
  end

  test "mute and unmute from the menu keep the menu row after Turbo Stream replacement" do
    sign_in
    visit room_path(@room)
    click_button "Conversation tools"
    within "#conversation-tools-panel" do
      click_button "Mute alerts"
    end
    within "#conversation-tools-panel" do
      assert_button "Unmute alerts", wait: 10
      assert_selector ".sd-conversation-tools__notification .sd-conversation-tools__row"
      click_button "Unmute alerts"
      assert_button "Mute alerts", wait: 10
    end
    assert_equal false, ConversationNotificationPreference.muted_for?(@jack, @room)
  end

  test "people search is collapsed while chatting and expanded on inbox or deliberate click" do
    sign_in
    visit rooms_path
    assert_selector "#side_panel .sd-people-disclosure[open]"
    assert_field "Find people by display name", visible: true

    visit room_path(@room)
    assert_selector "#side_panel .sd-people-disclosure:not([open])", visible: :all
    assert_no_field "Find people by display name", visible: true
    assert_selector "#direct-rooms", visible: true

    find("#sd-users-title").click
    assert_selector "#side_panel .sd-people-disclosure[open]"
    assert_field "Find people by display name", visible: true
    assert_selector "#messages-container", visible: true
  end

  test "header has one framed action rail and bounded search at narrow widths" do
    group = Room.create!(name: "QA Orders Review", kind: "private_group", is_private: true, owner: @jack)
    group.participants.create!(user: @jack, group_role: "owner")
    group.participants.create!(user: @eric, group_role: "member")
    sign_in
    [group, @room].each do |room|
      visit room_path(room)
      assert_selector ".sd-header-actions > .realtime-health"
      assert_selector ".sd-header-actions .sd-command-trigger"
      assert_selector ".sd-header-actions .sd-conversation-tools__trigger"
      assert_selector ".sd-brand__mark img[src='/favicon.svg?v=h26']"
      assert_selector "head link[rel='icon'][href='/favicon.svg?v=h26']", visible: :all
      [320, 360, 390, 400, 430, 600, 768, 1440].each do |width|
        page.current_window.resize_to(width, 793)
        # The icon-only trigger's accessible name is not its title or
        # visible text. Capybara's default button locator need not use aria-label.
        # Keep the actual pointer click and require the visible enabled control.
        trigger = find(".sd-header-actions button.sd-command-trigger[aria-label='Search messages']:not([disabled])", visible: true)
        puts "QA_HEADER_SEARCH #{room.kind} requested=#{width} viewport=#{page.evaluate_script('innerWidth')}"
        trigger.click
        assert_selector "#message-search-panel:not([hidden])", visible: true
        assert_selector "#message-search-panel input[type='search'][aria-label='Search messages']", visible: true
        geometry = page.evaluate_script(<<~JS)
          (() => {
            const header = document.querySelector(".sd-conversation-header")
            const rail = header.querySelector(".sd-header-actions")
            const rect = el => {
              const r = el.getBoundingClientRect()
              return { left:r.left, right:r.right, height:r.height, width:r.width, top:r.top }
            }
            const title = header.querySelector(".sd-room-switcher__trigger")
            const roster = header.querySelector(".sd-private-group-details__trigger")
            const panel = header.querySelector("#message-search-panel")
            const input = panel.querySelector("input")
            const close = panel.querySelector(".sd-command-close")
            return {viewport:innerWidth, scrollWidth:document.documentElement.scrollWidth,
              header:rect(header), rail:rect(rail), title:rect(title),
              roster:roster && rect(roster), panel:rect(panel), input:rect(input), close:rect(close),
              titleWeight:getComputedStyle(title).fontWeight,
              titleSize:getComputedStyle(title).fontSize,
              controls:[...rail.querySelectorAll(".realtime-health,.sd-command-trigger,.sd-conversation-tools__trigger")].map(rect)}
          })()
        JS
        assert_operator geometry.fetch("scrollWidth"), :<=, geometry.fetch("viewport") + 1, geometry.inspect
        assert_operator geometry.dig("panel", "left"), :>=, geometry.dig("header", "left") - 1, geometry.inspect
        assert_operator geometry.dig("panel", "right"), :<=, geometry.dig("header", "right") + 1, geometry.inspect
        assert_operator geometry.dig("panel", "left"), :>=, -1, geometry.inspect
        assert_operator geometry.dig("panel", "right"), :<=, geometry.fetch("viewport") + 1, geometry.inspect
        assert_operator geometry.dig("input", "width"), :>, 0
        assert_operator geometry.dig("close", "width"), :>=, 44
        assert_operator geometry.dig("close", "right"), :<=, geometry.dig("panel", "right")
        assert_equal "400", geometry.fetch("titleWeight")
        assert_equal "12px", geometry.fetch("titleSize")
        assert_in_delta 44, geometry.dig("rail", "height"), 1
        assert_in_delta 44, geometry.dig("title", "height"), 1
        assert_in_delta 44, geometry.dig("roster", "height"), 1 if room.private_group?
        assert_operator geometry.dig("title", "width"), :>=, 44
        assert_operator geometry.dig("rail", "right"), :<=, geometry.dig("header", "right") + 1
        geometry.fetch("controls").each do |control|
          assert_operator control.fetch("width"), :>=, 44
          assert_in_delta 44, control.fetch("height"), 1
          assert_in_delta geometry.dig("rail", "top"), control.fetch("top"), 1
        end
        find("#message-search-panel input").send_keys(:escape)
        assert_selector "#message-search-panel[hidden]", visible: :all
        assert_equal "false", find(".sd-command-trigger")["aria-expanded"]
        assert_selector "#chat-text", visible: true
      end
    end
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "tools menu stays inside a 320px mobile viewport without hiding ordinary messages" do
    sign_in
    page.current_window.resize_to(320, 720)
    visit room_path(@room)
    assert_selector ".sd-conversation-name", visible: true
    click_button "Conversation tools"
    assert_selector "#conversation-tools-panel:not([hidden])"
    geometry = page.evaluate_script(<<~JS)
      (() => {
        const menu = document.querySelector("#conversation-tools-panel").getBoundingClientRect()
        return { left: menu.left, right: menu.right, width: innerWidth,
          scrollWidth: document.documentElement.scrollWidth }
      })()
    JS
    assert_operator geometry.fetch("left"), :>=, -1
    assert_operator geometry.fetch("right"), :<=, geometry.fetch("width") + 1
    assert_operator geometry.fetch("scrollWidth"), :<=, geometry.fetch("width") + 1
    assert_selector "#chat-text", visible: true
  ensure
    page.current_window.resize_to(1400, 1000)
  end
end
