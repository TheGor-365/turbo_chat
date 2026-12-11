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

  def product_action(target, label)
    button = find("button[data-dialogue-product-status-target='#{target}']:not([disabled])")
    assert_equal label, button["aria-label"]
    button.click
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
      product_action("configure", "Configure or edit automation")
      assert_field "sd-product-answer-language", with: "", visible: :all
      find("#sd-product-answer-language + .sd-ui-select [role='combobox']").click
      find("#sd-product-answer-language-options [role='option']", text: /English/).click
      assert_field "sd-product-answer-language", with: "en", visible: :all
      find("[data-dialogue-product-status-target='budget']").set("0.10")
      find("[data-dialogue-product-status-target='turns']").set("2")
      find("[data-dialogue-product-status-target='duration']").set("300")
      find("[data-dialogue-product-status-target='timezone']").set("Etc/UTC")
      find("[data-window-day]").set("1")
      find("[data-window-from]").set("00:00")
      find("[data-window-until]").set("24:00")
      product_action("cancelEdit", "Close settings editor; keep unsaved choices")
      product_action("configure", "Configure or edit automation")
      assert_field "Spending ceiling (USD)", with: "0.10"
      assert_field "Maximum turns", with: "2"
      assert_field "sd-product-answer-language", with: "en", visible: :all
      product_action("review", "Review exact settings")
      assert_text goal
      assert_text "0.1 USD"
      product_action("apply", "Save reviewed setup")
    end
    assert_selector "#sd-confirm-dialog[open]"
    assert_selector "#{root} [data-dialogue-product-status-target='fields'][inert]", visible: :all
    assert_selector "#{root} button[data-dialogue-product-status-target='apply'][disabled]", visible: :all
    find("#sd-confirm-dialog [data-confirm-cancel]").click
    assert_selector "#{root} button[data-dialogue-product-status-target='apply']:not([disabled])"
    assert_equal revisions, AiDialoguePolicyRevision.count
    within(root) do
      find("[data-dialogue-product-status-target='turns']").set("3")
      assert_no_selector "[data-dialogue-product-status-target='apply']"
      product_action("review", "Review exact settings")
      assert_text goal
      product_action("apply", "Save reviewed setup")
    end
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    within(root) do
      assert_selector "[data-automation-mode='suggest']", text: "Suggest"
      product_action("configure", "Configure or edit automation")
      assert_field "Maximum turns", with: "3"
      assert_selector "[data-dialogue-product-status-target='fields']:not([inert])"
      assert_selector "#sd-product-answer-language:not([disabled])", visible: :all
      assert_selector "#sd-product-answer-language + .sd-ui-select [role='combobox']:not([disabled])"
      assert_selector "button[data-dialogue-product-status-target='review']:not([disabled])"
      assert_selector "button[data-dialogue-product-status-target='apply'][hidden][disabled]", visible: :all
      product_action("cancelEdit", "Close settings editor; keep unsaved choices")
      product_action("stop", "Stop automation setup")
    end
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    within(root) { assert_selector "[data-automation-mode='off']", text: "Off" }
    assert_equal revisions + 2, AiDialoguePolicyRevision.count
    assert_equal before, [AiDialogueConsentEvent.count, AiUsageReservation.count, AiDialogueSimulation.count, @room.messages.count, Notification.count]
    click_button "Close writing settings"
    assert_field "chat-text", with: draft
  end

  test "actual peer reviews current terms cancels grants rejects stale and withdraws after goal change" do
    # Use the peer as the signed-in actor, and a product revision published
    # by the other actual member. The private goal must never be projected.
    private_goal = "Internal staging order estimate; supplier price remains private and unapproved."
    AiConversationGoal.create!(room: @room, user: @peer, revision: 1, active: true, purpose: private_goal)
    goal = "Collect redacted staging POST /orders zero quantity validation evidence; no production fix, price or deadline approved."
    RoomAiInstructionRevision.create!(room: @room, editor: @peer, revision_number: 1, content: goal)
    store = AiWorkspace::DialoguePolicyStore.new
    selection = {expected_revision: 0, preset: "clarify_and_handoff_v1", locale: "en",
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC", windows: [[1, 0, 1440]]),
      goal_source: "room_instructions", use_instruction: true}
    reviewed = store.review_product_preset!(actor: @peer, room: @room, **selection)
    store.apply_product_preset!(actor: @peer, room: @room, confirmed: true,
      review_token: reviewed.fetch(:review_token), **selection)
    visit room_path(@room, ui_locale: :en)
    draft = "I can reproduce HTTP 422 with zero quantity in staging. Please confirm the validation rule; no price or deadline is approved."
    fill_in "chat-text", with: draft
    before = [AiUsageReservation.count, AiDialogueSimulation.count, @room.messages.count, Notification.count, AiDialogueOwnerReceipt.count]
    decisions = AiDialogueConsentEvent.count
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    find("#sd-room-dialogue-automation > summary").click
    root = "#sd-dialogue-product-peer-terms"
    within(root) do
      assert_text "Not decided"
      assert_text "0.1 USD"
      assert_text "Mon 00:00–24:00"
      assert_text "Payment or refund"
      assert_no_text private_goal
      assert_no_text goal
      product_action("agree", "Agree to this automation revision")
    end
    assert_selector "#sd-confirm-dialog[open]"
    assert_selector "#{root} button[data-dialogue-product-status-target='agree'][disabled]", visible: :all
    find("#sd-confirm-dialog[open] [data-confirm-cancel]").click
    assert_selector "#{root} button[data-dialogue-product-status-target='agree']:not([disabled])"
    assert_equal decisions, AiDialogueConsentEvent.count
    within(root) { product_action("agree", "Agree to this automation revision") }
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    assert_selector "#{root} dl", text: "Agreed"
    assert_selector "#{root} button[data-dialogue-product-status-target='withdraw']:not([disabled])"
    assert_no_selector "#{root} button[data-dialogue-product-status-target='agree']"
    assert_equal decisions + 1, AiDialogueConsentEvent.count
    # A replacement revision makes the old event/revision pair stale.
    next_selection = selection.merge(expected_revision: 1, max_turns: 3)
    reviewed = store.review_product_preset!(actor: @peer, room: @room, **next_selection)
    store.apply_product_preset!(actor: @peer, room: @room, confirmed: true,
      review_token: reviewed.fetch(:review_token), **next_selection)
    within(root) { product_action("withdraw", "Withdraw agreement to this revision") }
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    assert_selector "#sd-dialogue-product-status [role='status']", text: "Settings changed."
    assert_equal decisions + 1, AiDialogueConsentEvent.count
    within("#sd-dialogue-product-status") { product_action("retry", "Check current settings again") }
    within(root) do
      assert_text "Not decided"
      product_action("agree", "Agree to this automation revision")
    end
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    assert_selector "#{root} dl", text: "Agreed"
    # A goal change invalidates terms and future grant, but never removes
    # the member's ability to withdraw an already-recorded agreement.
    RoomAiInstructionRevision.create!(room: @room, editor: @peer, revision_number: 2,
      content: "Verify a redacted reproduction and clarify the validation rule. Production behavior and commercial terms remain unapproved.")
    find("#sd-room-dialogue-automation > summary").click
    assert_no_selector "#{root} dl dt", visible: :all
    find("#sd-room-dialogue-automation > summary").click
    within(root) do
      assert_text "The terms are no longer current"
      assert_no_text "0.1 USD"
      assert_no_selector "button[data-dialogue-product-status-target='agree']"
      product_action("withdraw", "Withdraw agreement to this revision")
    end
    find("#sd-confirm-dialog[open] [data-confirm-accept]").click
    assert_selector "#{root} dl", text: "Withdrawn"
    assert_equal decisions + 3, AiDialogueConsentEvent.count
    assert_equal before, [AiUsageReservation.count, AiDialogueSimulation.count, @room.messages.count, Notification.count, AiDialogueOwnerReceipt.count]
    click_button "Close writing settings"
    assert_field "chat-text", with: draft
    assert_no_selector "#{root} dl dt", visible: :all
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
