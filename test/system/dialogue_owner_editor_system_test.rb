# frozen_string_literal: true

require "application_system_test_case"
require "warden/test/helpers"

class DialogueOwnerEditorSystemTest < ApplicationSystemTestCase
  include Warden::Test::Helpers

  setup do
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer],
      "private_#{[@owner.id, @peer.id].sort.join('_')}")
    @key = AiWorkspace::DialogueOfflineConfiguration::ENV_KEY
    @prior = ENV[@key]
    ENV[@key] = [@owner.id, @room.id, @room.participants.find_by!(user: @owner).id,
      @room.participants.find_by!(user: @peer).id].join(":")
    [@owner, @peer].each { |user| AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant! }
    AiConversationGoal.create!(room: @room, user: @owner, revision: 1, active: true,
      purpose: "Investigate staging order validation without committing to an unapproved price.")
    Warden.test_mode!
    login_as @owner, scope: :user
  end

  teardown do
    ENV[@key] = @prior
    Warden.test_reset!
  end

  def action(target)
    find("button[data-dialogue-owner-editor-target='#{target}']:not([disabled])").click
  end

  def input(target, value)
    find("[data-dialogue-owner-editor-target='#{target}']").set(value)
  end

  test "owner publishes a bounded test revision and preserves existing script and draft when editing" do
    visit room_path(@room, ui_locale: :en)
    draft = "The staging POST /orders returns HTTP 422 for zero quantity. Please confirm the validation rule; no production change or price is approved."
    question = "Does a zero-quantity POST /orders reproduce HTTP 422 in staging? No production change or price is approved."
    fill_in "chat-text", with: draft
    before = [@room.messages.count, AiUsageReservation.count, AiDialogueOwnerReceipt.count,
      Notification.count, AiDialogueSimulation.count, AiDialogueConsentEvent.count]
    find(".sd-g1-workspace-launch").click
    find("#sd-mobile-workspace [data-workspace-tab='room']").click
    assert_selector "#ai-room-settings[open][data-view='room']"
    find("#sd-room-dialogue-automation summary").click
    root = "#sd-dialogue-owner-editor"
    assert_selector root
    assert_no_selector "#sd-dialogue-peer-review", visible: :all
    within root do
      assert_selector "[data-dialogue-owner-editor-target='editor'][hidden]", visible: :all
      action("load")
      find("[data-mode='suggest']").click
      input("turns", "2")
      input("duration", "300")
      input("budget", "1000000000")
      input("timezone", "Etc/UTC")
      find("[data-window-day]").set("1")
      find("[data-window-from]").set("00:00")
      find("[data-window-until]").set("24:00")
      input("question", question)
      action("save")
    end
    assert_selector "#sd-confirm-dialog[open]"
    find("#sd-confirm-dialog [data-confirm-cancel]").click
    assert_no_selector "#sd-confirm-dialog[open]"
    assert_equal 0, AiDialoguePolicyRevision.where(room: @room, user: @owner).count
    within(root) { action("save") }
    find("#sd-confirm-dialog [data-confirm-accept]").click
    assert_selector "#{root} [role='status']", text: "Test revision saved."
    first = AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: 1)
    assert_equal "suggest", first.mode
    assert_equal [[1, 0, 1440]], first.snapshot.configuration.schedule.windows
    assert_equal question, first.snapshot.configuration.script.definition.fetch("steps").find { |s| s["kind"] == "ask" }.fetch("question")
    within root do
      action("load")
      assert_text question
      find("[data-mode='auto_limited']").click
      input("turns", "3")
      action("save")
    end
    find("#sd-confirm-dialog [data-confirm-accept]").click
    assert_selector "#{root} [role='status']", text: "Test revision saved."
    second = AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: 2)
    assert_equal "auto_limited", second.mode
    assert_equal 3, second.max_turns
    assert_equal first.snapshot.configuration.script.sha256, second.snapshot.configuration.script.sha256
    within root do
      action("load")
      find("[data-mode='off']").click
      action("save")
    end
    find("#sd-confirm-dialog [data-confirm-accept]").click
    assert_selector "#{root} [role='status']", text: "Test revision saved."
    within root do
      action("load")
      assert_selector "[data-mode='autonomous'][disabled]", visible: :all
      assert_text "Explicit Resume is required"
    end
    click_button "Close writing settings"
    assert_no_selector "#ai-room-settings[open]"
    assert_field "chat-text", with: draft
    assert_equal before, [@room.messages.count, AiUsageReservation.count, AiDialogueOwnerReceipt.count,
      Notification.count, AiDialogueSimulation.count, AiDialogueConsentEvent.count]
  end
end
