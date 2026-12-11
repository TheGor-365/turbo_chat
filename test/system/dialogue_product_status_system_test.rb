# frozen_string_literal: true

require "application_system_test_case"
require "warden/test/helpers"

class DialogueProductStatusSystemTest < ApplicationSystemTestCase
  include Warden::Test::Helpers

  setup do
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer],
      "private_#{[@owner.id, @peer.id].sort.join('_')}")
    @key = AiWorkspace::DialogueOfflineConfiguration::ENV_KEY
    @prior = ENV.delete(@key)
    [@owner, @peer].each do |user|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
    end
    Warden.test_mode!
    login_as @owner, scope: :user
  end

  teardown do
    ENV[@key] = @prior
    Warden.test_reset!
  end

  test "normal fold reads shared goal and reloads applied setup without test controls or effects" do
    visit room_path(@room, ui_locale: :en)
    draft = "Please confirm whether staging POST /orders rejects zero quantity. No price or production change is approved."
    fill_in "chat-text", with: draft
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    assert_selector "#ai-room-settings[open][data-view='room']"
    root = "#sd-dialogue-product-status"
    fold = "#sd-room-dialogue-automation"
    assert_no_selector "#{root} [data-dialogue-product-status-target='facts'] dt", visible: :all
    before = [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialogueSimulation.count,
      @room.messages.count, Notification.count]
    find("#{fold} > summary").click
    within(root) do
      assert_text "Not configured"
      assert_text "Required"
      assert_text "Configure automation"
      find("button[data-dialogue-product-status-target='goal']:not([disabled])").click
    end
    assert_selector ".sd-room-ai-instructions__fold[open]"
    assert_no_selector "#sd-dialogue-peer-review, #sd-dialogue-owner-editor", visible: :all
    find("#{fold} > summary").click
    assert_no_selector "#{root} [data-dialogue-product-status-target='facts'] dt", visible: :all
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Collect staging quantity validation evidence. Do not promise a production fix, price or deadline.")
    store = AiWorkspace::DialoguePolicyStore.new
    selection = {expected_revision: 0, preset: "clarify_and_handoff_v1", locale: "en",
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC", windows: (1..7).map { |day| [day, 0, 1440] }),
      goal_source: "room_instructions", use_instruction: true}
    reviewed = store.review_product_preset!(actor: @owner, room: @room, **selection)
    store.apply_product_preset!(actor: @owner, room: @room, confirmed: true,
      review_token: reviewed.fetch(:review_token), **selection)
    revision_count = AiDialoguePolicyRevision.count
    find("#{fold} > summary").click
    within(root) do
      assert_selector "[data-automation-mode='suggest']", text: "Suggest"
      assert_text "Clarify and hand off"
      assert_text "Shared room goal"
      assert_text "Peer agreement required"
      assert_no_selector "button[data-dialogue-product-status-target='goal']"
    end
    click_button "Close writing settings"
    assert_no_selector "#ai-room-settings[open]"
    assert_no_selector "#{root} [data-dialogue-product-status-target='facts'] dt", visible: :all
    assert_field "chat-text", with: draft
    assert_equal revision_count, AiDialoguePolicyRevision.count
    assert_equal before, [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialogueSimulation.count,
      @room.messages.count, Notification.count]
  end
end
