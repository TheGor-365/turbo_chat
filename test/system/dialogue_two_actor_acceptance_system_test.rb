# frozen_string_literal: true

require "application_system_test_case"

# DIA6.1: two independent authenticated browsers. A synthetic source fixture
# is intentionally inserted after the real UI grant; no chat Send is tested
# here and no worker or external provider is enabled.
class DialogueTwoActorAcceptanceSystemTest < ApplicationSystemTestCase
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
    @question = "Does a zero-quantity POST /orders reproduce HTTP 422 in staging? No production change or price is approved."
    @owner_draft = "I will investigate the staging validation rule. No production change, price or delivery date is approved."
    @peer_draft = "I can reproduce HTTP 422 in staging with zero quantity. Please confirm the expected validation rule before proposing a fix."
    AiWorkspace::DialogueOfflineConfiguration.new.publish!(actor: @owner, room: @room, payload: {
      expected_revision: 0, mode: "autonomous", confirmed: true, goal_revision: 1,
      max_turns: 2, max_duration_seconds: 300, max_spend_ticks: 1_000_000_000,
      schedule: {timezone: "Etc/UTC", windows: (1..7).map { |d| [d, 0, 1440] }},
      script: {version: 1, entry: "ask", facts: ["staging_reproduced"], steps: [
        {id: "ask", kind: "ask", fact: "staging_reproduced", question: @question, next: "branch"},
        {id: "branch", kind: "branch", fact: "staging_reproduced", if_true: "goal", if_false: "handoff"},
        {id: "goal", kind: "complete", requires: {staging_reproduced: true}},
        {id: "handoff", kind: "handoff", reason: "missing_required_fact"}]}
    }.deep_stringify_keys)
  end

  teardown do
    ENV[@key] = @prior
  end

  def open_automation(user, draft)
    Capybara.current_session.reset!
    visit root_path
    page.driver.browser.manage.delete_all_cookies
    visit new_user_session_path
    fill_in "Email", with: user.email
    fill_in "Password", with: "test-password-123"
    click_button "Log in"
    assert_current_path root_path, ignore_query: true, wait: 10
    visit room_path(@room, ui_locale: :en)
    fill_in "chat-text", with: draft
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    assert_selector "#ai-room-settings[open][data-view='room']"
    find("#sd-room-dialogue-automation summary").click
  end

  def act(controller, target)
    find("button[data-dialogue-#{controller}-target='#{target}']:not([disabled])").click
  end

  def accept
    assert_selector "#sd-confirm-dialog[open]"
    find("#sd-confirm-dialog [data-confirm-accept]").click
  end

  test "two browsers isolate owner script and reject a stale synthetic run after peer withdrawal" do
    owner_panel = "#sd-dialogue-owner-observation"
    peer_panel = "#sd-dialogue-peer-review"
    no_effects = -> { [Message.count, Notification.count, AiUsageReservation.count,
      AiDialogueSimulation.count, AiDialogueSimulationEvent.count, AiDialogueOwnerReceipt.count] }

    open_automation(@owner, @owner_draft)
    assert_no_selector peer_panel, visible: :all
    find("#{owner_panel} > summary").click
    within(owner_panel) do
      act("owner-observation", "simulationLoad")
      assert_text "An active revision and current peer agreement are required."
      assert_selector "[data-dialogue-owner-observation-target='run'][disabled]"
    end

    before_grant = no_effects.call
    Capybara.using_session(:dia6_peer) do
      open_automation(@peer, @peer_draft)
      assert_no_selector "#sd-dialogue-owner-editor", visible: :all
      assert_no_selector owner_panel, visible: :all
      assert_no_selector "#sd-dialogue-owner-control", visible: :all
      within(peer_panel) do
        act("peer-review", "reload")
        assert_selector "dl", text: "Autonomous"
        assert_text "Not decided"
        assert_no_text @question
        act("peer-review", "grant")
      end
      accept
      assert_selector "#{peer_panel} dl", text: "Agreed"
    end
    assert_equal before_grant, no_effects.call
    source = @room.messages.create!(user: @peer,
      body: "Staging POST /orders with zero quantity returns HTTP 422. Production behavior has not been verified.")
    before = no_effects.call
    within(owner_panel) do
      act("owner-observation", "simulationLoad")
      find("[data-source-id='#{source.id}']:not([disabled])").set(true)
      find("[data-fact-id='staging_reproduced'] [data-fact-value='true']").click
      act("owner-observation", "run")
    end
    accept
    assert_selector "#{owner_panel} [data-dialogue-owner-observation-target='result']", text: "Test goal met"
    assert_equal before, no_effects.call

    Capybara.using_session(:dia6_peer) do
      within(peer_panel) { act("peer-review", "revoke") }
      accept
      assert_selector "#{peer_panel} dl", text: "Withdrawn"
      click_button "Close writing settings"
      assert_field "chat-text", with: @peer_draft
    end

    # Owner still holds the exact prior grant and source snapshot; server
    # must reject it rather than trust browser state or the synthetic fact.
    within(owner_panel) { act("owner-observation", "run") }
    accept
    assert_selector "#{owner_panel} [data-dialogue-owner-observation-target='simulationStatus']",
      text: "Context or revision changed. Load again."
    assert_no_selector "#{owner_panel} [data-dialogue-owner-observation-target='result']", visible: true
    within(owner_panel) do
      act("owner-observation", "simulationLoad")
      assert_text "An active revision and current peer agreement are required."
      assert_selector "[data-dialogue-owner-observation-target='run'][disabled]"
    end
    click_button "Close writing settings"
    assert_field "chat-text", with: @owner_draft
    assert_equal before, no_effects.call
    assert_equal 1, AiDialoguePolicyRevision.where(room: @room, user: @owner).count
    events = AiDialogueConsentEvent.where(ai_dialogue_policy_revision: AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: 1)).order(:id)
    assert_equal [true, false], events.map(&:granted?)
  end
end
