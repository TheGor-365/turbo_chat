# frozen_string_literal: true

require "test_helper"

class RoomAiDialogueConfigurationsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer],
      "private_#{[@owner.id, @peer.id].sort.join('_')}")
    @url = room_ai_dialogue_configuration_path(@room)
    @key = AiWorkspace::DialogueOfflineConfiguration::ENV_KEY
    @prior = ENV[@key]
    ENV.delete(@key)
    [@owner, @peer].each do |user|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
    end
    AiConversationGoal.create!(room: @room, user: @owner, revision: 1, active: true,
      purpose: "Investigate staging order validation without committing to an unapproved price.")
  end

  def teardown
    ENV[@key] = @prior
  end

  def enable_scope
    ENV[@key] = [@owner.id, @room.id, @room.participants.find_by!(user: @owner).id,
      @room.participants.find_by!(user: @peer).id].join(":")
  end

  def configuration(revision: 0, mode: "suggest")
    {automation: {expected_revision: revision, mode: mode, confirmed: true,
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      goal_revision: 1, schedule: {timezone: "Etc/UTC", windows: [[1, 0, 1440]]},
      script: {version: 1, entry: "reproduction", facts: ["staging_reproduced"], steps: [
        {id: "reproduction", kind: "ask", fact: "staging_reproduced",
          question: "Does a zero-quantity POST /orders reproduce HTTP 422 in staging? No production change or price is approved.",
          next: "decision"},
        {id: "decision", kind: "branch", fact: "staging_reproduced", if_true: "goal", if_false: "handoff"},
        {id: "goal", kind: "complete", requires: {staging_reproduced: true}},
        {id: "handoff", kind: "handoff", reason: "missing_required_fact"}]}}}
  end

  test "exact synthetic owner can configure all active modes without inheriting consent or enabling runtime" do
    get @url, as: :json
    assert_response :unauthorized
    sign_in @owner
    get @url, as: :json
    assert_response :forbidden
    enable_scope
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count", "Message.count",
      "Notification.count", "AiUsageReservation.count", "AiDialogueSimulation.count"] do
      get @url, as: :json
      assert_response :success
      assert_equal "off", response.parsed_body.fetch("configured_mode")
      assert_equal 0, response.parsed_body.fetch("revision")
      assert_equal "private, no-store", response.headers["Cache-Control"]
      patch @url, params: {automation: {expected_revision: 0, mode: "off", confirmed: true}}, as: :json
      assert_response :success
      assert_equal 0, response.parsed_body.fetch("revision")
    end
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueSimulation.count", "AiDialogueOwnerReceipt.count"] do
      assert_difference "AiDialoguePolicyRevision.count", 4 do
        %w[suggest auto_limited autonomous].each_with_index do |mode, revision|
          patch @url, params: configuration(revision: revision, mode: mode), as: :json
          assert_response :success
          result = response.parsed_body
          assert_equal mode, result.fetch("configured_mode")
          assert_equal revision + 1, result.fetch("revision")
          assert_equal "pending", result.fetch("peer_decision_at_revision")
          assert_equal "unavailable", result.fetch("runtime_status")
          assert_equal false, result.fetch("actual_auto_send_authorized")
          assert_equal false, result.fetch("actual_spend_authorized")
          refute result.key?("script")
          refute result.key?("peer_id")
          if revision.zero?
            AiWorkspace::DialoguePolicyStore.new.record_peer_consent!(actor: @peer, room: @room,
              owner_id: @owner.id, expected_revision: 1, expected_event_id: nil, granted: true, confirmed: true)
          end
        end
        patch @url, params: {automation: {expected_revision: 3, mode: "off", confirmed: true}}, as: :json
        assert_response :success
        assert_equal true, response.parsed_body.fetch("explicit_resume_required")
      end
      assert_equal 1, AiDialogueConsentEvent.count
      assert_no_difference "AiDialoguePolicyRevision.count" do
        patch @url, params: configuration(revision: 4), as: :json
        assert_response :unprocessable_entity
      end
    end
  end

  test "configuration denies forged scope and stale writes and validates full explicit inputs" do
    enable_scope
    sign_in @owner
    assert_no_difference ["AiDialoguePolicyRevision.count", "Message.count", "AiUsageReservation.count",
      "AiDialogueConsentEvent.count"] do
      [{confirmed: false}, {max_turns: 0}, {max_spend_ticks: "1000"},
        {max_duration_seconds: 2_147_483_648}, {goal_revision: 99}, {owner_id: @peer.id},
        {schedule: {timezone: "Etc/UTC", windows: [[1, 60, 30]]}}, {script: {}}].each do |change|
        body = configuration
        body[:automation].merge!(change)
        patch @url, params: body, as: :json
        assert_response :unprocessable_entity
      end
    end
    # Use a fresh throttle identity in the separate test case; no blind retries.
    patch @url, params: configuration, as: :json
    assert_response :success
    assert_no_difference "AiDialoguePolicyRevision.count" do
      patch @url, params: configuration, as: :json
      assert_response :conflict
      assert_equal "stale_revision", response.parsed_body.fetch("error")
      sign_out @owner
      sign_in @peer
      get @url, as: :json
      assert_response :forbidden
      patch @url, params: configuration(revision: 1), as: :json
      assert_response :forbidden
      sign_out @peer
      sign_in @owner
      @room.participants.find_by!(user: @peer).destroy!
      @room.participants.create!(user: @peer)
      get @url, as: :json
      assert_response :forbidden
      patch @url, params: configuration(revision: 1), as: :json
      assert_response :forbidden
    end
  end

  test "explicit owner editor projection preserves exact current configuration without exposing it to peer" do
    editor_url = room_ai_dialogue_configuration_path(@room, view: "editor")
    sign_in @owner
    get editor_url, as: :json
    assert_response :forbidden
    enable_scope
    get editor_url, as: :json
    assert_response :success
    assert_equal "off", response.parsed_body.fetch("configured_mode")
    assert_equal({"current_goal_revision" => 1, "current_goal_source" => "personal_dialogue_goal",
      "configuration" => nil}, response.parsed_body.fetch("editor"))
    assert_equal "private, no-store", response.headers["Cache-Control"]

    patch @url, params: configuration, as: :json
    assert_response :success
    refute response.parsed_body.key?("editor")

    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
      "AiUsageReservation.count", "Message.count", "AiDialogueSimulation.count", "AiDialogueOwnerReceipt.count"] do
      get @url, as: :json
      assert_response :success
      refute response.parsed_body.key?("editor")
      get editor_url, as: :json
      assert_response :success
      result = response.parsed_body
      config = result.dig("editor", "configuration")
      expected = AiWorkspace::DialogueScript.new(configuration[:automation][:script].deep_stringify_keys)
      assert_equal expected.definition, config.fetch("script")
      assert_equal({"timezone" => "Etc/UTC", "windows" => [[1, 0, 1440]]}, config.fetch("schedule"))
      assert_equal "not_selected", config.fetch("instruction_state")
      assert_equal "not_selected", config.fetch("knowledge_state")
      assert_nil config.fetch("knowledge_receipt")
      assert_equal 1, result.fetch("revision")
      assert_equal false, result.fetch("actual_auto_send_authorized")
      assert_equal false, result.fetch("actual_spend_authorized")

      sign_out @owner
      sign_in @peer
      get editor_url, as: :json
      assert_response :forbidden
      get room_ai_dialogue_consent_path(@room, view: "editor"), as: :json
      assert_response :success
      refute response.parsed_body.key?("editor")
      refute response.parsed_body.key?("script")

      sign_out @peer
      sign_in @owner
      @room.participants.find_by!(user: @peer).destroy!
      @room.participants.create!(user: @peer)
      enable_scope # even a newly scoped membership must not see the old revision
      get editor_url, as: :json
      assert_response :forbidden
    end
  end

  test "dependency review is owner scoped, explicit, read only and bound to exact current references" do
    url = room_ai_dialogue_dependencies_path(@room)
    instruction = RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Verify staging validation only. Do not approve any production change, price or deadline.")
    assets = AiWorkspace::KnowledgeAssets.new
    shared = assets.create!(room: @room, actor: @peer,
      text: "Staging order validation returns HTTP 422 for zero quantity. The production behavior has not been verified.")
    shared = assets.share!(room: @room, actor: @peer, id: shared.id,
      expected_revision: shared.lock_version, confirmed: true)
    private_asset = assets.create!(room: @room, actor: @peer,
      text: "Private investigation notes: the validation rule still needs confirmation.")
    selection = {automation: {expected_revision: 0, goal_revision: 1,
      instruction_revision: 1, knowledge_ids: [shared.id]}}
    post url, params: selection, as: :json
    assert_response :unauthorized
    sign_in @owner
    post url, params: selection, as: :json
    assert_response :forbidden
    enable_scope
    receipt = nil
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
      "AiUsageReservation.count", "AiDialogueSimulation.count", "AiDialogueOwnerReceipt.count",
      "Message.count", "Notification.count", "AiKnowledgeAsset.count", "AiConversationGoal.count"] do
      post url, params: selection, as: :json
      assert_response :success
      assert_equal "private, no-store", response.headers["Cache-Control"]
      result = response.parsed_body
      assert_equal 0, result.fetch("revision")
      assert_equal "personal_dialogue_goal", result.fetch("goal_source")
      assert_equal 1, result.dig("goal", "revision")
      assert_equal instruction.content, result.dig("instruction", "text")
      assert_equal [shared.id], result.fetch("knowledge_rows").map { |row| row.fetch("id") }
      assert_equal shared.body, result.fetch("knowledge_rows").first.fetch("text")
      assert_equal shared.lock_version, result.fetch("knowledge_rows").first.fetch("revision")
      assert_equal false, result.fetch("actual_auto_send_authorized")
      assert_equal false, result.fetch("actual_spend_authorized")
      receipt = result.fetch("knowledge_receipt")
      assert_equal [shared.id], receipt.fetch("ids")
      post url, params: selection.deep_merge(automation: {knowledge_ids: [private_asset.id]}), as: :json
      assert_response :unprocessable_entity
      refute_includes response.body, private_asset.body
      post url, params: selection.deep_merge(automation: {goal_revision: 99}), as: :json
      assert_response :unprocessable_entity
      post url, params: selection.deep_merge(automation: {instruction_revision: 99}), as: :json
      assert_response :unprocessable_entity
    end
    publish = configuration.deep_merge(automation: {instruction_revision: 1, knowledge_receipt: receipt})
    patch @url, params: publish, as: :json
    assert_response :success
    first = AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: 1)
    assert_equal receipt, first.snapshot.configuration.knowledge_receipt
    assert_equal 1, first.snapshot.configuration.instruction_revision
    post url, params: selection, as: :json
    assert_response :conflict
    assets.revoke!(room: @room, actor: @peer, id: shared.id, expected_revision: shared.lock_version)
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiUsageReservation.count", "Message.count"] do
      patch @url, params: publish.deep_merge(automation: {expected_revision: 1}), as: :json
      assert_response :unprocessable_entity
    end
    sign_out @owner
    sign_in @peer
    post url, params: selection.deep_merge(automation: {expected_revision: 1}), as: :json
    assert_response :forbidden
  end

  def decision(revision: 1, event_id: nil, granted: true, confirmed: true)
    {consent: {expected_revision: revision, expected_event_id: event_id,
      granted: granted, confirmed: confirmed}}
  end

  test "separate peer review and decision CAS never authorize actual automation or disclose private configuration" do
    peer_url = room_ai_dialogue_consent_path(@room)
    sign_in @peer
    get peer_url, as: :json
    assert_response :forbidden
    enable_scope
    get peer_url, as: :json
    assert_response :success
    assert_equal "off", response.parsed_body.fetch("configured_mode")
    assert_equal false, response.parsed_body.fetch("review_available")
    sign_out @peer
    sign_in @owner
    get peer_url, as: :json
    assert_response :forbidden
    patch peer_url, params: decision, as: :json
    assert_response :forbidden
    patch @url, params: configuration(mode: "auto_limited"), as: :json
    assert_response :success
    sign_out @owner
    sign_in @peer
    grant = nil
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiRoomContextConsent.count", "Message.count",
      "Notification.count", "AiUsageReservation.count", "AiDialogueSimulation.count", "AiDialogueOwnerReceipt.count"] do
      assert_no_difference "AiDialogueConsentEvent.count" do
        get peer_url, as: :json
        assert_response :success
        result = response.parsed_body
        assert_equal "private, no-store", response.headers["Cache-Control"]
        assert_equal "auto_limited", result.fetch("configured_mode")
        assert_equal "pending", result.fetch("peer_decision_at_revision")
        assert_equal true, result.fetch("review_available")
        assert_nil result.fetch("expected_event_id")
        assert_equal "Etc/UTC", result.dig("schedule", "timezone")
        assert_equal [[1, 0, 1440]], result.dig("schedule", "windows")
        assert_equal 2, result.fetch("max_turns")
        assert_equal false, result.fetch("actual_auto_send_authorized")
        assert_equal false, result.fetch("actual_spend_authorized")
        %w[script goal_revision instruction_revision knowledge_receipt peer_id owner_id].each do |key|
          refute result.key?(key)
        end
        patch peer_url, params: decision(confirmed: false), as: :json
        assert_response :unprocessable_entity
        patch peer_url, params: decision.deep_merge(consent: {owner_id: @owner.id}), as: :json
        assert_response :unprocessable_entity
      end
      assert_difference "AiDialogueConsentEvent.count", 1 do
        patch peer_url, params: decision, as: :json
        assert_response :success
        assert_equal "granted", response.parsed_body.fetch("peer_decision_at_revision")
        grant = response.parsed_body.fetch("expected_event_id")
        assert_equal @peer.id, AiDialogueConsentEvent.find(grant).user_id
        assert_equal "unavailable", response.parsed_body.fetch("runtime_status")
      end
      assert_no_difference "AiDialogueConsentEvent.count" do
        patch peer_url, params: decision, as: :json
        assert_response :conflict
      end
      AiRoomContextConsent.find_by!(room: @room, user: @peer).revoke!
      assert_difference "AiDialogueConsentEvent.count", 1 do
        patch peer_url, params: decision(event_id: grant, granted: false), as: :json
        assert_response :success
        assert_equal "revoked", response.parsed_body.fetch("peer_decision_at_revision")
      end
      revoked = response.parsed_body.fetch("expected_event_id")
      assert_no_difference "AiDialogueConsentEvent.count" do
        patch peer_url, params: decision(event_id: revoked), as: :json
        assert_response :unprocessable_entity
        assert_equal "prerequisite_consent_required", response.parsed_body.fetch("error")
      end
    end
  end

  test "peer decision does not survive a new policy revision or replaced membership" do
    enable_scope
    peer_url = room_ai_dialogue_consent_path(@room)
    sign_in @owner
    patch @url, params: configuration, as: :json
    assert_response :success
    sign_out @owner
    sign_in @peer
    patch peer_url, params: decision, as: :json
    assert_response :success
    grant = response.parsed_body.fetch("expected_event_id")
    sign_out @peer
    sign_in @owner
    patch @url, params: configuration(revision: 1, mode: "autonomous"), as: :json
    assert_response :success
    sign_out @owner
    sign_in @peer
    assert_no_difference ["AiDialogueConsentEvent.count", "AiUsageReservation.count", "Message.count"] do
      get peer_url, as: :json
      assert_response :success
      assert_equal 2, response.parsed_body.fetch("revision")
      assert_equal "pending", response.parsed_body.fetch("peer_decision_at_revision")
      assert_nil response.parsed_body.fetch("expected_event_id")
      patch peer_url, params: decision(event_id: grant), as: :json
      assert_response :conflict
      patch peer_url, params: decision(revision: 2, event_id: grant), as: :json
      assert_response :conflict
      @room.participants.find_by!(user: @peer).destroy!
      @room.participants.create!(user: @peer)
      get peer_url, as: :json
      assert_response :forbidden
      patch peer_url, params: decision(revision: 2), as: :json
      assert_response :forbidden
    end
  end
end
