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
    ENV[AiWorkspace::DialogueOfflineScope::ENV_KEY] = @prior_worker if defined?(@prior_worker)
    ENV[@key] = @prior
    Warden.test_reset!
  end

  def action(target)
    find("button[data-dialogue-owner-observation-target='#{target}']:not([disabled])").click
  end

  test "owner explicitly takes over and resumes a reviewed new revision without inheriting consent" do
    worker_key = AiWorkspace::DialogueOfflineScope::ENV_KEY
    @prior_worker = ENV[worker_key]
    run = AiWorkspace::DialogueSimulationJournal.new.start!(actor: @owner, room: @room,
      source_message_id: @source.id, expected_revision: 1, expected_script_sha256: @policy.configuration.script.sha256)
    ENV[worker_key] = [@owner.id, @room.id, 1, @grant].join(":")
    visit room_path(@room, ui_locale: :en)
    draft = "I will investigate staging manually. Please confirm the validation rule; no production change, price or deadline is approved."
    fill_in "chat-text", with: draft
    before = [Message.count, Notification.count, AiUsageReservation.count, AiDialogueSimulation.count,
      AiDialogueOwnerReceipt.count, AiDialogueConsentEvent.count]
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    find("#sd-room-dialogue-automation summary").click
    root = "#sd-dialogue-owner-control"
    find("#{root} > summary").click
    click_control = ->(target) { find("#{root} button[data-dialogue-owner-control-target='#{target}']:not([disabled])").click }
    click_control.call("load")
    assert_selector "#{root} [data-run-id='#{run.id}']"
    assert_selector "#{root} [data-dialogue-owner-control-target='takeover'][disabled]"
    find("#{root} [data-run-id='#{run.id}']").click
    click_control.call("takeover")
    find("#sd-confirm-dialog [data-confirm-cancel]").click
    assert_equal 1, AiWorkspace::DialoguePolicyStore.new.read(actor: @owner, room: @room).revision
    click_control.call("takeover")
    find("#sd-confirm-dialog [data-confirm-accept]").click
    assert_selector "#{root} [role='status']", text: "Taken over and stopped."
    assert_equal :paused, AiWorkspace::DialogueSimulationJournal.new.read(actor: @owner, room: @room, id: run.id).state
    click_control.call("load")
    assert_selector "#{root} [data-dialogue-owner-control-target='resume'][disabled]"
    find("#{root} [data-dialogue-owner-control-target='review'] > summary").click
    assert_selector "#{root} [data-dialogue-owner-control-target='preview']", text: @question
    find("#{root} [data-dialogue-owner-control-target='reviewed']").set(true)
    click_control.call("resume")
    find("#sd-confirm-dialog [data-confirm-accept]").click
    assert_selector "#{root} [role='status']", text: "peer agreement pending"
    assert_equal 3, AiWorkspace::DialoguePolicyStore.new.read(actor: @owner, room: @room).revision
    assert_empty AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: 3).ai_dialogue_consent_events
    click_control.call("load")
    click_control.call("stop")
    find("#sd-confirm-dialog [data-confirm-accept]").click
    assert_selector "#{root} [role='status']", text: "Stopped."
    assert_equal "off", AiWorkspace::DialoguePolicyStore.new.read(actor: @owner, room: @room).mode
    click_control.call("load")
    assert_text "Resume unavailable"
    click_button "Close writing settings"
    assert_field "chat-text", with: draft
    assert_equal before, [Message.count, Notification.count, AiUsageReservation.count, AiDialogueSimulation.count,
      AiDialogueOwnerReceipt.count, AiDialogueConsentEvent.count]
  end

  test "synthetic fact choices fit the desktop rail and stay keyboard reachable on narrow screens" do
    visit room_path(@room, ui_locale: :en)
    draft = "Verify the staging HTTP 422 for zero quantity separately from quantity=2. Production behavior, price and delivery date remain unapproved."
    fill_in "chat-text", with: draft
    before = [Message.count, Notification.count, AiUsageReservation.count, AiDialogueSimulation.count,
      AiDialogueSimulationEvent.count, AiDialogueOwnerReceipt.count, AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count]
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    find("#sd-room-dialogue-automation summary").click
    root = "#sd-dialogue-owner-observation"
    find("#{root} > summary").click
    within(root) { action("simulationLoad") }
    rail = "#{root} [data-fact-id='staging_reproduced'] > [role='group']"
    assert_selector "#{rail} button", count: 3
    [1400, 390].each do |width|
      page.current_window.resize_to(width, 900)
      geometry = page.evaluate_script(<<~JS, rail)
        ((selector) => {
          const rail = document.querySelector(selector)
          const buttons = [...rail.querySelectorAll("button")]
          const rects = buttons.map(el => el.getBoundingClientRect())
          return {
            row: rects.every(r => Math.abs(r.top - rects[0].top) < 1),
            targets: rects.every(r => r.width >= 43.5 && r.height >= 43.5),
            icons: buttons.every(b => b.querySelector("svg").getBoundingClientRect().width >
              parseFloat(getComputedStyle(b.querySelector("span")).fontSize)),
            overflow: rail.scrollWidth - rail.clientWidth,
            documentOverflow: document.documentElement.scrollWidth - window.innerWidth
          }
        })(arguments[0])
      JS
      assert geometry.fetch("row"), geometry.inspect
      assert geometry.fetch("targets"), geometry.inspect
      assert geometry.fetch("icons"), geometry.inspect
      assert_operator geometry.fetch("documentOverflow"), :<=, 1, geometry.inspect
      assert_operator geometry.fetch("overflow"), :<=, 1, geometry.inspect if width == 1400
      page.execute_script("document.querySelector(arguments[0]).focus()", "#{rail} [data-fact-value='unknown']")
      assert_equal "unknown", page.evaluate_script("document.activeElement.dataset.factValue")
      page.driver.browser.switch_to.active_element.send_keys(:tab)
      assert_equal "true", page.evaluate_script("document.activeElement.dataset.factValue")
      page.driver.browser.switch_to.active_element.send_keys(:tab)
      assert_equal "false", page.evaluate_script("document.activeElement.dataset.factValue")
      assert_equal true, page.evaluate_script(<<~JS)
        (() => {
          const button = document.activeElement
          const r = button.getBoundingClientRect()
          const rail = button.parentElement.getBoundingClientRect()
          return r.left >= rail.left - 1 && r.right <= rail.right + 1
        })()
      JS
      page.driver.browser.switch_to.active_element.send_keys(:space)
      assert_selector "#{rail} [data-fact-value='false'][aria-pressed='true']"
      assert_selector "#{rail} [data-fact-value='unknown'][aria-pressed='false']"
    end
    page.current_window.resize_to(1400, 1000)
    click_button "Close writing settings"
    assert_field "chat-text", with: draft
    assert_equal before, [Message.count, Notification.count, AiUsageReservation.count, AiDialogueSimulation.count,
      AiDialogueSimulationEvent.count, AiDialogueOwnerReceipt.count, AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count]
  ensure
    page.current_window.resize_to(1400, 1000)
  end

  test "expired loaded source shows a localized reason and requires explicit fresh selection" do
    visit room_path(@room, ui_locale: :en)
    draft = "Eric, verify staging HTTP 422 for zero quantity separately from quantity=2. Production behavior, price and delivery date remain unapproved."
    fill_in "chat-text", with: draft
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    find("#sd-room-dialogue-automation summary").click
    root = "#sd-dialogue-owner-observation"
    find("#{root} > summary").click
    within root do
      action("simulationLoad")
      find("[data-source-id='#{@source.id}']").set(true)
      find("[data-fact-id='staging_reproduced'] [data-fact-value='true']").click
    end
    travel_to @source.created_at + 301.seconds
    fresh = @room.messages.create!(user: @peer,
      body: "The separate quantity=2 staging check needs evidence; do not infer production behavior or commit to a price.")
    before = [Message.count, Notification.count, AiUsageReservation.count, AiDialogueSimulation.count,
      AiDialogueSimulationEvent.count, AiDialogueOwnerReceipt.count, AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count]
    within(root) { action("run") }
    find("#sd-confirm-dialog [data-confirm-accept]").click
    within root do
      assert_selector "[data-dialogue-owner-observation-target='simulationStatus']",
        text: "The selected message is too old. Load the test again and choose a recent message."
      assert_selector "[data-dialogue-owner-observation-target='run'][disabled]"
      assert_no_selector "[data-source-id]", visible: :all
      assert_no_selector "[data-fact-id]", visible: :all
      assert_no_selector "[data-dialogue-owner-observation-target='result']", visible: true
      action("simulationLoad")
      assert_no_selector "[data-source-id='#{@source.id}']", visible: :all
      find("[data-source-id='#{fresh.id}']").set(true)
      assert_selector "[data-fact-value='unknown'][aria-pressed='true']"
      find("[data-fact-value='true']").click
      action("run")
    end
    find("#sd-confirm-dialog [data-confirm-accept]").click
    within(root) { assert_text "Test goal met" }
    click_button "Close writing settings"
    assert_field "chat-text", with: draft
    assert_equal before, [Message.count, Notification.count, AiUsageReservation.count, AiDialogueSimulation.count,
      AiDialogueSimulationEvent.count, AiDialogueOwnerReceipt.count, AiDialoguePolicyRevision.count, AiDialogueConsentEvent.count]
  ensure
    travel_back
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
      assert_text "Off → Suggest"
      assert_no_text "undefined"
      { en: "Off", ru: "Выключено", hy: "Անջատված", es: "Desactivado" }.each do |locale, label|
        assert_equal label, I18n.t("ui.dialogue_automation.modes", locale: locale).fetch(:off)
      end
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
