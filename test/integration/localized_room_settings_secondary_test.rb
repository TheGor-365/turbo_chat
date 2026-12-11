require "test_helper"

class LocalizedRoomSettingsSecondaryTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers
  test "room settings secondary labels preserve message and translation state across UI languages" do
    alice, bob = users(:one), users(:two)
    room = Room.create_private_room([alice,bob], "private_#{[alice.id,bob.id].sort.join('_')}")
    sign_in alice
    counts = [Message.count, Notification.count, AiDialoguePolicyRevision.count,
      AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialogueSimulation.count]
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
        # Initial product HTML exposes no active mutation or persisted terms.
        # Only the authorized GET can unlock the exact review/decision controls.
        assert_select "form, a, [data-turbo-method]", count: 0
        assert_select "[data-controller]", count: 2
        assert_select "input[name], select[name], textarea, button[type=submit]", count: 0
        assert_select "#sd-dialogue-product-status[data-controller='dialogue-product-status']", count: 1 do |nodes|
          assert_equal room_ai_dialogue_setup_path(room), nodes.first["data-dialogue-product-status-url-value"]
          assert_equal peer_room_ai_dialogue_setup_path(room), nodes.first["data-dialogue-product-status-peer-url-value"]
          assert_select "dd", text: I18n.t("ui.dialogue_automation.disabled", locale: locale), count: 1
          assert_select "dl[data-dialogue-product-status-target='facts'][hidden]", count: 1 do
            assert_select "dt, dd", count: 0
          end
          assert_equal review_room_ai_dialogue_setup_path(room), nodes.first["data-dialogue-product-status-review-url-value"]
          assert_select "[data-dialogue-product-status-target='actions'][hidden]", count: 1 do
            assert_select "button[type=button][hidden][disabled]", count: 4
            assert_select "button", count: 4
          end
          assert_select "[data-dialogue-product-status-target=editor][hidden][inert]", count: 1 do
            assert_select "select[data-controller=ui-select][data-language-select]", count: 1
            assert_select "button[data-dialogue-product-status-target=apply][hidden][disabled]", count: 1
            assert_select "input[name], select[name], form, button[type=submit]", count: 0
          end
          assert_select "#sd-dialogue-product-peer-terms[hidden][inert]", count: 1 do
            assert_select "dl[data-dialogue-product-status-target=peerFacts][hidden]", count: 1 do
              assert_select "dt, dd", count: 0
            end
            assert_select "button[type=button][hidden][disabled]", count: 2
            %w[agree withdraw].each do |action|
              assert_select "button[data-dialogue-product-status-target=#{action}][data-action='click->dialogue-product-status##{action}']", count: 1 do |buttons|
                assert_equal I18n.t("ui.dialogue_automation.product.#{action}", locale: locale), buttons.first["aria-label"]
              end
            end
          end
          assert_select "button[type=button][hidden][disabled][data-dialogue-product-status-target=retry][data-action='click->dialogue-product-status#retry']", count: 1 do |nodes|
            assert_equal I18n.t("ui.dialogue_automation.product.retry", locale: locale), nodes.first["aria-label"]
          end
          assert_select "button[type=button][hidden][disabled][data-dialogue-product-status-target=goal][data-action='click->ai-draft#openInstructions']", count: 1 do |nodes|
            assert_equal I18n.t("ui.dialogue_automation.product.open_goal", locale: locale), nodes.first["aria-label"]
          end
        end
        assert_select "#sd-dialogue-owner-editor, #sd-dialogue-peer-review", count: 0
      end
      assert_select ".sd-ai-room-option--auto", count: 1
    end
    assert_equal counts, [Message.count, Notification.count, AiDialoguePolicyRevision.count,
      AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialogueSimulation.count]
  end
end
