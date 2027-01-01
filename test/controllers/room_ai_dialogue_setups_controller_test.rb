# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class RoomAiDialogueSetupsControllerTest < ActionDispatch::IntegrationTest
  include Devise::Test::IntegrationHelpers

  def setup
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer], "private_#{[@owner.id, @peer.id].sort.join('_')}")
    [@owner, @peer].each { |user| AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant! }
    AiConversationGoal.create!(room: @room, user: @owner, revision: 1, active: true,
      purpose: "Collect staging order validation evidence before estimating; no price or deadline approved.")
    @url = room_ai_dialogue_setup_path(@room)
    @review_url = review_room_ai_dialogue_setup_path(@room)
    @peer_url = peer_room_ai_dialogue_setup_path(@room)
  end

  def selection
    {expected_revision: 0, preset: "clarify_and_handoff_v1", locale: "ru",
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      schedule: {timezone: "Etc/UTC", windows: (1..7).map { |day| [day, 0, 1440] }},
      use_instruction: false}
  end

  test "closed pilot HTTP binds owner review, customer consent and withdrawal after scope shutdown" do
    old_scope = ENV[AiWorkspace::DialoguePilotScope::ENV_KEY]
    old_cohort = ENV[PilotCohortAccess::ENV_KEY]
    pair = [@room.id, @owner.id, @peer.id].join(":")
    ENV[PilotCohortAccess::ENV_KEY] = pair
    ENV[AiWorkspace::DialoguePilotScope::ENV_KEY] = "#{pair}:#{'a' * 32}"
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Answer opening hours only. The workshop is open Monday to Friday 10:00 to 18:00. Hand off pricing.")
    terms = selection.merge(goal_source: "room_instructions", use_instruction: true, max_turns: 1, locale: "en")
    sign_in @owner
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
      post @review_url, params: {automation: terms}, as: :json
      assert_response :not_found
      DemoAccessPolicy.stub(:pilot_setup_available?, true) do
        assert_no_difference ["AiUsageReservation.count", "Message.count", "AiDialogueIntakeActivationEvent.count"] do
          get room_ai_dialogue_setup_result_path(@room), as: :json
          assert_response :not_found
          post @review_url, params: {automation: terms}, as: :json
          assert_response :success
          proof = response.parsed_body.fetch("review_token")
          request_terms = terms.merge(confirmed: true, review_token: proof)
          patch @url, params: {automation: request_terms.merge(max_duration_seconds: 240)}, as: :json
          assert_response :conflict
          patch @url, params: {automation: request_terms}, as: :json
          assert_response :success
          revision = response.parsed_body.fetch("applied_revision")
          assert AiDialoguePolicyRevision.find_by!(room: @room, revision: revision).pilot_live?
          sign_out @owner
          sign_in @peer
          post @review_url, params: {automation: terms}, as: :json
          assert_response :forbidden
          get @peer_url, as: :json
          assert_response :success
          assert_equal true, response.parsed_body.fetch("grant_available")
          assert_equal false, response.parsed_body.fetch("send_authorized")
          refute_includes response.body, "workshop"
          decision = {expected_revision: revision, expected_event_id: nil, confirmed: true, granted: true}
          patch @peer_url, params: {consent: decision.merge(owner_id: @owner.id)}, as: :json
          assert_response :unprocessable_entity
          patch @peer_url, params: {consent: decision}, as: :json
          assert_response :success
          event_id = response.parsed_body.fetch("expected_event_id")
          assert_equal "granted", response.parsed_body.fetch("peer_decision")
          patch @peer_url, params: {consent: decision}, as: :json
          assert_response :conflict
          ENV.delete(AiWorkspace::DialoguePilotScope::ENV_KEY)
          patch @peer_url, params: {consent: decision.merge(expected_event_id: event_id, granted: false)}, as: :json
          assert_response :success
          assert_equal "revoked", response.parsed_body.fetch("peer_decision")
          assert_equal false, response.parsed_body.fetch("grant_available")
        end
      end
    end
  ensure
    ENV[AiWorkspace::DialoguePilotScope::ENV_KEY] = old_scope
    ENV[PilotCohortAccess::ENV_KEY] = old_cohort
  end

  test "authenticated owner reviews applies reloads and stops an exact preset without runtime effects" do
    get @url, as: :json
    assert_response :unauthorized
    sign_in @owner
    get @url, as: :json
    assert_response :success
    assert_equal "private, no-store", response.headers["Cache-Control"]
    assert_equal "not_configured", response.parsed_body.dig("setup", "status")
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
      "AiUsageReservation.count", "AiDialogueSimulation.count", "Message.count", "Notification.count"] do
      post @review_url, params: {automation: selection}, as: :json
      assert_response :success
      assert_equal "review", response.parsed_body.fetch("status")
      refute response.parsed_body.key?("knowledge_receipt")
    end
    token = response.parsed_body.fetch("review_token")
    assert_no_difference ["AiDialogueConsentEvent.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
      assert_difference "AiDialoguePolicyRevision.count", 1 do
        patch @url, params: {automation: selection.merge(confirmed: true, review_token: token)}, as: :json
        assert_response :success
        assert_equal 1, response.parsed_body.fetch("applied_revision")
        assert_equal "clarify_and_handoff_v1", response.parsed_body.dig("setup", "preset")
      end
      get @url, as: :json
      assert_response :success
      assert_equal "ru", response.parsed_body.dig("setup", "locale")
      assert_equal "automation_consent_required", response.parsed_body.dig("readiness", "blocker")
      assert_equal false, response.parsed_body.dig("setup", "activation_available")
      patch @url, params: {automation: selection.merge(confirmed: true, review_token: token)}, as: :json
      assert_response :conflict
      patch @url, params: {automation: {mode: "off", expected_revision: 1, confirmed: true}}, as: :json
      assert_response :success
      assert_equal "off", response.parsed_body.dig("setup", "status")
    end
  end

  test "actual peer reviews safe terms grants and withdraws without owner private data or runtime authority" do
    sign_in @owner
    post @review_url, params: {automation: selection}, as: :json
    assert_response :success
    token = response.parsed_body.fetch("review_token")
    patch @url, params: {automation: selection.merge(confirmed: true, review_token: token)}, as: :json
    assert_response :success
    sign_out @owner
    sign_in @peer
    get @url, as: :json
    assert_equal "not_configured", response.parsed_body.dig("setup", "status")
    get @peer_url, as: :json
    assert_response :success
    terms = response.parsed_body
    assert_equal "configured", terms.fetch("status")
    assert_equal true, terms.fetch("grant_available")
    %w[goal goal_revision script review_token knowledge_receipt owner_id].each { |key| refute terms.key?(key) }
    decision = {expected_revision: terms.fetch("revision"), expected_event_id: nil, granted: true, confirmed: true}
    assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count", "AiDialogueSimulation.count"] do
      assert_difference "AiDialogueConsentEvent.count", 1 do
        patch @peer_url, params: {consent: decision}, as: :json
        assert_response :success
        assert_equal "granted", response.parsed_body.fetch("peer_decision")
        assert_equal false, response.parsed_body.fetch("send_authorized")
      end
      event = response.parsed_body.fetch("expected_event_id")
      AiRoomContextConsent.find_by!(room: @room, user: @owner).revoke!
      get @peer_url, as: :json
      assert_response :success
      assert_equal "review_required", response.parsed_body.fetch("status")
      assert_equal true, response.parsed_body.fetch("withdraw_available")
      patch @peer_url, params: {consent: decision.merge(expected_event_id: event, granted: false)}, as: :json
      assert_response :success
      assert_equal "revoked", response.parsed_body.fetch("peer_decision")
    end
  end

  test "FAQ preview uses only current unique owner answers and invalidates a revoked review" do
    sign_in @owner
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Answer opening hours only. Hand off all other requests.")
    terms = selection.merge(goal_source: "room_instructions", use_instruction: true)
    assets = AiWorkspace::KnowledgeAssets.new
    share = lambda do |actor, question, answer|
      item = assets.create!(room: @room, actor: actor, text: "FAQ/1\nQ: #{question}\nA: #{answer}")
      assets.share!(room: @room, actor: actor, id: item.id, expected_revision: item.lock_version, confirmed: true)
      item.reload
    end
    friday = share.call(@owner, "Friday?", "Open until 18:00 UTC.")
    share.call(@peer, "Friday?", "Peer answer")
    share.call(@owner, "Saturday?", "First conflicting answer")
    share.call(@owner, "Saturday?", "Second conflicting answer")
    assets.create!(room: @room, actor: @owner, text: "FAQ/1\nQ: Sunday?\nA: Private answer")
    assert_no_difference ["AiUsageReservation.count", "Message.count", "AiDialoguePolicyRevision.count"] do
      post @review_url, params: {automation: terms}, as: :json
      assert_response :success
      preview = response.parsed_body.fetch("faq_preview")
      assert_equal ["Friday?", "Saturday?"], preview.pluck("question")
      assert_equal "Open until 18:00 UTC.", preview.first.fetch("answer")
      assert_equal [{"ref" => "K#{friday.id}", "revision" => friday.lock_version}], preview.first.fetch("sources")
      assert_nil preview.last.fetch("answer")
      assert_equal 2, preview.last.fetch("sources").size
      refute_match(/conflicting answer|Peer answer|Private answer/, response.body)
      token = response.parsed_body.fetch("review_token")
      assets.revoke!(room: @room, actor: @owner, id: friday.id, expected_revision: friday.lock_version)
      patch @url, params: {automation: terms.merge(confirmed: true, review_token: token)}, as: :json
      assert_response :conflict
      post @review_url, params: {automation: terms}, as: :json
      assert_response :success
      assert_equal ["Saturday?"], response.parsed_body.fetch("faq_preview").pluck("question")
    end
  end

  test "product review returns a specific capacity blocker without dropping approved sources" do
    assets = AiWorkspace::KnowledgeAssets.new
    ["a" * 2400, "Staging validation still requires a redacted reproduction payload."].each do |body|
      asset = assets.create!(room: @room, actor: @peer, text: body)
      assets.share!(room: @room, actor: @peer, id: asset.id,
        expected_revision: asset.lock_version, confirmed: true)
    end
    sign_in @owner
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count", "AiUsageReservation.count", "Message.count"] do
      post @review_url, params: {automation: selection}, as: :json
      assert_response :unprocessable_entity
      assert_equal "source_capacity_exceeded", response.parsed_body.fetch("error")
    end
  end

  test "shared room goal is explicit and missing or changed instruction cannot fall back to a private goal" do
    sign_in @owner
    shared_selection = selection.merge(goal_source: "room_instructions", use_instruction: true)
    personal = AiConversationGoal.find_by!(room: @room, user: @owner)
    before = personal.public_snapshot
    assert_no_difference ["AiConversationGoal.count", "AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
      "AiUsageReservation.count", "Message.count", "Notification.count"] do
      get @url, as: :json
      assert_response :success
      assert_equal({"status" => "required", "source" => "room_instructions", "revision" => nil},
        response.parsed_body.fetch("goal_prerequisite"))
      post @review_url, params: {automation: shared_selection}, as: :json
      assert_response :unprocessable_entity
      assert_equal "shared_goal_required", response.parsed_body.fetch("error")
      post @review_url, params: {automation: shared_selection.merge(use_instruction: false)}, as: :json
      assert_response :unprocessable_entity
      post @review_url, params: {automation: shared_selection.merge(goal_source: "personal_goal")}, as: :json
      assert_response :unprocessable_entity
    end
    first = RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Verify staging POST /orders returns HTTP 422 for zero quantity. No production change, price or deadline approved.")
    post @review_url, params: {automation: shared_selection}, as: :json
    assert_response :success
    review = response.parsed_body
    assert_equal "room_instructions", review.fetch("goal_source")
    assert_equal first.content, review.dig("goal", "purpose")
    assert_not_includes response.body, before.fetch(:purpose)
    token = review.fetch("review_token")
    second = RoomAiInstructionRevision.create!(room: @room, editor: @peer, revision_number: 2,
      content: "Collect the redacted staging request and confirm the quantity validation rule before estimating. Production behavior is unverified.")
    assert_no_difference ["AiConversationGoal.count", "AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
      "AiUsageReservation.count", "Message.count", "Notification.count"] do
      patch @url, params: {automation: shared_selection.merge(confirmed: true, review_token: token)}, as: :json
      assert_response :conflict
      post @review_url, params: {automation: shared_selection}, as: :json
      assert_response :success
      assert_equal second.content, response.parsed_body.dig("goal", "purpose")
      assert_equal before, personal.reload.public_snapshot
    end
    token = response.parsed_body.fetch("review_token")
    assert_no_difference ["AiConversationGoal.count", "AiDialogueConsentEvent.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
      assert_difference "AiDialoguePolicyRevision.count", 1 do
        patch @url, params: {automation: shared_selection.merge(confirmed: true, review_token: token)}, as: :json
        assert_response :success
        assert_equal "room_instructions", response.parsed_body.dig("setup", "goal_source")
        assert_equal 2, response.parsed_body.dig("setup", "goal_revision")
      end
      row = AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: 1)
      assert_equal 2, row.goal_revision
      assert_equal "room_instructions", row.configuration.fetch("product_goal_source")
      assert_equal Digest::SHA256.hexdigest(second.content), row.configuration.fetch("instruction_sha256")
      get @url, as: :json
      assert_equal "configured", response.parsed_body.dig("setup", "status")
      assert_equal 2, response.parsed_body.dig("goal_prerequisite", "revision")
      assert_equal before, personal.reload.public_snapshot
    end
  end

  test "shared goal setup without a personal record invalidates peer agreement on room instruction revision change" do
    AiConversationGoal.find_by!(room: @room, user: @owner).destroy!
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Collect staging quantity validation evidence; no commercial commitment or production behavior is approved.")
    shared_selection = selection.merge(goal_source: "room_instructions", use_instruction: true)
    sign_in @owner
    post @review_url, params: {automation: shared_selection}, as: :json
    assert_response :success
    token = response.parsed_body.fetch("review_token")
    assert_no_difference ["AiConversationGoal.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
      patch @url, params: {automation: shared_selection.merge(confirmed: true, review_token: token)}, as: :json
      assert_response :success
      sign_out @owner
      sign_in @peer
      get @peer_url, as: :json
      assert_response :success
      assert_equal true, response.parsed_body.fetch("grant_available")
      refute response.parsed_body.key?("goal")
      patch @peer_url, params: {consent: {expected_revision: 1, expected_event_id: nil, granted: true, confirmed: true}}, as: :json
      assert_response :success
      event = response.parsed_body.fetch("expected_event_id")
      RoomAiInstructionRevision.create!(room: @room, editor: @peer, revision_number: 2,
        content: "Verify the staging reproduction with a redacted payload before selecting a fix. No approved price or deadline.")
      get @peer_url, as: :json
      assert_equal "review_required", response.parsed_body.fetch("status")
      assert_equal false, response.parsed_body.fetch("grant_available")
      assert_equal true, response.parsed_body.fetch("withdraw_available")
      patch @peer_url, params: {consent: {expected_revision: 1, expected_event_id: event, granted: false, confirmed: true}}, as: :json
      assert_response :success
      assert_equal "revoked", response.parsed_body.fetch("peer_decision")
      sign_out @peer
      sign_in @owner
      get @url, as: :json
      assert_equal "review_required", response.parsed_body.dig("setup", "status")
      assert_equal "policy_dependencies_changed", response.parsed_body.dig("readiness", "blocker")
      patch @url, params: {automation: {mode: "off", expected_revision: 1, confirmed: true}}, as: :json
      assert_response :success
      assert_equal "off", response.parsed_body.dig("setup", "status")
    end
  end

  def seed_pending_product_preview!
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify the redacted staging order validation before any quote or production change.")
    store = AiWorkspace::DialoguePolicyStore.new
    args = {actor: @owner, room: @room}
    selected = selection.merge(locale: "en", goal_source: "room_instructions", use_instruction: true,
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC",
        windows: (1..7).map { |day| [day, 0, 1440] }))
    review = store.review_product_preset!(**args, **selected)
    store.apply_product_preset!(**args, **selected, review_token: review.fetch(:review_token), confirmed: true)
    grant = store.record_product_peer_consent!(actor: @peer, room: @room, owner_id: @owner.id,
      expected_revision: 1, expected_event_id: nil, granted: true, confirmed: true)
    store.set_product_intake_activation!(**args, expected_revision: 1,
      expected_consent_event_id: grant, expected_activation_event_id: nil, enabled: true, confirmed: true)
    travel 2.seconds
    source = @room.messages.create!(user: @peer,
      body: "Staging POST /orders returns HTTP 422; the reproduction needs clarification and no price is approved.")
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    evidence = AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(**args)
    payload = JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
      "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}])
    journal = AiWorkspace::DialogueSimulationJournal.new
    journal.record_next_product_result!(**args, evidence: evidence, body: payload, confirmed: true)
    [source, evidence, journal.read_product_result!(**args, id: evidence.run_id).question]
  end

  test "product pending preview is owner scoped read only and discard is exact explicit and one shot" do
    url = room_ai_dialogue_setup_result_path(@room)
    get url, as: :json
    assert_response :unauthorized
    sign_in @owner
    get url, as: :json
    assert_response :success
    assert_equal "empty", response.parsed_body.fetch("status")
    source, evidence, question = seed_pending_product_preview!
    identity = {id: evidence.run_id, expected_revision: evidence.policy_revision, expected_sequence: 5}
    assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulation.count",
      "AiDialogueConsentEvent.count", "AiDialogueIntakeActivationEvent.count",
      "AiEvidenceReviewEvent.count", "Message.count", "Notification.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      assert_no_difference "AiDialogueSimulationEvent.count" do
        get url, as: :json
        assert_response :success
        assert_equal "private, no-store", response.headers["Cache-Control"]
        result = response.parsed_body
        assert_equal "pending_review", result.fetch("status")
        assert_equal question, result.fetch("question")
        assert_equal identity.stringify_keys, result.fetch("discard")
        assert_equal true, result.fetch("preview_only")
        assert_equal "unavailable", result.fetch("runtime_status")
        %w[paid_authorized send_authorized].each { |key| assert_equal false, result.fetch(key) }
        assert_not_includes response.body, source.body
        assert_not_includes response.body, evidence.fingerprint
        get "#{url}?id=#{evidence.run_id}", as: :json
        assert_response :unprocessable_entity
        patch url, params: {result: identity.merge(confirmed: false)}, as: :json
        assert_response :unprocessable_entity
        patch url, params: {result: identity.merge(confirmed: true, expected_sequence: 4)}, as: :json
        assert_response :conflict
        sign_out @owner
        sign_in @peer
        get url, as: :json
        assert_response :success
        assert_equal "empty", response.parsed_body.fetch("status")
        assert_nil response.parsed_body.fetch("discard")
        assert_nil response.parsed_body.fetch("question")
        patch url, params: {result: identity.merge(confirmed: true)}, as: :json
        assert_response :conflict
        sign_out @peer
        sign_in @owner
        get room_ai_dialogue_setup_result_path(rooms(:one)), as: :json
        assert_response :forbidden
      end
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        patch url, params: {result: identity.merge(confirmed: true)}, as: :json
        assert_response :success
        assert_equal "discarded", response.parsed_body.fetch("status")
        assert_equal false, response.parsed_body.fetch("send_authorized")
      end
      assert_no_difference "AiDialogueSimulationEvent.count" do
        patch url, params: {result: identity.merge(confirmed: true)}, as: :json
        assert_response :conflict
        get url, as: :json
        assert_equal "empty", response.parsed_body.fetch("status")
      end
    end
  ensure
    travel_back
  end

  test "stale pending preview hides content but permits exact restrictive discard" do
    source, evidence, question = seed_pending_product_preview!
    url = room_ai_dialogue_setup_result_path(@room)
    source.update_columns(body: "Correction: staging reproduction is withdrawn; no estimate or deployment is approved.")
    sign_in @owner
    assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count",
      "AiDialogueConsentEvent.count", "AiDialogueIntakeActivationEvent.count"] do
      assert_no_difference "AiDialogueSimulationEvent.count" do
        get url, as: :json
        assert_response :success
        result = response.parsed_body
        assert_equal "pending_unavailable", result.fetch("status")
        assert_nil result.fetch("question")
        assert_not_includes response.body, question
        assert_equal evidence.run_id, result.dig("discard", "id")
        Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
          get url, as: :json
          assert_response :not_found
          patch url, params: {result: result.fetch("discard").merge("confirmed" => true)}, as: :json
          assert_response :not_found
        end
      end
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        patch url, params: {result: {id: evidence.run_id, expected_revision: evidence.policy_revision,
          expected_sequence: 5, confirmed: true}}, as: :json
        assert_response :success
        assert_equal "discarded", response.parsed_body.fetch("status")
      end
    end
  ensure
    travel_back
  end

  test "product API rejects forged sources and owner IDs stale proof wrong media and nonmembers" do
    sign_in @owner
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count", "AiUsageReservation.count"] do
      post @review_url, params: {automation: selection.merge(knowledge_ids: [1])}, as: :json
      assert_response :unprocessable_entity
      post @review_url, params: {automation: selection}
      assert_response :unsupported_media_type
      post @review_url, params: {automation: selection}, as: :json
      assert_response :success
      token = response.parsed_body.fetch("review_token")
      patch @url, params: {automation: selection.merge(max_turns: 3, confirmed: true, review_token: token)}, as: :json
      assert_response :conflict
      patch @peer_url, params: {consent: {owner_id: @peer.id, expected_revision: 1,
        expected_event_id: nil, granted: true, confirmed: true}}, as: :json
      assert_response :unprocessable_entity
      get room_ai_dialogue_setup_path(rooms(:one)), as: :json
      assert_response :forbidden
      @room.participants.find_by!(user: @owner).destroy!
      get @url, as: :json
      assert_response :forbidden
    end
  end
end
