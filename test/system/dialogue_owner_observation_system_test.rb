# frozen_string_literal: true

require "application_system_test_case"
require "warden/test/helpers"

class DialogueOwnerObservationSystemTest < ApplicationSystemTestCase
  include Warden::Test::Helpers

  setup do
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer],
      "private_#{[@owner.id, @peer.id].sort.join('_')}")
    @key = AiWorkspace::DialogueOfflineConfiguration::ENV_KEY
    @prior = ENV[@key]
    ENV[@key] = [@owner.id, @room.id, @room.participants.find_by!(user: @owner).id,
      @room.participants.find_by!(user: @peer).id].join(":")
    [@owner, @peer].each { |u| AiRoomContextConsent.find_or_initialize_by(room: @room, user: u).grant! }
    AiConversationGoal.create!(room: @room, user: @owner, revision: 1, active: true,
      purpose: "Investigate staging order validation without committing to an unapproved price.")
    store = AiWorkspace::DialoguePolicyStore.new
    @question = "Does a zero-quantity POST /orders reproduce HTTP 422 in staging? No production change or price is approved."
    @policy = store.publish!(actor: @owner, room: @room, expected_revision: 0, mode: "suggest",
      confirmed: true, allowed_peer_ids: [@peer.id], max_spend_ticks: 1_000_000_000, max_turns: 2,
      max_duration_seconds: 300, goal_revision: 1, channel: "chat",
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC", windows: (1..7).map { |d| [d, 0, 1440] }),
      script: {version: 1, entry: "ask", facts: ["staging_reproduced"], steps: [
        {id: "ask", kind: "ask", fact: "staging_reproduced", question: @question, next: "branch"},
        {id: "branch", kind: "branch", fact: "staging_reproduced", if_true: "goal", if_false: "handoff"},
        {id: "goal", kind: "complete", requires: {staging_reproduced: true}},
        {id: "handoff", kind: "handoff", reason: "missing_required_fact"}]}.deep_stringify_keys)
    @grant = store.record_peer_consent!(actor: @peer, room: @room, owner_id: @owner.id,
      expected_revision: 1, expected_event_id: nil, granted: true, confirmed: true)
    @source = @room.messages.create!(user: @peer,
      body: "The staging POST /orders returns HTTP 422 for zero quantity. Production behavior and price are not approved.")
    Warden.test_mode!
    login_as @owner, scope: :user
  end

  teardown do
    ENV[@key] = @prior
    Warden.test_reset!
  end

  def action(target)
    find("button[data-dialogue-owner-observation-target='#{target}']:not([disabled])").click
  end

  test "owner reviews recorded history and synthetic outcomes without creating events or sending" do
    visit room_path(@room, ui_locale: :en)
    draft = "Please confirm the staging validation rule for zero quantity. No production change, price or deadline has been approved."
    fill_in "chat-text", with: draft
    before = [Message.count, Notification.count, AiUsageReservation.count, AiDialogueSimulation.count,
      AiDialogueSimulationEvent.count, AiDialogueOwnerReceipt.count, AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count]
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    find("#sd-room-dialogue-automation summary").click
    root = "#sd-dialogue-owner-observation"
    find("#{root} > summary").click
    within root do
      action("historyLoad")
      assert_text "Mode changed"
      assert_text "Not attempted"
      action("simulationLoad")
      find("[data-source-id='#{@source.id}']").set(true)
      action("run")
    end
    find("#sd-confirm-dialog [data-confirm-cancel]").click
    assert_no_selector "#{root} [data-dialogue-owner-observation-target='result']", visible: true
    within(root) { action("run") }
    find("#sd-confirm-dialog [data-confirm-accept]").click
    within root do
      assert_selector "[data-dialogue-owner-observation-target='result']", text: @question
      find("[data-fact-id='staging_reproduced'] [data-fact-value='true']").click
      assert_no_selector "[data-dialogue-owner-observation-target='result']", visible: true
      action("run")
    end
    find("#sd-confirm-dialog [data-confirm-accept]").click
    within root do
      assert_text "Test goal met"
      find("[data-fact-id='staging_reproduced'] [data-fact-value='false']").click
      action("run")
    end
    find("#sd-confirm-dialog [data-confirm-accept]").click
    within(root) { assert_text "Hand off to a human" }
    find("#{root} > summary").click
    assert_no_selector "#{root} [data-dialogue-owner-observation-target='result']", visible: true
    click_button "Close writing settings"
    assert_field "chat-text", with: draft
    assert_equal before, [Message.count, Notification.count, AiUsageReservation.count, AiDialogueSimulation.count,
      AiDialogueSimulationEvent.count, AiDialogueOwnerReceipt.count, AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count]
  end
end
