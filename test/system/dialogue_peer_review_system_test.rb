# frozen_string_literal: true

require "application_system_test_case"
require "warden/test/helpers"

class DialoguePeerReviewSystemTest < ApplicationSystemTestCase
  include Warden::Test::Helpers

  setup do
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer],
      "private_#{[@owner.id, @peer.id].sort.join('_')}")
    @key = AiWorkspace::DialogueOfflineConfiguration::ENV_KEY
    @prior = ENV[@key]
    ENV[@key] = [@owner.id, @room.id, @room.participants.find_by!(user: @owner).id,
      @room.participants.find_by!(user: @peer).id].join(":")
    [@owner, @peer].each do |user|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
    end
    AiConversationGoal.create!(room: @room, user: @owner, revision: 1, active: true,
      purpose: "Investigate staging order validation without committing to an unapproved price.")
    Warden.test_mode!
    login_as @peer, scope: :user
  end

  teardown do
    ENV[@key] = @prior
    Warden.test_reset!
  end

  def publish(revision, mode)
    payload = {expected_revision: revision, mode: mode, confirmed: true,
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      goal_revision: 1, schedule: {timezone: "Etc/UTC", windows: [[1, 0, 1440]]},
      script: {version: 1, entry: "reproduction", facts: ["staging_reproduced"], steps: [
        {id: "reproduction", kind: "ask", fact: "staging_reproduced",
          question: "Does a zero-quantity POST /orders reproduce HTTP 422 in staging? No production change or price is approved.",
          next: "decision"},
        {id: "decision", kind: "branch", fact: "staging_reproduced", if_true: "goal", if_false: "handoff"},
        {id: "goal", kind: "complete", requires: {staging_reproduced: true}},
        {id: "handoff", kind: "handoff", reason: "missing_required_fact"}]}}
    AiWorkspace::DialogueOfflineConfiguration.new.publish!(actor: @owner, room: @room,
      payload: payload.deep_stringify_keys)
  end

  # Capybara's button locator need not use aria-label by default. Match the
  # actual enabled target and assert the full accessible name independently.
  def click_peer_action(target, label, caption)
    button = find("button[data-dialogue-peer-review-target='#{target}']:not([disabled])")
    assert_equal label, button["aria-label"]
    assert_equal caption, button.text
    button.click
  end

  test "peer reviews exact terms, cancels, grants, rejects stale and withdraws without sending" do
    publish(0, "suggest")
    visit room_path(@room, ui_locale: :en)
    draft = "I can reproduce HTTP 422 in staging with zero quantity. Please confirm the validation rule; no production change or price is approved."
    fill_in "chat-text", with: draft
    before = [@room.messages.count, AiUsageReservation.count, AiDialogueOwnerReceipt.count,
      Notification.count, AiDialogueSimulation.count]
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    assert_selector "#ai-room-settings[open][data-view='room']"
    find("#sd-room-dialogue-automation summary").click
    root = "#sd-dialogue-peer-review"
    assert_selector root, text: "Load the current test terms"
    assert_no_selector "#{root} dl", visible: true
    within root do
      click_peer_action("reload", "Review current automation terms", "Review")
      assert_selector "dl", text: "Not decided"
      assert_text "Mon 00:00–24:00"
      assert_text "Payment or refund"
      assert_no_text "zero-quantity POST"
      click_peer_action("grant", "Agree to this version", "Agree")
    end
    assert_selector "#sd-confirm-dialog[open]"
    find("#sd-confirm-dialog [data-confirm-cancel]").click
    assert_no_selector "#sd-confirm-dialog[open]"
    assert_equal 0, AiDialogueConsentEvent.count
    within(root) { click_peer_action("grant", "Agree to this version", "Agree") }
    find("#sd-confirm-dialog [data-confirm-accept]").click
    assert_selector "#{root} dl", text: "Agreed"
    assert_equal 1, AiDialogueConsentEvent.count
    publish(1, "auto_limited")
    within(root) { click_peer_action("revoke", "Withdraw agreement to this version", "Withdraw") }
    find("#sd-confirm-dialog [data-confirm-accept]").click
    assert_selector "#{root} [role='status']", text: "Terms or decision changed."
    assert_equal 1, AiDialogueConsentEvent.count
    within root do
      click_peer_action("reload", "Review current automation terms", "Review")
      assert_selector "dl", text: "Limited automation"
      assert_text "Not decided"
      click_peer_action("grant", "Agree to this version", "Agree")
    end
    find("#sd-confirm-dialog [data-confirm-accept]").click
    assert_selector "#{root} dl", text: "Agreed"
    within(root) { click_peer_action("revoke", "Withdraw agreement to this version", "Withdraw") }
    find("#sd-confirm-dialog [data-confirm-accept]").click
    assert_selector "#{root} dl", text: "Withdrawn"
    assert_equal 3, AiDialogueConsentEvent.count
    click_button "Close writing settings"
    assert_no_selector "#ai-room-settings[open]"
    assert_field "chat-text", with: draft
    assert_equal before, [@room.messages.count, AiUsageReservation.count, AiDialogueOwnerReceipt.count,
      Notification.count, AiDialogueSimulation.count]
  end
end
