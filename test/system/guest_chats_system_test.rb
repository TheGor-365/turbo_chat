require "application_system_test_case"
require "warden/test/helpers"

class GuestChatsSystemTest < ApplicationSystemTestCase
  include Warden::Test::Helpers

  test "operator can cancel then end a guest session while retaining history" do
    Warden.test_mode!
    owner = users(:one)
    login_as owner, scope: :user
    visit guest_link_path
    address = find("#guest-url").value
    Capybara.using_session(:guest_chat) do
      page.current_window.resize_to(390, 844)
      visit "#{address}?ui_locale=ru"
      assert_text "Ответит сотрудник"
      assert_button "Позвать сотрудника"
      assert page.evaluate_script("document.documentElement.scrollWidth <= innerWidth")
      if ENV["PILOT_REVIEW_FRAMES"] == "1"
        directory = Rails.root.join("tmp", "pilot-review")
        FileUtils.mkdir_p(directory)
        page.driver.browser.save_screenshot(directory.join("guest-start-ru.png").to_s)
      end
      click_button "Позвать сотрудника"
      assert_selector "ol li", text: "Хочу поговорить с сотрудником."
      assert_no_button "Позвать сотрудника"
      page.refresh
      assert_selector "ol li", count: 1
      assert_no_button "Позвать сотрудника"
      fill_in "body", with: "Do you offer local delivery?"
      click_button "ИИ-помощник"
      assert_selector "#sd-confirm-dialog[open]", text: "включая предыдущие"
      find("#sd-confirm-dialog[open]").send_keys(:escape)
      assert_no_selector "#sd-confirm-dialog[open]"
      assert_button "ИИ-помощник"
      click_button "ИИ-помощник"
      find("#sd-confirm-dialog[open] [data-confirm-accept]").click
      assert_text "История разрешена"
      assert_field "body", with: "Do you offer local delivery?"
      if ENV["PILOT_REVIEW_FRAMES"] == "1"
        page.driver.browser.save_screenshot(directory.join("guest-assistant-ru.png").to_s)
      end
      click_button "Отозвать"
      find("#sd-confirm-dialog[open] [data-confirm-accept]").click
      assert_button "ИИ-помощник"
      assert_field "body", with: "Do you offer local delivery?"
      find("button[aria-label='Отправить']").click
      assert_selector "ol li", text: "Do you offer local delivery?"
    end
    room = GuestVisit.find_by!(operator: owner).room
    page.current_window.resize_to(390, 844)
    visit room_path(room, ui_locale: :en)
    assert_selector ".sd-guest-access", text: "Guest access active"
    assert_selector "#messages-container", text: "Do you offer local delivery?"
    assert_selector "#messages-container", text: "Хочу поговорить с сотрудником."
    assert_selector "#chat-text"
    assert page.evaluate_script("document.querySelector('.sd-guest-access').scrollWidth <= innerWidth")
    directory = Rails.root.join("tmp", "pilot-review")
    if ENV["PILOT_REVIEW_FRAMES"] == "1"
      FileUtils.mkdir_p(directory)
      page.driver.browser.save_screenshot(directory.join("operator-active.png").to_s)
    end
    click_button "End access"
    assert_selector "#sd-confirm-dialog[open]"
    find("#sd-confirm-dialog[open]").send_keys(:escape)
    assert_no_selector "#sd-confirm-dialog[open]"
    assert_nil GuestVisit.find_by!(room: room).revoked_at
    click_button "End access"
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    assert_selector ".sd-guest-access", text: "Guest access ended"
    assert_no_selector "#chat-text"
    Capybara.using_session(:guest_chat) do
      assert_no_selector "textarea", wait: 12
      assert_no_selector "ol li"
    end
    page.refresh
    assert_selector ".sd-guest-access", text: "Guest access ended"
    assert_selector "#messages-container", text: "Do you offer local delivery?"
    assert_no_button "End access"
    assert_no_selector "#chat-text"
    if ENV["PILOT_REVIEW_FRAMES"] == "1"
      page.driver.browser.save_screenshot(directory.join("operator-ended.png").to_s)
    end
  ensure
    Warden.test_reset!
    page.current_window.resize_to(1400, 1000)
  end

  test "mobile visitor asks without login and sees the operator's manual reply" do
    Warden.test_mode!
    owner = users(:one)
    login_as owner, scope: :user
    visit guest_link_path
    address = find("#guest-url").value
    Capybara.using_session(:guest_chat) do
      page.current_window.resize_to(390, 844)
      visit "#{address}?ui_locale=en"
      assert_text "A person will reply"
      assert_button "Request a person"
      assert_no_selector "#messages-container"
      fill_in "body", with: "Can I collect my order on Saturday?"
      assert_no_button "Request a person"
      writes = []
      record = lambda do |*args|
        data = args.last
        writes << [data[:action], data[:status], data[:exception]&.first] if data[:controller] == "GuestChatsController"
      end
      ActiveSupport::Notifications.subscribed(record, "process_action.action_controller") do
        find("button[aria-label='Send']").click
        assert has_selector?("ol li", text: "Can I collect my order on Saturday?", wait: 10),
          "Guest form and redirect: #{writes.inspect}"
      end
    end
    room = GuestVisit.find_by!(operator: owner).room
    visit room_path(room, ui_locale: :en)
    assert_selector "#messages-container", text: "Can I collect my order on Saturday?"
    fill_in "chat-text", with: "Yes, the collection desk opens at 10."
    click_button "Send"
    assert_selector "#messages-container", text: "the collection desk opens at 10", wait: 10
    Capybara.using_session(:guest_chat) do
      assert_selector "ol li[data-own='false']", text: "the collection desk opens at 10", wait: 12
      assert page.evaluate_script("document.documentElement.scrollWidth <= innerWidth")
      if ENV["PILOT_REVIEW_FRAMES"] == "1"
        directory = Rails.root.join("tmp", "pilot-review")
        FileUtils.mkdir_p(directory)
        page.driver.browser.save_screenshot(directory.join("guest-chat-en.png").to_s)
      end
      click_button "End"
      find("#sd-confirm-dialog[open] [data-confirm-accept]").click
      assert_no_selector "ol li"
      assert_selector "textarea"
    end
    assert GuestVisit.find_by!(room: room).revoked_at
    assert_selector ".sd-guest-access", text: "Guest access ended", wait: 12
  ensure
    Warden.test_reset!
  end
end
