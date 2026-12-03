require "application_system_test_case"

class QuietDepthMessageSettingsSystemTest < ApplicationSystemTestCase
  test "one flat five-style picker keeps the draft unsent" do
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
    fill_in "chat-text", with: "Draft stays unsent."
    open_message_settings_from_launcher
    assert_selector "#ai-draft-panel[open] #ai-draft-title", text: "Message settings"
    reservation_count = AiUsageReservation.count
    assert_no_selector "#ai-draft-panel .sd-ai-style-shortcuts, #ai-draft-panel .sd-ai-style-details", visible: :all
    assert_selector "#ai-draft-panel .sd-ai-draft-presets > button", count: 5, visible: true
    assert_selector "#ai-draft-panel .sd-writing-translation-action [data-ai-draft-target='translateButton']", count: 1
    within("#ai-draft-panel .sd-ai-draft-presets") { click_button "Friendly" }
    assert_selector "#ai-draft-panel [data-preset-id='friendly'][aria-pressed='true']"
    assert_no_selector "#ai-draft-panel .sd-ai-style-summary", visible: :all
    assert_selector "#ai-draft-panel .sd-ai-draft-presets [aria-pressed='true']", count: 1
    within("#ai-draft-panel .sd-ai-draft-presets") { click_button "Technical Summary" }
    assert_selector "#ai-draft-panel .sd-ai-draft-presets [data-preset-id='technical_summary'][aria-pressed='true']"
    assert_selector "#ai-draft-panel .sd-ai-draft-presets [aria-pressed='true']", count: 1
    assert_field "chat-text", with: "Draft stays unsent."
    assert_equal 0, room.messages.reload.count
    assert_equal reservation_count, AiUsageReservation.count
    positions = page.evaluate_script(<<~JS)
      (() => {
        const finish = document.querySelector("#ai-draft-panel .sd-ai-ui-section--finish")
        const actions = document.querySelector("#ai-draft-panel .sd-ai-ui-section--actions")
        const rect = document.querySelector("#ai-draft-panel").getBoundingClientRect()
        return [Boolean(finish.compareDocumentPosition(actions) & Node.DOCUMENT_POSITION_FOLLOWING),
          rect.left >= 0 && rect.right <= innerWidth + 1,
          document.documentElement.scrollWidth <= innerWidth + 1]
      })()
    JS
    assert_equal [true, true, true], positions
    page.send_keys(:escape)
    assert_selector "#ai-draft-panel[hidden]", visible: :all
    assert_field "chat-text", with: "Draft stays unsent."
  end
end
