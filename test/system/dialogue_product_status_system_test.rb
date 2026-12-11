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

  test "owner reviews explicit settings cancels saves reloads and stops without runtime effects" do
    goal = "Collect staging quantity validation evidence. No production fix, price or deadline is approved."
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1, content: goal)
    visit room_path(@room, ui_locale: :en)
    draft = "Please share a redacted staging POST /orders request for the zero quantity case. No price or deadline is approved."
    fill_in "chat-text", with: draft
    before = [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialogueSimulation.count, @room.messages.count, Notification.count]
    revisions = AiDialoguePolicyRevision.count
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    find("#sd-room-dialogue-automation > summary").click
    root = "#sd-dialogue-product-status"
    within(root) do
      click_button "Configure or edit automation"
      assert_field "sd-product-answer-language", with: "", visible: :all
      find("#sd-product-answer-language + .sd-ui-select [role='combobox']").click
      find("#sd-product-answer-language-options [role='option']", text: "English", exact_text: true).click
      assert_field "sd-product-answer-language", with: "en", visible: :all
      find("[data-dialogue-product-status-target='budget']").set("0.10")
      find("[data-dialogue-product-status-target='turns']").set("2")
      find("[data-dialogue-product-status-target='duration']").set("300")
      find("[data-dialogue-product-status-target='timezone']").set("Etc/UTC")
      find("[data-window-day]").set("1")
      find("[data-window-from]").set("00:00")
      find("[data-window-until]").set("24:00")
      click_button "Close settings editor; keep unsaved choices"
      click_button "Configure or edit automation"
      assert_field "Spending ceiling (USD)", with: "0.10"
      assert_field "Maximum turns", with: "2"
      assert_field "sd-product-answer-language", with: "en", visible: :all
      click_button "Review exact settings"
      assert_text goal
      assert_text "0.1 USD"
      click_button "Save reviewed setup"
    end
    assert_selector "#sd-confirm-dialog[open]"
    find("#sd-confirm-dialog [data-confirm-cancel]").click
    assert_equal revisions, AiDialoguePolicyRevision.count
    within(root) do
      find("[data-dialogue-product-status-target='turns']").set("3")
      assert_no_selector "[data-dialogue-product-status-target='apply']"
      click_button "Review exact settings"
      assert_text goal
      click_button "Save reviewed setup"
    end
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    within(root) do
      assert_selector "[data-automation-mode='suggest']", text: "Suggest"
      click_button "Configure or edit automation"
      assert_field "Maximum turns", with: "3"
      click_button "Close settings editor; keep unsaved choices"
      click_button "Stop automation setup"
    end
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    within(root) { assert_selector "[data-automation-mode='off']", text: "Off" }
    assert_equal revisions + 2, AiDialoguePolicyRevision.count
    assert_equal before, [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialogueSimulation.count, @room.messages.count, Notification.count]
    click_button "Close writing settings"
    assert_field "chat-text", with: draft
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
    assert_selector "#ai-room-settings[open][data-view='instructions']"
    assert_selector ".sd-room-ai-instructions__fold[open]"
    click_button "Close writing settings"
    assert_no_selector "#ai-room-settings[open]"
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    assert_selector "#ai-room-settings[open][data-view='room']"
    find("#{fold} > summary").click unless has_selector?("#{fold}[open]", wait: 0)
    assert_selector "#{fold}[open]"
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
