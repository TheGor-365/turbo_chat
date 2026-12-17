require "application_system_test_case"

class PersonalAiBlockedActionsSystemTest < ApplicationSystemTestCase
  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    snapshot = AiWorkspace::PersonalEnablement.read(actor: @alice)
    AiWorkspace::PersonalEnablement.write(actor: @alice, enabled: false,
      expected_revision: snapshot.revision)
  end

  test "four locales explain blocked Answer and Beautify without a provider call or Send" do
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    fill_in "Email", with: @alice.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10

    draft = "Synthetic QA: quantity=2 disappeared after permitted-params filtering."
    %w[en ru hy es].each_with_index do |locale, index|
      visit room_path(@room, ui_locale: locale)
      assert_selector ".msg-form[data-personal-ai-enabled='false']", wait: 10
      # Locale navigation preserves the human draft; deliberately clear it
      # to exercise the empty-composer Answer action in each language.
      assert_field "chat-text", with: index.zero? ? "" : draft
      fill_in "chat-text", with: "" unless index.zero?
      assert_selector ".sd-ai-answer-entry:not([disabled])"
      find(".sd-ai-answer-entry").click
      assert_selector "[data-personal-ai-readiness-target='actionHint']:not([hidden])",
        text: I18n.t("ui.personal_ai_enablement.messages.answer_off", locale: locale)
      assert_selector ".sd-account-hint a[target='_blank'][rel~='noopener']",
        text: I18n.t("ui.personal_ai_enablement.title", locale: locale)

      fill_in "chat-text", with: draft
      assert_selector ".sd-quick-beautify-trigger:not([disabled])"
      find(".sd-quick-beautify-trigger").click
      assert_selector "[data-personal-ai-readiness-target='actionHint']:not([hidden])",
        text: I18n.t("ui.personal_ai_enablement.messages.beautify_off", locale: locale)
      assert_field "chat-text", with: draft
      assert_no_selector ".sd-quick-beautify-panel:not([hidden])"
      assert_no_selector ".sd-ai-answer-result:not([hidden])"
      assert_equal 0, @room.messages.count
      assert_equal 0, AiUsageReservation.count
    end
  end
end
