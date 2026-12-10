require "test_helper"

class LocalizedRoomSettingsSecondaryTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  test "room settings secondary labels preserve message and translation state across UI languages" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice,bob], "private_#{[alice.id,bob.id].sort.join('_')}")
    sign_in alice
    count = Message.count
    %w[en ru hy es].each do |locale|
      get room_path(room), params: { ui_locale: locale }
      assert_response :success
      assert_select "#incoming-translation-heading", text: I18n.t("ui.chat_compose.incoming_title", locale: locale)
      assert_select ".sd-chat-simple-preferences", count: 0
      assert_select "body[data-chat-ui-mode]", count: 0
      assert_select "button[data-ai-draft-target=quickUndo]", count: 1
      assert_select ".sd-chat-translation-settings select[data-incoming-translation-target=locale]", count: 1
      assert_select "input[data-incoming-translation-target=toggle][type=checkbox]", count: 1
      assert_select "#chat-text", count: 1
      assert_select "#sd-room-dialogue-automation[data-runtime-status=unavailable]", count: 1 do
        assert_select "summary strong", text: I18n.t("ui.dialogue_automation.title", locale: locale)
        assert_select "summary small", text: I18n.t("ui.dialogue_automation.unavailable", locale: locale)
        assert_select "dd[data-automation-mode=unavailable]", text: I18n.t("ui.dialogue_automation.modes.unavailable", locale: locale)
        assert_select "p.sd-room-automation-summary__note", text: /#{Regexp.escape(I18n.t("ui.dialogue_automation.release_blocked", locale: locale))}/
        assert_select "form, button, input, select, [data-controller]", count: 0
      end
      assert_select ".sd-ai-room-option--auto", count: 1
    end
    assert_equal count, Message.count
  end
end
