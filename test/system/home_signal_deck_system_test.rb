require "application_system_test_case"

class HomeSignalDeckSystemTest < ApplicationSystemTestCase
  def fresh_login(user)
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    assert_field "Email", wait: 10
    fill_in "Email", with: user.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
  end

  test "pilot privacy notice opens by keyboard and fits mobile and desktop themes" do
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit root_path(ui_locale: :ru)
    find("main .sd-privacy-link").send_keys(:enter)
    assert_current_path privacy_policy_path
    assert_selector "article h1", text: "Политика конфиденциальности"
    # The guest theme switch is hidden at compact widths. Select on
    # desktop and verify the stored preference on a fresh mobile visit.
    page.current_window.resize_to(1280, 900)
    assert_selector "nav button[data-theme-current]"
    original = find("html")["data-theme"]
    3.times do
      visit privacy_policy_path(ui_locale: :es)
      assert_selector "nav button[data-theme-current]"
      theme = find("html")["data-theme"]
      assert_selector "article h1", text: I18n.t!("ui.privacy.title", locale: :es)
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
      find("nav [data-theme-target='toggle']").click
      assert_no_selector "html[data-theme='#{theme}']", visible: :all
      selected = find("html")["data-theme"]

      page.current_window.resize_to(390, 844)
      visit privacy_policy_path(ui_locale: :hy)
      assert_selector "nav button[data-theme-current='#{selected}']", visible: :all
      assert_selector "html[data-theme='#{selected}']", visible: :all
      assert_selector "article h1", text: I18n.t!("ui.privacy.title", locale: :hy)
      assert_selector "article a[href^='mailto:']"
      assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth")
      page.current_window.resize_to(1280, 900)
    end
    assert_selector "html[data-theme='#{original}']", visible: :all
  ensure
    page.driver.browser.manage.delete_all_cookies
    page.current_window.resize_to(1400, 1000)
  end

  test "guest home provides truthful entry and working signup and login routes at mobile width" do
    page.current_window.resize_to(390, 844)
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit root_path
    assert_selector ".sd-home-hero--guest h1", text: "From conversation to an editable client brief."
    assert_selector ".sd-home-preview-badge", text: /private preview/
    assert_no_selector ".sd-home-hero--guest .sd-home-lede", visible: :all
    assert_no_selector ".sd-home-hero--guest .sd-home-dev-note", visible: :all
    assert_selector ".sd-home-intro", text: /Save a private brief, compare versions/
    assert_selector ".sd-home-intro__icon", count: 3
    assert_no_selector "main a[href='https://github.com/TheGor-365/turbo_chat']"
    assert_selector ".sd-home-release-details:not([open])"
    assert_no_text "Development release candidate only"
    find(".sd-home-release-details > summary").click
    assert_selector ".sd-home-release-details[open]", text: /Development release candidate only/
    find(".sd-home-release-details > summary").click
    assert_selector ".sd-home-release-details:not([open])"
    assert_no_selector ".sd-home-attention", visible: :all
    assert_operator page.evaluate_script("document.documentElement.scrollWidth"),
      :<=, page.evaluate_script("window.innerWidth")

    within("main") { click_link "Create account" }
    assert_current_path new_user_registration_path, ignore_query: true, wait: 10
    assert_field "Email"

    visit root_path
    within("main") { click_link "Log in" }
    assert_current_path new_user_session_path, ignore_query: true, wait: 10
    assert_field "Password"
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "signed in home lists currently joined rooms, never message snippets, and navigates to inbox" do
    alice, bob = users(:one), users(:two)
    direct = Room.create_private_room([alice, bob],
      "private_#{[alice.id, bob.id].sort.join('_')}")
    direct.messages.create!(user: bob, body: "Private Home Snippet Must Not Appear")
    outsider = User.create!(email: "home-chrome-other@example.test", password: "test-password-123")
    restricted = Room.create_private_room([bob, outsider],
      "private_#{[bob.id, outsider.id].sort.join('_')}")
    restricted.messages.create!(user: bob, body: "Restricted Home Snippet")

    fresh_login(alice)
    assert_selector ".sd-home-hero h1", text: "Conversations"
    assert_selector ".sd-home-create-disclosure"
    assert_selector ".sd-mobile-bottom-nav", visible: false
    assert_no_selector "nav.sd-nav .sd-nav__account", visible: true
    assert_selector ".sd-home-room[href='#{room_path(direct)}']"
    assert_no_selector ".sd-home-room[href='#{room_path(restricted)}']"
    assert_no_text "Private Home Snippet Must Not Appear"
    assert_no_text "Restricted Home Snippet"
    assert_selector ".sd-home-attention[href='#{notifications_path}']"

    page.current_window.resize_to(390, 844)
    assert_operator page.evaluate_script("document.documentElement.scrollWidth"),
      :<=, page.evaluate_script("window.innerWidth")
    assert_selector ".sd-mobile-bottom-nav a[href='#{rooms_path}']", text: "Search"
    assert_selector ".sd-mobile-bottom-nav a[href='#{notifications_path}']", text: "History"
    assert_selector ".sd-mobile-bottom-nav a[href='#{edit_user_registration_path}']", text: "Profile"
    theme_before = page.evaluate_script("document.documentElement.dataset.theme")
    theme_after = { "dark" => "light", "light" => "system", "system" => "dark" }.fetch(theme_before)
    find('.sd-nav__account > summary').click
    find('.sd-nav__account-menu button[data-theme-target="toggle"]').click
    find('.sd-nav__account > summary').click
    assert_selector "html[data-theme='#{theme_after}']", visible: :all
    find('.sd-nav__account > summary').click
    assert_selector ".sd-nav__account[open]"
    find(".sd-home-hero h1").click
    assert_no_selector ".sd-nav__account[open]"

    continue_path = URI.parse(find("main a.sd-home-room", match: :first)[:href]).path
    assert_selector ".sd-home-room[href='#{continue_path}']"
    assert_not_equal room_path(restricted), continue_path
    find("main a.sd-home-room", match: :first).click
    assert_current_path continue_path, ignore_query: true, wait: 10
    assert_selector "#messages-container", wait: 10
  ensure
    page.current_window.resize_to(1400, 1000)
  end
  test "signed-in messenger home creates a private group and enters it immediately" do
    alice = users(:one)
    fresh_login(alice)
    assert_selector ".sd-home-create-disclosure", visible: true
    find(".sd-home-create-disclosure > summary").click
    within ".sd-home-create-form--private" do
      fill_in "private_group[name]", with: "G1 Conversation Home QA"
      find("button[type='submit']").click
    end
    # Browser submission/redirect is asynchronous relative to Ruby test code.
    # Wait for the ACTUAL authorized conversation before querying persisted data;
    # failure to navigate must still fail this end-to-end acceptance.
    assert_selector "#messages-container", wait: 10
    created = Room.private_groups.find_by!(name: "G1 Conversation Home QA")
    assert_current_path room_path(created), ignore_query: true, wait: 10
    assert_equal alice.id, created.owner_id
    assert_equal 1, Room.private_groups.where(name: "G1 Conversation Home QA").count
    # B14 native membership popover must dismiss on outside pointer and Escape.
    find("#private-group-details > summary").click
    assert_selector "#private-group-details[open]"
    assert_selector "#private-group-details .sd-private-group-member-avatar", count: 1
    click_button "Switch conversation"
    assert_no_selector "#private-group-details[open]"
    assert_selector "#room-switcher-panel"
    find("#private-group-details > summary").click
    assert_no_selector "#room-switcher-panel"
    assert_selector "#private-group-details[open]"
    find("#private-group-details > summary").send_keys(:escape)
    assert_no_selector "#private-group-details[open]"
  end

end
