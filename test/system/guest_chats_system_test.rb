require "application_system_test_case"
require "warden/test/helpers"

class GuestChatsSystemTest < ApplicationSystemTestCase
  include Warden::Test::Helpers

  test "mobile visitor asks without login and sees the operator's manual reply" do
    Warden.test_mode!
    owner = users(:one)
    login_as owner, scope: :user
    visit guest_link_path
    address = find("#guest-url").value
    Capybara.using_session(:guest_chat) do
      page.current_window.resize_to(390, 844)
      visit address
      assert_text "A person will reply"
      assert_no_selector "#messages-container"
      fill_in "body", with: "Can I collect my order on Saturday?"
      find("button[aria-label='Send']").click
      assert_selector "ol li", text: "Can I collect my order on Saturday?"
    end
    room = GuestVisit.find_by!(operator: owner).room
    visit room_path(room, ui_locale: :en)
    assert_selector "#messages-container", text: "Can I collect my order on Saturday?"
    room.messages.create!(user: owner, origin: "manual", body: "Yes, the collection desk opens at 10.")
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
  ensure
    Warden.test_reset!
  end
end
