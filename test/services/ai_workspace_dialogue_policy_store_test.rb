# frozen_string_literal: true

require "test_helper"
require "securerandom"
require "minitest/mock"

class AiWorkspaceDialoguePolicyStoreTest < ActiveSupport::TestCase
  def setup
    @owner, @peer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @peer],
      "private_#{[@owner.id, @peer.id].sort.join('_')}")
    [@owner, @peer].each do |user|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
    end
    AiConversationGoal.create!(room: @room, user: @owner, revision: 1, active: true,
      purpose: "Investigate staging order validation without committing to an unapproved price.")
    @store = AiWorkspace::DialoguePolicyStore.new
  end

  def dialogue_script
    {"version" => 1, "entry" => "reproduction", "facts" => ["staging_reproduced"],
      "steps" => [
        {"id" => "reproduction", "kind" => "ask", "fact" => "staging_reproduced",
          "question" => "Does a zero-quantity POST /orders reproduce HTTP 422 in staging? No production change or price is approved.",
          "next" => "decision"},
        {"id" => "decision", "kind" => "branch", "fact" => "staging_reproduced",
          "if_true" => "goal", "if_false" => "handoff"},
        {"id" => "goal", "kind" => "complete", "requires" => {"staging_reproduced" => true}},
        {"id" => "handoff", "kind" => "handoff", "reason" => "missing_required_fact"}
      ]}
  end

  def policy_attributes
    {actor: @owner, room: @room, expected_revision: 0,
      mode: "suggest", confirmed: true, allowed_peer_ids: [@peer.id],
      max_spend_ticks: 1_000_000_000, max_turns: 2,
      max_duration_seconds: 300, goal_revision: 1, channel: "chat", script: dialogue_script,
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC",
        windows: (1..7).map { |day| [day, 0, 1440] })}
  end

  def publish(**changes)
    @store.publish!(**policy_attributes.merge(changes))
  end

  def consent(**changes)
    @store.record_peer_consent!(**{actor: @peer, room: @room, owner_id: @owner.id,
      expected_revision: 1, expected_event_id: nil, granted: true,
      confirmed: true}.merge(changes))
  end

  def inbound
    @room.messages.create!(user: @peer,
      body: "The staging POST /orders returns HTTP 422. The USD 1,200 estimate is not approved.")
  end

  def check(message, revision: 1)
    @store.check_current(actor: @owner, room: @room, source_message_id: message.id,
      expected_revision: revision)
  end

  def product_preset_selection
    {expected_revision: 0, preset: "clarify_and_handoff_v1", locale: "en",
      max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
      schedule: policy_attributes.fetch(:schedule), use_instruction: false}
  end

  def shared_product_selection
    product_preset_selection.merge(goal_source: "room_instructions", use_instruction: true)
  end

  def publish_shared_product!(selection = shared_product_selection)
    args = {actor: @owner, room: @room}
    review = @store.review_product_preset!(**args, **selection)
    @store.apply_product_preset!(**args, **selection, review_token: review.fetch(:review_token), confirmed: true)
  end

  def product_grant(**changes)
    @store.record_product_peer_consent!(**{actor: @peer, room: @room, owner_id: @owner.id,
      expected_revision: 1, expected_event_id: nil, granted: true, confirmed: true}.merge(changes))
  end

  def observe_product_event(message, **changes)
    @store.observe_product_inbound(**{actor: @owner, room: @room, source_message_id: message.id,
      expected_revision: 1}.merge(changes))
  end

  def assert_product_observation_blocked(reason, observation)
    assert_equal :blocked, observation.status
    assert_equal reason, observation.reason
    assert_nil observation.source_message_id
    assert_nil observation.source_version
    assert_nil observation.consent_event_id
    refute observation.activation_available?
    refute observation.paid_authorized?
    refute observation.send_authorized?
  end

  test "product inbound observation requires exact shared goal and fresh human event after explicit consent without any execution authority" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Collect redacted staging order validation evidence; no production fix, price or deadline is approved.")
    # No personal fallback: the shared goal is the only product goal.
    AiConversationGoal.where(room: @room, user: @owner).delete_all
    before_policy = inbound
    assert_product_observation_blocked :product_setup_required, observe_product_event(before_policy)
    travel 2.seconds
    publish_shared_product!
    before_grant = inbound
    assert_product_observation_blocked :automation_consent_required, observe_product_event(before_grant)
    travel 2.seconds
    grant = product_grant
    travel 2.seconds
    message = inbound
    own = @room.messages.create!(user: @owner,
      body: "Please confirm the staging validation rule before proposing a commercial commitment.")
    generated = @room.messages.create!(user: @peer, ai_assisted: true, origin: "ai_generated",
      body: "Please provide a redacted zero-quantity staging request.")
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
      "AiDialogueSimulation.count", "AiDialogueSimulationEvent.count", "AiDialogueOwnerReceipt.count",
      "AiDialogueOwnerTransportEvent.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
      observed = observe_product_event(message)
      assert_equal :event_observed, observed.status
      assert_equal :runtime_unavailable, observed.reason
      assert_equal [1, message.id, message.updated_at.utc.iso8601(6), grant],
        [observed.revision, observed.source_message_id, observed.source_version, observed.consent_event_id]
      assert observed.frozen?
      refute observed.activation_available?
      refute observed.paid_authorized?
      refute observed.send_authorized?
      assert_equal observed, observe_product_event(message)
      assert_equal :product_runtime_unavailable, check(message).reason
      assert_product_observation_blocked :event_outside_policy, observe_product_event(before_policy)
      assert_product_observation_blocked :event_before_consent, observe_product_event(before_grant)
      assert_product_observation_blocked :not_human_inbound, observe_product_event(own)
      assert_product_observation_blocked :not_human_inbound, observe_product_event(generated)
      assert_product_observation_blocked :stale_policy, observe_product_event(message, expected_revision: 2)
      assert_product_observation_blocked :permission_required, observe_product_event(message, room: rooms(:one))
    end
    travel 301.seconds
    assert_product_observation_blocked :event_expired, observe_product_event(message)
  ensure
    travel_back
  end

  test "product inbound observation never promotes legacy or private presets and revalidates exact consent and source version" do
    publish
    consent
    travel 2.seconds
    old = inbound
    assert_product_observation_blocked :product_setup_required, observe_product_event(old)
    # First product publication has product revision zero even after a legacy row.
    args = {actor: @owner, room: @room}
    selection = product_preset_selection
    review = @store.review_product_preset!(**args, **selection)
    private_policy = @store.apply_product_preset!(**args, **selection, review_token: review.fetch(:review_token), confirmed: true)
    assert_product_observation_blocked :product_preset_required,
      observe_product_event(old, expected_revision: private_policy.revision)
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Confirm staging HTTP 422 reproduction before any unapproved cost or delivery estimate.")
    policy = publish_shared_product!(shared_product_selection.merge(expected_revision: private_policy.revision))
    grant = product_grant(expected_revision: policy.revision)
    travel 2.seconds
    message = inbound
    observe = -> { observe_product_event(message, expected_revision: policy.revision) }
    original = observe.call
    assert_equal :event_observed, original.status
    travel 2.seconds
    message.update!(body: "Correction: staging HTTP 422 occurs only for quantity zero; no price or production fix approved.")
    changed = observe.call
    assert_equal :event_observed, changed.status
    assert_not_equal original.source_version, changed.source_version
    withdrawn = product_grant(expected_revision: policy.revision, expected_event_id: grant, granted: false)
    assert_product_observation_blocked :automation_consent_required, observe.call
    travel 2.seconds
    during_withdrawal = inbound
    travel 2.seconds
    current_grant = product_grant(expected_revision: policy.revision, expected_event_id: withdrawn)
    assert_product_observation_blocked :event_before_consent, observe.call
    assert_product_observation_blocked :event_before_consent,
      observe_product_event(during_withdrawal, expected_revision: policy.revision)
    travel 2.seconds
    fresh = inbound
    assert_equal current_grant, observe_product_event(fresh, expected_revision: policy.revision).consent_event_id
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 2,
      content: "Clarify the corrected staging validation rule; commercial and production commitments remain unapproved.")
    assert_no_difference ["AiDialogueSimulation.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
      assert_product_observation_blocked :policy_dependencies_changed,
        observe_product_event(fresh, expected_revision: policy.revision)
    end
  ensure
    travel_back
  end

  def set_intake_activation(grant, event: nil, enabled: true, **changes)
    @store.set_product_intake_activation!(**{actor: @owner, room: @room, expected_revision: 1,
      expected_consent_event_id: grant, expected_activation_event_id: event,
      enabled: enabled, confirmed: true}.merge(changes))
  end

  def intake_activation
    AiWorkspace::DialoguePolicyStore.new.observe_product_intake_activation(actor: @owner, room: @room)
  end

  def observe_armed_event(message, event, **changes)
    @store.observe_armed_product_inbound(**{actor: @owner, room: @room, source_message_id: message.id,
      expected_revision: 1, expected_activation_event_id: event}.merge(changes))
  end

  test "paid admission preflight cannot promote activation capacity profile metadata or rehearsal into spend authority" do
    service = AiWorkspace::DialoguePaidAdmissionPreflight.new
    scope = {actor: @owner, room: @room}
    assert_equal :product_setup_required, service.observe(**scope)[:reason]
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Collect redacted staging order validation evidence; no production fix, price or deadline is approved.")
    publish_shared_product!
    peer_grant = product_grant
    assert_equal :owner_activation_required, service.observe(**scope)[:reason]
    activation = set_intake_activation(peer_grant)
    rehearsal = AiWorkspace::DialoguePaidGrantRehearsal.new.grant!(**scope,
      expected_revision: 1, expected_activation_event_id: activation, expected_event_id: nil,
      max_total_ticks: 1_000_000_000, max_request_ticks: 1_000_000_000, max_turns: 1,
      expires_at: 2.minutes.from_now, confirmed: true)
    refute rehearsal[:paid_authorized]
    profile = AiWorkspace::DialogueProviderProfileStore.new
    # Deliberately stronger than the current profile contract: even forged
    # optimistic flags cannot substitute for unimplemented live proof gates.
    optimistic = {status: :verified, provider_identity_verified: true, model_access_verified: true,
      account_cap_verified: true, pricing_verified: true, tokenization_verified: true,
      privacy_terms_verified: true, paid_authorized: true}
    assert_no_difference ["AiDialoguePaidGrantEvent.count", "AiDialogueProviderProfile.count",
      "AiUsageReservation.count", "AiDialogueSimulation.count", "Message.count", "Notification.count"] do
      AiWorkspace::DialogueProviderProfileStore.stub(:new, profile) do
        profile.stub(:observe_current, optimistic) do
          result = service.observe(**scope)
          assert_equal :live_admission_unavailable, result[:reason]
          assert_equal [:account_billing_and_cap, :exact_tokenization_and_framing,
            :effective_pricing_and_fees, :privacy_retention_and_region, :explicit_live_owner_grant], result[:missing]
          refute result[:paid_authorized]
          refute result[:send_authorized]
          assert result.frozen?
          assert result[:missing].frozen?
        end
        profile.stub(:observe_current, {status: :test_fixture}) do
          result = service.observe(**scope)
          assert_includes result[:missing], :provider_identity_or_model_access
          refute result[:paid_authorized]
        end
      end
      assert_equal :product_setup_required, service.observe(actor: @peer, room: @room)[:reason]
      assert_equal :permission_required, service.observe(actor: nil, room: @room)[:reason]
      set_intake_activation(peer_grant, event: activation, enabled: false)
      assert_equal :owner_paused, service.observe(**scope)[:reason]
    end
  end

  test "paid grant rehearsal is separate append only bounded and never a live capability" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Collect redacted staging order validation evidence; no production fix, price or deadline is approved.")
    publish_shared_product!
    peer_grant = product_grant
    activation = set_intake_activation(peer_grant)
    service = AiWorkspace::DialoguePaidGrantRehearsal.new
    scope = {actor: @owner, room: @room}
    args = scope.merge(expected_revision: 1, expected_activation_event_id: activation,
      expected_event_id: nil, max_total_ticks: 1_000_000_000, max_request_ticks: 1_000_000_000,
      max_turns: 1, expires_at: 2.minutes.from_now, confirmed: true)
    assert_equal :not_recorded, service.observe(**scope)[:status]
    assert_no_difference "AiDialoguePaidGrantEvent.count" do
      assert_raises(AiWorkspace::Errors::InvalidSelection) { service.grant!(**args.merge(confirmed: false)) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { service.grant!(**args.merge(max_total_ticks: 2_000_000_000)) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { service.grant!(**args.merge(max_request_ticks: 1)) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { service.grant!(**args.merge(max_turns: 3)) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { service.grant!(**args.merge(expires_at: 1.hour.from_now)) }
      assert_raises(AiWorkspace::Errors::ConsentRequired) { service.grant!(**args.merge(expected_activation_event_id: activation + 1)) }
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { service.grant!(**args.merge(actor: @peer)) }
      Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
        assert_raises(AiWorkspace::Errors::Unauthorized) { service.grant!(**args) }
        assert_equal :unavailable, service.observe(**scope)[:status]
      end
    end
    result = nil
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
      "AiDialogueSimulation.count", "AiUsageReservation.count",
      "Message.count", "Notification.count"] do
      assert_difference "AiDialoguePaidGrantEvent.count", 1 do
        assert_no_difference "AiDialogueIntakeActivationEvent.count" do
          result = service.grant!(**args)
        end
      end
      row = AiDialoguePaidGrantEvent.find(result.fetch(:event_id))
      assert row.readonly?
      assert_equal "test_rehearsal", row.origin
      assert_equal activation, row.activation_event_id
      assert_raises(ActiveRecord::ReadOnlyRecord) { row.update!(granted: false) }
      observed = AiWorkspace::DialoguePaidGrantRehearsal.new.observe(**scope)
      assert_equal :rehearsal_current, observed[:status]
      assert_equal result[:fingerprint], observed[:fingerprint]
      [result, observed].each do |receipt|
        refute receipt[:paid_authorized]
        refute receipt[:send_authorized]
        refute receipt[:pricing_verified]
      end
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { service.grant!(**args) }
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) do
        service.grant!(**args.merge(expected_event_id: row.id))
      end
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        service.revoke!(actor: @peer, room: @room, expected_event_id: row.id, confirmed: true)
      end
      travel 121.seconds
      assert_equal :expired, service.observe(**scope)[:status]
      travel_back
      set_intake_activation(peer_grant, event: activation, enabled: false)
      assert_equal :stale, service.observe(**scope)[:status]
      assert_difference "AiDialoguePaidGrantEvent.count", 1 do
        revoked = service.revoke!(**scope, expected_event_id: row.id, confirmed: true)
        assert_equal :rehearsal_revoked, revoked[:status]
        refute revoked[:paid_authorized]
        assert_equal row.id, AiDialoguePaidGrantEvent.find(revoked[:event_id]).previous_event_id
      end
      assert_equal :rehearsal_revoked, service.observe(**scope)[:status]
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) do
        service.revoke!(**scope, expected_event_id: row.id, confirmed: true)
      end
    end
  end

  test "owner activation is durable explicit exact and independent of setup and peer agreement" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Collect redacted staging order validation evidence; no production fix, price or deadline is approved.")
    publish_shared_product!
    grant = product_grant
    travel 2.seconds
    before_activation = inbound
    assert_equal :not_armed, intake_activation.status
    assert_product_observation_blocked :owner_activation_required, observe_armed_event(before_activation, nil)
    assert_no_difference "AiDialogueIntakeActivationEvent.count" do
      assert_raises(AiWorkspace::Errors::InvalidSelection) { set_intake_activation(grant, confirmed: false) }
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { set_intake_activation(grant + 1) }
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { set_intake_activation(grant, actor: @peer) }
      Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
        assert_raises(AiWorkspace::Errors::Unauthorized) { set_intake_activation(grant) }
        assert_equal :blocked, intake_activation.status
      end
    end
    travel 2.seconds
    activation = nil
    assert_difference "AiDialogueIntakeActivationEvent.count", 1 do
      assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
        "AiDialogueSimulation.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
        activation = set_intake_activation(grant)
        persisted = AiDialogueIntakeActivationEvent.find(activation)
        assert persisted.readonly?
        assert persisted.enabled?
        assert_equal grant, persisted.consent_event_id
        observed = intake_activation
        assert_equal [:armed, activation, grant], [observed.status, observed.activation_event_id, observed.consent_event_id]
        refute observed.paid_authorized?
        refute observed.send_authorized?
        assert_product_observation_blocked :event_before_activation, observe_armed_event(before_activation, activation)
        assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { set_intake_activation(grant) }
        assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { set_intake_activation(grant, event: activation) }
      end
    end
    travel 2.seconds
    fresh = inbound
    result = observe_armed_event(fresh, activation)
    assert_equal :event_observed, result.status
    assert_equal activation, result.activation_event_id
    refute result.paid_authorized?
    refute result.send_authorized?
    assert_equal :product_runtime_unavailable, check(fresh).reason
    assert_product_observation_blocked :stale_activation, observe_armed_event(fresh, activation + 1)
    pause = set_intake_activation(grant, event: activation, enabled: false)
    assert_equal [:paused, pause], [intake_activation.status, intake_activation.activation_event_id]
    assert_product_observation_blocked :owner_paused, observe_armed_event(fresh, activation)
    travel 2.seconds
    while_paused = inbound
    travel 2.seconds
    resume = set_intake_activation(grant, event: pause)
    assert_product_observation_blocked :event_before_activation, observe_armed_event(while_paused, resume)
    assert_product_observation_blocked :stale_activation, observe_armed_event(fresh, activation)
    travel 2.seconds
    assert_equal resume, observe_armed_event(inbound, resume).activation_event_id
  ensure
    travel_back
  end

  test "changed peer grant and shared goal invalidate activation without automatic rearming" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify the staging HTTP 422 validation rule before any commercial or production commitment.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    message = inbound
    assert_equal :event_observed, observe_armed_event(message, activation).status
    withdrawn = product_grant(expected_event_id: grant, granted: false)
    assert_equal :stale, intake_activation.status
    assert_product_observation_blocked :automation_consent_required, observe_armed_event(message, activation)
    regrant = product_grant(expected_event_id: withdrawn)
    assert_equal :activation_consent_changed, intake_activation.reason
    assert_no_difference "AiDialogueIntakeActivationEvent.count" do
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { set_intake_activation(grant, event: activation) }
    end
    resumed = set_intake_activation(regrant, event: activation)
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 2,
      content: "Verify the corrected zero-quantity staging request; no quote, deadline or production fix is approved.")
    assert_equal :stale, intake_activation.status
    assert_equal :policy_dependencies_changed, intake_activation.reason
    # Pausing is still available to the owner after dependencies fail.
    pause = set_intake_activation(regrant, event: resumed, enabled: false)
    assert_equal :paused, intake_activation.status
    assert_equal pause, intake_activation.activation_event_id
    assert_no_difference "AiDialogueIntakeActivationEvent.count" do
      assert_raises(AiWorkspace::Errors::ConsentRequired) { set_intake_activation(regrant, event: pause) }
    end
    assert_equal :unavailable, @store.read_product_setup(actor: @owner, room: @room)[:runtime_status]
  ensure
    travel_back
  end

  # Isolate the journal's direct service contract from the automatic
  # source hook; separate producer tests exercise the ordinary save path.
  def inbound_without_product_producer
    AiWorkspace::DialogueTransactionalEventProducer.stub(:product_preview?, false) { inbound }
  end

  def product_intake_attributes(message, activation, grant)
    {actor: @owner, room: @room, source_message_id: message.id, expected_revision: 1,
      expected_activation_event_id: activation, expected_consent_event_id: grant,
      expected_source_version: message.reload.updated_at.utc.iso8601(6)}
  end

  test "product intake writes one existing journal atomically and offline readers and poller cannot consume it" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Confirm staging POST /orders returns HTTP 422 for zero quantity; no price, deadline or production fix is approved.")
    publish_shared_product!
    grant = product_grant
    travel 2.seconds
    activation = set_intake_activation(grant)
    travel 2.seconds
    message = inbound_without_product_producer
    args = product_intake_attributes(message, activation, grant)
    journal = AiWorkspace::DialogueSimulationJournal.new
    assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count"] do
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        journal.accept_product_inbound!(**args.merge(expected_activation_event_id: activation + 1))
      end
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        journal.accept_product_inbound!(**args.merge(expected_consent_event_id: grant + 1))
      end
      Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
        assert_raises(AiWorkspace::Errors::Unauthorized) { journal.accept_product_inbound!(**args) }
      end
    end
    result = nil
    assert_difference({"AiDialogueSimulation.count" => 1, "AiDialogueSimulationEvent.count" => 2}) do
      assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count",
        "AiDialogueOwnerReceipt.count", "AiDialogueConsentEvent.count", "AiDialogueIntakeActivationEvent.count"] do
        result = journal.accept_product_inbound!(**args)
        assert_equal :accepted, result.status
        assert_equal :queue_planned, result.simulation.state
        assert_equal 2, result.simulation.sequence
        assert_equal activation, result.activation_event_id
        refute result.paid_authorized?
        refute result.send_authorized?
        row = AiDialogueSimulation.find(result.simulation.id)
        assert_equal [activation, grant, args[:expected_source_version]],
          [row.activation_event_id, row.consent_event_id, row.source_version]
        assert_equal %w[eligibility_passed plan_queue], row.ai_dialogue_simulation_events.order(:sequence).pluck(:event)
        # Fresh service instance proves duplicate delivery uses persisted state.
        duplicate = AiWorkspace::DialogueSimulationJournal.new.accept_product_inbound!(**args)
        assert_equal :duplicate, duplicate.status
        assert_equal result.simulation, duplicate.simulation
        assert_raises(AiWorkspace::Errors::Unauthorized) do
          journal.read(actor: @owner, room: @room, id: row.id)
        end
        assert_raises(AiWorkspace::Errors::Unauthorized) do
          journal.advance!(actor: @owner, room: @room, id: row.id, expected_revision: 1,
            expected_sequence: 2, event: :pause, reason: "human_takeover")
        end
        assert_nil AiWorkspace::DialogueOfflinePoller.new.tick!(actor: @owner, room: @room, confirmed: true)
        assert_equal :product_runtime_unavailable, check(message).reason
      end
    end
    pause = set_intake_activation(grant, event: activation, enabled: false)
    assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count"] do
      assert_raises(AiWorkspace::Errors::InvalidSelection) { journal.accept_product_inbound!(**args) }
      travel 2.seconds
      resumed = set_intake_activation(grant, event: pause)
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        journal.accept_product_inbound!(**args.merge(expected_activation_event_id: resumed))
      end
    end
  ensure
    travel_back
  end

  test "product intake rejects edited source and rolls back both journal transitions on write failure" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Collect a redacted reproduction of staging order validation before discussing implementation or cost.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    message = inbound_without_product_producer
    stale_args = product_intake_attributes(message, activation, grant)
    travel 2.seconds
    message.update!(body: "Correction: HTTP 422 occurs for zero quantity only in staging. No production change or quote is approved.")
    args = product_intake_attributes(message, activation, grant)
    journal = AiWorkspace::DialogueSimulationJournal.new
    assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count",
      "AiUsageReservation.count", "Message.count", "Notification.count"] do
      assert_raises(AiWorkspace::Errors::InvalidSelection) { journal.accept_product_inbound!(**stale_args) }
      original = journal.method(:append!)
      inject = lambda do |run, machine, event, **options|
        raise ActiveRecord::RecordInvalid.new(run) if event == :plan_queue
        original.call(run, machine, event, **options)
      end
      journal.stub(:append!, inject) do
        assert_raises(ActiveRecord::RecordInvalid) { journal.accept_product_inbound!(**args) }
      end
    end
    accepted = journal.accept_product_inbound!(**args)
    assert_equal :accepted, accepted.status
    assert_equal :queue_planned, accepted.simulation.state
    assert_equal 2, AiDialogueSimulation.find(accepted.simulation.id).ai_dialogue_simulation_events.count
  ensure
    travel_back
  end


  test "product source producer captures only new armed human inbound and pauses on owner takeover" do
    assert AiWorkspace::DialogueTransactionalEventProducer.product_schema_ready?,
      "fully migrated database must enable the preview schema guard"
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Collect redacted staging order validation evidence; no price, deadline or production fix is approved.")
    publish_shared_product!
    grant = product_grant
    before_activation = inbound
    travel 2.seconds
    activation = set_intake_activation(grant)
    travel 2.seconds
    assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count", "AiUsageReservation.count"] do
      @room.messages.create!(user: @peer, body: "AI-assisted summary: the staging validation is not a commercial approval.",
        ai_assisted: true, origin: "ai_generated")
      Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { inbound }
    end
    message = nil
    assert_difference({"AiDialogueSimulation.count" => 1, "AiDialogueSimulationEvent.count" => 2, "Message.count" => 1}) do
      assert_no_difference ["AiUsageReservation.count", "AiDialogueOwnerReceipt.count", "AiDialogueIntakeActivationEvent.count"] do
        message = inbound
      end
    end
    run = AiDialogueSimulation.find_by!(source_message_id: message.id)
    assert_equal [activation, grant, message.reload.updated_at.utc.iso8601(6)],
      [run.activation_event_id, run.consent_event_id, run.source_version]
    assert_equal %w[eligible queue_planned], run.ai_dialogue_simulation_events.order(:sequence).pluck(:state)
    refute AiDialogueSimulation.exists?(source_message_id: before_activation.id)
    assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count"] do
      assert_equal :duplicate, AiWorkspace::DialogueSimulationJournal.new.accept_product_inbound!(
        **product_intake_attributes(message, activation, grant)).status
      travel 2.seconds
      message.update!(body: "Correction: zero quantity alone reproduces HTTP 422 in staging; no estimate approved.")
    end
    travel 2.seconds
    assert_difference "AiDialogueIntakeActivationEvent.count", 1 do
      assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count", "AiUsageReservation.count"] do
        # A stale synthetic scope referring to a product revision is not
        # authorization, and must not block a genuine manual takeover.
        with_offline_scope(grant: grant) do
          @room.messages.create!(user: @owner, body: "I will review the redacted staging reproduction manually; no deployment or quote is approved.")
        end
        assert_equal :paused, intake_activation.status
        travel 2.seconds
        inbound
        @room.messages.create!(user: @owner, body: "Please retain the staging-only reproduction for the manual review.")
      end
    end
    pause = intake_activation.activation_event_id
    travel 2.seconds
    resumed = set_intake_activation(grant, event: pause)
    travel 2.seconds
    assert_difference "AiDialogueSimulation.count", 1 do
      fresh = inbound
      assert_equal resumed, AiDialogueSimulation.find_by!(source_message_id: fresh.id).activation_event_id
    end
    product_grant(expected_event_id: grant, granted: false)
    assert_equal :stale, intake_activation.status
    assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count", "AiUsageReservation.count"] do
      travel 2.seconds
      inbound
      @room.messages.create!(user: @owner, body: "I will continue manually after consent withdrawal; no production action or estimate is approved.")
      assert_equal :paused, intake_activation.status
    end
    assert_nil AiWorkspace::DialogueOfflinePoller.new.tick!(actor: @owner, room: @room, confirmed: true)
  ensure
    travel_back
  end

  test "product producer rolls back source journal and takeover together including outer rescue" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Validate the zero-quantity staging request before any production or price decision.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    rolled_back_id = nil
    ActiveRecord::Base.uncached do
      assert_no_difference ["Message.count", "AiDialogueSimulation.count", "AiDialogueSimulationEvent.count",
        "Notification.count", "AiDialogueIntakeActivationEvent.count", "AiUsageReservation.count"] do
        ActiveRecord::Base.transaction(requires_new: true) do
          rolled_back = inbound
          rolled_back_id = rolled_back.id
          assert_equal activation, AiDialogueSimulation.find_by!(source_message_id: rolled_back_id).activation_event_id
          @room.messages.create!(user: @owner, body: "I will handle this staging reproduction manually; do not approve a quote.")
          assert_equal :paused, intake_activation.status
          raise ActiveRecord::Rollback
        end
        refute Message.exists?(rolled_back_id)
        refute AiDialogueSimulation.exists?(source_message_id: rolled_back_id)
        refute Notification.exists?(message_id: rolled_back_id)
        assert_equal [:armed, activation], [intake_activation.status, intake_activation.activation_event_id]
        ActiveRecord::Base.transaction(requires_new: true) do
          original = AiDialogueSimulationEvent.method(:create!)
          inject = lambda do |**attributes|
            raise ActiveRecord::StatementInvalid, "synthetic product outbox write failure" if attributes[:event] == "plan_queue"
            original.call(**attributes)
          end
          AiDialogueSimulationEvent.stub(:create!, inject) do
            assert_raises(ActiveRecord::StatementInvalid) { inbound }
          end
          assert_equal 0, AiDialogueSimulation.count
          assert_equal 0, AiDialogueSimulationEvent.count
        end
      end
    end
    message = @room.messages.build(user: @peer,
      body: "The zero-quantity staging POST /orders still returns HTTP 422; no deployment or estimate is approved.")
    assert message.save
    assert_equal activation, AiDialogueSimulation.find_by!(source_message_id: message.id).activation_event_id
  ensure
    travel_back
  end

  test "product worker selects committed planning entries in FIFO order and restarts without execution authority" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Collect redacted staging validation evidence; no production fix, price or deadline is approved.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    second = @room.messages.create!(user: @peer,
      body: "The zero-quantity staging request returns HTTP 422 again; no implementation is approved.")
    runs = [first, second].map { |source| AiDialogueSimulation.find_by!(source_message_id: source.id) }
    args = {actor: @owner, room: @room}
    worker = AiWorkspace::DialogueProductWorker.new
    assert_empty worker.run_batch!(**args)
    travel 3.seconds
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count", "AiDialogueSimulation.count",
      "AiDialogueIntakeActivationEvent.count"] do
      assert_raises(AiWorkspace::Errors::InvalidSelection) { worker.run_batch!(**args, limit: 17) }
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { worker.run_batch!(**args) }
      end
      assert_empty worker.run_batch!(actor: @peer, room: @room)
      assert_nil AiWorkspace::DialogueOfflinePoller.new.tick!(**args, confirmed: true)
      result = worker.run_batch!(**args, limit: 1).sole
      assert_equal [runs.first.id, :context_planned, 3], [result.id, result.state, result.sequence]
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        AiWorkspace::DialogueSimulationJournal.new.read(**args, id: result.id)
      end
      result = AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
      assert_equal [[runs.first.id, :policy_checked], [runs.last.id, :context_planned],
        [runs.last.id, :policy_checked]], result.map { |step| [step.id, step.state] }
      assert_empty AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    end
    runs.each do |run|
      assert_equal activation, run.activation_event_id
      assert_equal %w[eligible queue_planned context_planned policy_checked],
        run.ai_dialogue_simulation_events.order(:sequence).pluck(:state)
    end
  ensure
    travel_back
  end

  test "product worker rechecks source and activation and rolls back failed planning append" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Verify the redacted zero-quantity staging order request before any implementation or price decision.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    edited = inbound
    pending = @room.messages.create!(user: @peer,
      body: "Please review the redacted staging request; no deployment or estimate is approved.")
    edit_run = AiDialogueSimulation.find_by!(source_message_id: edited.id)
    pending_run = AiDialogueSimulation.find_by!(source_message_id: pending.id)
    travel 3.seconds
    edited.update!(body: "Correction: the earlier reproduction is withdrawn; investigate before estimating.")
    args = {actor: @owner, room: @room}
    worker = AiWorkspace::DialogueProductWorker.new
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      stopped = worker.run_batch!(**args, limit: 1).sole
      assert_equal [edit_run.id, :failed, "permission_changed"], [stopped.id, stopped.state, stopped.stop_reason]
      assert_no_difference "AiDialogueSimulationEvent.count" do
        ActiveRecord::Base.transaction(requires_new: true) do
          step = worker.run_batch!(**args, limit: 1).sole
          assert_equal [pending_run.id, :context_planned], [step.id, step.state]
          raise ActiveRecord::Rollback
        end
      end
      assert_equal %w[eligible queue_planned], pending_run.ai_dialogue_simulation_events.order(:sequence).pluck(:state)
      step = worker.run_batch!(**args, limit: 1).sole
      assert_equal :context_planned, step.state
      set_intake_activation(grant, event: activation, enabled: false)
      stopped = worker.run_batch!(**args).sole
      assert_equal [pending_run.id, :failed, "permission_changed"], [stopped.id, stopped.state, stopped.stop_reason]
      assert_empty worker.run_batch!(**args)
    end
  ensure
    travel_back
  end

  test "product test dispatch intent quarantines exact hold once and survives restart without paid authority" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Review the redacted staging order validation before any approved estimate or deployment.")
    publish_shared_product!
    set_intake_activation(product_grant)
    travel 2.seconds
    inbound
    args = {actor: @owner, room: @room}
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    original = AiWorkspace::DialogueProductAttemptReadiness.new.observe_next!(**args)
    ledger = AiWorkspace::PostgresUsageLedger.new
    receipt = ledger.reserve_product_test_attempt!(**args, observation: original, confirmed: true)
    observer = AiWorkspace::DialogueProductClaimObservation.new
    observed = observer.observe_next!(**args)
    assert_equal :claim_observed, observed.status
    row = AiUsageReservation.find(receipt.fetch(:reservation_id))
    record = -> { ledger.record_product_test_dispatch_intent!(**args, observation: observed, confirmed: true) }

    assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count", "Message.count",
      "Notification.count", "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        ledger.record_product_test_dispatch_intent!(**args, observation: observed, confirmed: false)
      end
      Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
        assert_raises(AiWorkspace::Errors::Unauthorized) { record.call }
      end
      ActiveRecord::Base.transaction(requires_new: true) do
        assert_equal :product_test_intent_recorded, record.call.fetch(:status)
        assert_equal "uncertain", row.reload.state
        raise ActiveRecord::Rollback
      end
      assert_equal "reserved", row.reload.state
      assert_nil row.product_test_dispatch_intent_at
      assert_equal observed, observer.observe_next!(**args)
      result = record.call
      assert_equal :product_test_intent_recorded, result.fetch(:status)
      refute result.fetch(:provider_called)
      refute result.fetch(:paid_authorized)
      refute result.fetch(:send_authorized)
      assert result.frozen?
      row.reload
      assert_equal "uncertain", row.state
      assert_equal row.uncertain_at, row.product_test_dispatch_intent_at
      assert row.product_test_dispatch_intent_at.present?
      assert_equal row.reserved_ticks, row.allocated_ticks
      assert_nil row.actual_ticks
      assert_equal original.evidence_fingerprint, row.product_evidence_fingerprint
      assert_equal :blocked, AiWorkspace::DialogueProductClaimObservation.new.observe_next!(**args).status
      assert_equal :blocked, AiWorkspace::DialogueProductAttemptReadiness.new.observe_next!(**args).status
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        AiWorkspace::PostgresUsageLedger.new.record_product_test_dispatch_intent!(
          **args, observation: observed, confirmed: true)
      end
      forged = AiWorkspace::PostgresUsageLedger::Reservation.new(id: row.id,
        request_key_hash: row.request_key_hash, reserved_ticks: row.reserved_ticks, state: row.state)
      assert_raises(AiWorkspace::Errors::BudgetExceeded) { ledger.settle!(reservation: forged, cost_ticks: 0) }
      assert_equal "uncertain", row.reload.state
      assert_nil row.actual_ticks
    end
  ensure
    travel_back
  end

  test "post intent observation rederives exact current test hold without reopening claim or result authority" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Verify redacted staging order validation before proposing a fix; no price or deployment approved.")
    publish_shared_product!
    set_intake_activation(product_grant)
    travel 2.seconds
    inbound
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    ledger = AiWorkspace::PostgresUsageLedger.new
    observer = AiWorkspace::DialogueProductClaimObservation.new
    initial = AiWorkspace::DialogueProductAttemptReadiness.new.observe_next!(**args)
    receipt = ledger.reserve_product_test_attempt!(**args, observation: initial, confirmed: true)
    claimed = observer.observe_next!(**args)
    assert_equal :claim_observed, claimed.status
    assert_equal :blocked, observer.observe_next_intent!(**args).status
    hold = AiUsageReservation.find(receipt.fetch(:reservation_id))
    ledger.record_product_test_dispatch_intent!(**args, observation: claimed, confirmed: true)
    original = hold.reload.attributes
    assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count",
      "Message.count", "Notification.count", "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      observed = AiWorkspace::DialogueProductClaimObservation.new.observe_next_intent!(**args)
      assert_equal [:test_intent_observed, :synthetic_intent_only], [observed.status, observed.reason]
      assert_equal [claimed.run_id, claimed.sequence, claimed.reservation_id, claimed.evidence_fingerprint],
        [observed.run_id, observed.sequence, observed.reservation_id, observed.evidence_fingerprint]
      assert_equal claimed.attempt_fingerprint, observed.attempt_fingerprint
      assert observed.frozen?
      refute observed.paid_authorized?
      refute observed.send_authorized?
      refute observed.retry_authorized?
      refute observed.settlement_authorized?
      refute observed.result_access_authorized?
      assert_equal :blocked, observer.observe_next!(**args).status
      assert_equal :blocked, AiWorkspace::DialogueProductAttemptReadiness.new.observe_next!(**args).status
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        ledger.record_product_test_dispatch_intent!(**args, observation: observed, confirmed: true)
      end
      Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
        assert_equal :blocked, observer.observe_next_intent!(**args).status
      end
      assert_equal original, hold.reload.attributes
    end
  ensure
    travel_back
  end

  test "post intent observation blocks edited evidence human takeover and pause without refund" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify the staging HTTP 422 evidence; no production change or estimate approved.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    source = inbound
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    ledger = AiWorkspace::PostgresUsageLedger.new
    original = AiWorkspace::DialogueProductAttemptReadiness.new.observe_next!(**args)
    receipt = ledger.reserve_product_test_attempt!(**args, observation: original, confirmed: true)
    observer = AiWorkspace::DialogueProductClaimObservation.new
    ledger.record_product_test_dispatch_intent!(**args, observation: observer.observe_next!(**args), confirmed: true)
    hold = AiUsageReservation.find(receipt.fetch(:reservation_id))
    original_attributes = hold.attributes
    assert_equal :test_intent_observed, observer.observe_next_intent!(**args).status

    old_body = source.body
    source.update_columns(body: "Correction: the staging error is not yet reproduced and no price is approved.")
    assert_equal :blocked, observer.observe_next_intent!(**args).status
    source.update_columns(body: old_body)
    assert_equal :test_intent_observed, observer.observe_next_intent!(**args).status
    ActiveRecord::Base.transaction(requires_new: true) do
      @room.messages.create!(user: @owner,
        body: "I will take over the staging investigation personally; please do not promise a fix or deadline.")
      assert_equal :blocked, observer.observe_next_intent!(**args).status
      raise ActiveRecord::Rollback
    end
    assert_equal :test_intent_observed, observer.observe_next_intent!(**args).status
    set_intake_activation(grant, event: activation, enabled: false)
    assert_equal :blocked, observer.observe_next_intent!(**args).status
    assert_equal original_attributes, hold.reload.attributes
    assert_equal "uncertain", hold.state
    assert_nil hold.actual_ticks
    assert_equal hold.reserved_ticks, hold.allocated_ticks
  ensure
    travel_back
  end

  test "product test dispatch intent rejects stale evidence and pause before changing accounting state" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Confirm redacted staging HTTP 422 reproduction before any price or production change.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    source = inbound
    args = {actor: @owner, room: @room}
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    original = AiWorkspace::DialogueProductAttemptReadiness.new.observe_next!(**args)
    ledger = AiWorkspace::PostgresUsageLedger.new
    receipt = ledger.reserve_product_test_attempt!(**args, observation: original, confirmed: true)
    observed = AiWorkspace::DialogueProductClaimObservation.new.observe_next!(**args)
    assert_equal :claim_observed, observed.status
    row = AiUsageReservation.find(receipt.fetch(:reservation_id))
    assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count", "Message.count", "Notification.count"] do
      source.update_columns(body: "Correction: further staging validation is required; no commercial commitment is approved.")
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        ledger.record_product_test_dispatch_intent!(**args, observation: observed, confirmed: true)
      end
      set_intake_activation(grant, event: activation, enabled: false)
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        ledger.record_product_test_dispatch_intent!(**args, observation: observed, confirmed: true)
      end
      assert_equal "reserved", row.reload.state
      assert_nil row.product_test_dispatch_intent_at
      assert_nil row.uncertain_at
      assert_equal row.reserved_ticks, row.allocated_ticks
    end
  ensure
    travel_back
  end

  test "product post claim observation accounts exact hold once and never enables dispatch or normal intake" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Review redacted staging order validation before an estimate; no deployment is approved.")
    publish_shared_product!
    set_intake_activation(product_grant)
    travel 2.seconds
    inbound
    args = {actor: @owner, room: @room}
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    readiness = AiWorkspace::DialogueProductAttemptReadiness.new
    observer = AiWorkspace::DialogueProductClaimObservation.new
    original = readiness.observe_next!(**args)
    assert_equal :blocked, observer.observe_next!(**args).status
    ledger = AiWorkspace::PostgresUsageLedger.new
    receipt = ledger.reserve_product_test_attempt!(**args, observation: original, confirmed: true)
    row = AiUsageReservation.find(receipt.fetch(:reservation_id))
    assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count", "Message.count",
      "Notification.count", "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      observed = observer.observe_next!(**args)
      assert_equal :claim_observed, observed.status
      assert_equal :dispatch_unproven, observed.reason
      assert_equal [original.run_id, original.revision, original.sequence, row.id],
        [observed.run_id, observed.revision, observed.sequence, observed.reservation_id]
      assert_equal original.evidence_fingerprint, observed.evidence_fingerprint
      assert_equal original.attempt_fingerprint, observed.attempt_fingerprint
      refute observed.paid_authorized?
      refute observed.send_authorized?
      assert_equal observed, observer.observe_next!(**args)
      assert_equal :blocked, readiness.observe_next!(**args).status
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(**args)
      end
      assert_equal :blocked, observer.observe_next!(actor: @peer, room: @room).status
      Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
        assert_equal :runtime_unavailable, observer.observe_next!(**args).reason
      end
      assert_equal "reserved", row.reload.state
      assert_nil row.actual_ticks
    end
    other = ledger.reserve!(**args, request_id: SecureRandom.uuid, purpose: "beautify")
    assert_equal :blocked, observer.observe_next!(**args).status
    ledger.mark_uncertain!(reservation: other)
    assert_equal :blocked, observer.observe_next!(**args).status
    ledger.settle!(reservation: other, cost_ticks: 0)
    assert_equal :claim_observed, observer.observe_next!(**args).status
  ensure
    travel_back
  end

  test "product post claim observation rejects changed evidence and withdrawn authority without refund" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Verify the staging zero-quantity reproduction; no quote or production fix is approved.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    source = inbound
    args = {actor: @owner, room: @room}
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    original = AiWorkspace::DialogueProductAttemptReadiness.new.observe_next!(**args)
    receipt = AiWorkspace::PostgresUsageLedger.new.reserve_product_test_attempt!(
      **args, observation: original, confirmed: true)
    observer = AiWorkspace::DialogueProductClaimObservation.new
    row = AiUsageReservation.find(receipt.fetch(:reservation_id))
    assert_equal :claim_observed, observer.observe_next!(**args).status
    assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count", "Message.count", "Notification.count"] do
      source.update_columns(body: "Correction: more redacted staging evidence is needed; no implementation is approved.")
      blocked = observer.observe_next!(**args)
      assert_equal :blocked, blocked.status
      assert_nil blocked.reservation_id
      set_intake_activation(grant, event: activation, enabled: false)
      assert_equal :blocked, observer.observe_next!(**args).status
      assert_equal "reserved", row.reload.state
      assert_equal original.evidence_fingerprint, row.product_evidence_fingerprint
      assert_equal AiWorkspace::PostgresUsageLedger::REQUEST_TICKS, row.allocated_ticks
      assert_nil row.actual_ticks
    end
  ensure
    travel_back
  end

  test "product test claim binds one exact evidence and attempt to shared ledger without generic settlement authority" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Review the redacted zero-quantity staging request before any estimate or deployment.")
    publish_shared_product!
    set_intake_activation(product_grant)
    travel 2.seconds
    first = inbound
    args = {actor: @owner, room: @room}
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    observation = AiWorkspace::DialogueProductAttemptReadiness.new.observe_next!(**args)
    assert_equal :candidate_observed, observation.status
    ledger = AiWorkspace::PostgresUsageLedger.new
    claim = -> { ledger.reserve_product_test_attempt!(**args, observation: observation, confirmed: true) }

    assert_no_difference ["AiDialogueSimulationEvent.count", "Message.count", "Notification.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      assert_no_difference "AiUsageReservation.count" do
        assert_raises(AiWorkspace::Errors::Unauthorized) do
          ledger.reserve_product_test_attempt!(**args, observation: observation, confirmed: false)
        end
        Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
          assert_raises(AiWorkspace::Errors::Unauthorized) { claim.call }
        end
        ActiveRecord::Base.transaction(requires_new: true) do
          assert_equal :product_test_reserved, claim.call.fetch(:status)
          raise ActiveRecord::Rollback
        end
      end
      receipt = nil
      assert_difference "AiUsageReservation.count", 1 do
        receipt = claim.call
      end
      assert_equal :product_test_reserved, receipt.fetch(:status)
      refute receipt.fetch(:paid_authorized)
      refute receipt.fetch(:send_authorized)
      assert receipt.frozen?
      row = AiUsageReservation.find(receipt.fetch(:reservation_id))
      assert_equal AiDialogueSimulation.find_by!(source_message_id: first.id).id, row.dialogue_simulation_id
      assert_equal observation.attempt_fingerprint, row.operation_fingerprint
      assert_equal observation.evidence_fingerprint, row.product_evidence_fingerprint
      assert_equal [@owner.id, @room.id, "reply_unattended", "reserved"],
        [row.user_id, row.room_id, row.purpose, row.state]
      assert_equal AiWorkspace::PostgresUsageLedger::REQUEST_TICKS, row.allocated_ticks
      assert_nil row.actual_ticks
      forged = AiWorkspace::PostgresUsageLedger::Reservation.new(id: row.id,
        request_key_hash: row.request_key_hash, reserved_ticks: row.reserved_ticks, state: row.state)
      assert_no_difference "AiUsageReservation.count" do
        assert_raises(AiWorkspace::Errors::InvalidSelection) { claim.call }
        assert_raises(AiWorkspace::Errors::BudgetExceeded) { ledger.settle!(reservation: forged, cost_ticks: 0) }
        assert_raises(AiWorkspace::Errors::BudgetExceeded) { ledger.mark_uncertain!(reservation: forged) }
        assert_equal "reserved", row.reload.state
        assert_nil row.actual_ticks
      end
    end
  ensure
    travel_back
  end

  test "product test claim rejects changed evidence before creating any reservation" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Confirm the redacted staging order validation; no implementation or cost is approved.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    args = {actor: @owner, room: @room}
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    readiness = AiWorkspace::DialogueProductAttemptReadiness.new
    observation = readiness.observe_next!(**args)
    assert_equal :candidate_observed, observation.status
    ledger = AiWorkspace::PostgresUsageLedger.new
    assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count", "Message.count", "Notification.count"] do
      first.update_columns(body: "Correction: the staging reproduction remains unverified; no quote is approved.")
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        ledger.reserve_product_test_attempt!(**args, observation: observation, confirmed: true)
      end
      fresh = readiness.observe_next!(**args)
      assert_equal :candidate_observed, fresh.status
      set_intake_activation(grant, event: activation, enabled: false)
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        ledger.reserve_product_test_attempt!(**args, observation: fresh, confirmed: true)
      end
    end
  ensure
    travel_back
  end

  test "product attempt observation binds exact checked evidence and stable attempt identity without reserving or sending" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Review redacted staging order validation before proposing implementation; no price or deployment is approved.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    args = {actor: @owner, room: @room}
    readiness = AiWorkspace::DialogueProductAttemptReadiness.new
    assert_equal :no_checked_candidate, readiness.observe_next!(**args).reason
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    run = AiDialogueSimulation.find_by!(source_message_id: first.id)
    assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count", "Message.count",
      "Notification.count", "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      observed = readiness.observe_next!(**args)
      assert_equal :candidate_observed, observed.status
      assert_equal [run.id, 1, 4], [observed.run_id, observed.revision, observed.sequence]
      assert_equal :atomic_claim_required, observed.reason
      assert_equal "reply_unattended", observed.purpose
      assert_equal AiWorkspace::PostgresUsageLedger::REQUEST_TICKS, observed.reservation_ticks
      assert_match(/\A[0-9a-f]{64}\z/, observed.attempt_fingerprint)
      refute_equal observed.attempt_fingerprint, observed.evidence_fingerprint
      assert observed.frozen?
      refute observed.paid_authorized?
      refute observed.send_authorized?
      assert_equal observed, readiness.revalidate_next!(**args, observation: observed)
      denied = readiness.observe_next!(actor: @owner, room: rooms(:one))
      assert_equal :blocked, denied.status
      assert_nil denied.run_id
      Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
        assert_equal :runtime_unavailable, readiness.observe_next!(**args).reason
      end
      first.update_columns(body: "Correction: staging validation requires further evidence; no estimate is approved.")
      fresh = readiness.observe_next!(**args)
      assert_equal :candidate_observed, fresh.status
      assert_equal observed.attempt_fingerprint, fresh.attempt_fingerprint
      refute_equal observed.evidence_fingerprint, fresh.evidence_fingerprint
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        readiness.revalidate_next!(**args, observation: observed)
      end
      set_intake_activation(grant, event: activation, enabled: false)
      blocked = readiness.observe_next!(**args)
      assert_equal :blocked, blocked.status
      assert_nil blocked.attempt_fingerprint
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        readiness.revalidate_next!(**args, observation: fresh)
      end
    end
  ensure
    travel_back
  end

  test "product attempt observation refuses unresolved result without new authority" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify the staging zero-quantity request before any quote or deployment.")
    publish_shared_product!
    set_intake_activation(product_grant)
    travel 2.seconds
    inbound
    args = {actor: @owner, room: @room}
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    readiness = AiWorkspace::DialogueProductAttemptReadiness.new
    observed = readiness.observe_next!(**args)
    assert_equal :candidate_observed, observed.status
    evidence = AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(**args)
    body = JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
      "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}])
    AiWorkspace::DialogueSimulationJournal.new.record_next_product_result!(
      **args, evidence: evidence, body: body, confirmed: true)
    assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count", "Message.count", "Notification.count"] do
      blocked = readiness.observe_next!(**args)
      assert_equal :awaiting_review, blocked.reason
      assert_nil blocked.attempt_fingerprint
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        readiness.revalidate_next!(**args, observation: observed)
      end
    end
  ensure
    travel_back
  end

  test "product attempt observation does not reattribute a previously reserved or uncertain attempt" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Verify staging order validation before any commercial commitment.")
    publish_shared_product!
    set_intake_activation(product_grant)
    travel 2.seconds
    inbound
    args = {actor: @owner, room: @room}
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    readiness = AiWorkspace::DialogueProductAttemptReadiness.new
    observed = readiness.observe_next!(**args)
    assert_equal :candidate_observed, observed.status
    ledger = AiWorkspace::PostgresUsageLedger.new
    hold = ledger.reserve!(**args, request_id: SecureRandom.uuid, purpose: "reply_unattended",
      operation_fingerprint: observed.attempt_fingerprint)
    ledger.mark_uncertain!(reservation: hold)
    assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count", "Message.count", "Notification.count"] do
      blocked = readiness.observe_next!(**args)
      assert_equal :blocked, blocked.status
      assert_nil blocked.attempt_fingerprint
      refute blocked.paid_authorized?
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        readiness.revalidate_next!(**args, observation: observed)
      end
      assert_equal "uncertain", AiUsageReservation.find(hold.id).state
    end
  ensure
    travel_back
  end

  test "product evidence selects checked journal source without claim or facts and revalidates exact content and activation" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Review the redacted staging order validation evidence before proposing any implementation; no quote is approved.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    second = @room.messages.create!(user: @peer,
      body: "The zero-quantity staging request needs review; no implementation or quote is approved.")
    run = AiDialogueSimulation.find_by!(source_message_id: first.id)
    observer = AiWorkspace::DialogueEvidenceObservation.new
    args = {actor: @owner, room: @room}
    assert_nil observer.observe_next_product!(**args)
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count",
      "AiEvidenceReviewEvent.count", "AiUsageReservation.count", "Message.count", "Notification.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      original = observer.observe_next_product!(**args)
      assert_equal [run.id, 1, 4, first.id], [original.run_id, original.policy_revision,
        original.sequence, original.source_message_id]
      assert_equal "not_reviewed", original.personal_stance
      assert original.frozen?
      assert_not_includes original.inspect, first.body
      refute original.fact_verified?
      refute original.paid_authorized?
      refute original.send_authorized?
      assert_equal original, observer.revalidate_next_product!(**args, snapshot: original)
      assert_nil observer.observe_next_product!(actor: @peer, room: @room)
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { observer.observe_next_product!(**args) }
      end
      # Timestamp-bypassing change is detectable against an earlier
      # observation. It cannot establish the original body before capture.
      first.update_columns(body: "Correction: further staging evidence is required; no estimate is approved.")
      fresh = observer.observe_next_product!(**args)
      refute_equal original.fingerprint, fresh.fingerprint
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        observer.revalidate_next_product!(**args, snapshot: original)
      end
      set_intake_activation(grant, event: activation, enabled: false)
      assert_raises(AiWorkspace::Errors::InvalidSelection) { observer.observe_next_product!(**args) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        observer.revalidate_next_product!(**args, snapshot: fresh)
      end
      assert AiDialogueSimulation.exists?(source_message_id: second.id)
    end
  ensure
    travel_back
  end

  test "product evidence refuses edited and deleted checked sources without skipping FIFO head" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Confirm the redacted staging validation before any estimate or deployment decision.")
    publish_shared_product!
    grant = product_grant
    set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    @room.messages.create!(user: @peer,
      body: "Please review the second redacted staging request before proposing a fix.")
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    observer = AiWorkspace::DialogueEvidenceObservation.new
    original = observer.observe_next_product!(**args)
    assert_equal first.id, original.source_message_id
    travel 1.second
    first.update!(body: "Correction: the first reproduction is not confirmed; no implementation is approved.")
    assert_no_difference ["AiDialogueSimulationEvent.count", "AiUsageReservation.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      assert_raises(AiWorkspace::Errors::InvalidSelection) { observer.observe_next_product!(**args) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        observer.revalidate_next_product!(**args, snapshot: original)
      end
      first.destroy!
      assert_raises(AiWorkspace::Errors::InvalidSelection) { observer.observe_next_product!(**args) }
    end
  ensure
    travel_back
  end

  test "product checked maintenance retires stale FIFO head exactly once and exposes the next current source" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Review redacted staging order validation before proposing implementation; no estimate is approved.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    second = @room.messages.create!(user: @peer,
      body: "Please verify the second redacted staging reproduction; no price or deployment is approved.")
    runs = [first, second].map { |source| AiDialogueSimulation.find_by!(source_message_id: source.id) }
    travel 3.seconds
    args = {actor: @owner, room: @room}
    worker = AiWorkspace::DialogueProductWorker.new
    worker.run_batch!(**args)
    observer = AiWorkspace::DialogueEvidenceObservation.new
    assert_equal first.id, observer.observe_next_product!(**args).source_message_id
    travel 1.second
    first.update!(body: "Correction: the first staging reproduction is withdrawn; no implementation is approved.")
    assert_raises(AiWorkspace::Errors::InvalidSelection) { observer.observe_next_product!(**args) }
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count", "AiDialogueSimulation.count"] do
      assert_no_difference "AiDialogueSimulationEvent.count" do
        ActiveRecord::Base.transaction(requires_new: true) do
          stop = worker.retire_stale_checked_batch!(**args, limit: 1).sole
          assert_equal [runs.first.id, :failed, 5, "permission_changed"],
            [stop.id, stop.state, stop.sequence, stop.stop_reason]
          raise ActiveRecord::Rollback
        end
      end
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        stop = worker.retire_stale_checked_batch!(**args).sole
        assert_equal [runs.first.id, :failed, 5, "permission_changed"],
          [stop.id, stop.state, stop.sequence, stop.stop_reason]
      end
      assert_empty worker.retire_stale_checked_batch!(**args)
      assert_equal second.id, observer.observe_next_product!(**args).source_message_id
      assert_equal activation, runs.last.activation_event_id
      assert_equal %w[eligible queue_planned context_planned policy_checked],
        runs.last.ai_dialogue_simulation_events.order(:sequence).pluck(:state)
    end
  ensure
    travel_back
  end

  test "product checked maintenance leaves temporary and unknown blockers pending and retires expired work" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Verify the redacted staging POST /orders before approving any quote or production change.")
    publish_shared_product!
    grant = product_grant
    set_intake_activation(grant)
    travel 2.seconds
    message = inbound
    run = AiDialogueSimulation.find_by!(source_message_id: message.id)
    travel 3.seconds
    args = {actor: @owner, room: @room}
    worker = AiWorkspace::DialogueProductWorker.new
    worker.run_batch!(**args)
    assert_no_difference ["AiDialogueSimulationEvent.count", "AiUsageReservation.count",
      "Message.count", "Notification.count", "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      assert_raises(AiWorkspace::Errors::InvalidSelection) { worker.retire_stale_checked_batch!(**args, limit: 0) }
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { worker.retire_stale_checked_batch!(**args) }
      end
      assert_empty worker.retire_stale_checked_batch!(actor: @peer, room: @room)
      assert_empty worker.retire_stale_checked_batch!(**args)
      store = AiWorkspace::DialoguePolicyStore.new
      %i[usage_unavailable configuration_unavailable cooldown_active outstanding_usage
        shared_budget_unavailable outside_working_hours unknown_future_blocker].each do |reason|
        observation = AiWorkspace::DialoguePolicyStore::ProductInboundObservation.new(status: :blocked, reason: reason)
        store.stub(:observe_armed_product_inbound, observation) do
          AiWorkspace::DialoguePolicyStore.stub(:new, store) do
            assert_empty worker.retire_stale_checked_batch!(**args)
          end
        end
      end
    end
    travel 301.seconds
    assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      stop = worker.retire_stale_checked_batch!(**args).sole
      assert_equal [run.id, :failed, 5, "limit_exhausted"], [stop.id, stop.state, stop.sequence, stop.stop_reason]
      assert_empty worker.retire_stale_checked_batch!(**args)
      assert_nil AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(**args)
    end
  ensure
    travel_back
  end

  test "product structured result uses current checked FIFO evidence and never promotes a model assertion" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Review the redacted staging order validation and clarify required constraints; no estimate or deployment is approved.")
    publish_shared_product!
    grant = product_grant
    set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    second = @room.messages.create!(user: @peer,
      body: "Please also review the zero-quantity staging request; no price or implementation is approved.")
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    observer = AiWorkspace::DialogueEvidenceObservation.new
    evidence = observer.observe_next_product!(**args)
    assert_equal first.id, evidence.source_message_id
    service = AiWorkspace::DialogueStructuredOutput.new
    fact = {"id" => "request_clarified", "state" => "source_reported",
      "value" => true, "source_ref" => "M#{first.id}"}
    payload = {"version" => 1, "proposed_action" => "ask", "risk_flags" => [], "facts" => [fact]}
    validate = ->(data) { service.validate_next_product!(**args, evidence: evidence, body: JSON.generate(data)) }
    assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count",
      "AiEvidenceReviewEvent.count", "AiUsageReservation.count", "Message.count", "Notification.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      result = validate.call(payload)
      assert_equal [:ask_planned, :missing_required_fact, "clarify", "request_clarified"],
        [result.status, result.reason, result.step_id, result.fact_id]
      assert_equal ["request_clarified"], result.unverified_fact_ids
      assert result.frozen?
      assert_equal result, AiWorkspace::DialogueStructuredOutput.new.validate_next_product!(
        **args, evidence: evidence, body: JSON.generate(payload))
      refute result.fact_verified?
      refute result.paid_authorized?
      refute result.send_authorized?
      assert_equal :handoff, validate.call(payload.merge("proposed_action" => "complete")).status
      assert_equal :handoff, validate.call(payload.merge("proposed_action" => "reply")).status
      assert_equal :payment_or_refund, validate.call(payload.merge(
        "risk_flags" => ["unapproved_commitment", "payment_or_refund"])).reason
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        validate.call(payload.merge("facts" => [fact.merge("source_ref" => "M#{second.id}")]))
      end
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        validate.call(payload.merge("facts" => [fact.merge("state" => "verified")]))
      end
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        validate.call(payload.merge("proposed_action" => "send"))
      end
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        validate.call(payload.merge("text" => "Approve the USD 1,200 estimate."))
      end
      duplicate = JSON.generate(payload).sub('{"version":1', '{"version":1,"version":1')
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        service.validate_next_product!(**args, evidence: evidence, body: duplicate)
      end
      assert_equal evidence, observer.observe_next_product!(**args)
    end
  ensure
    travel_back
  end

  test "product structured result rejects forged stale foreign and withdrawn evidence without writes" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify the redacted staging order issue before any price or production decision.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    message = inbound
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    observer = AiWorkspace::DialogueEvidenceObservation.new
    evidence = observer.observe_next_product!(**args)
    payload = JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
      "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}])
    service = AiWorkspace::DialogueStructuredOutput.new
    validate = ->(**changes) { service.validate_next_product!(**args.merge(
      evidence: evidence, body: payload).merge(changes)) }
    assert_no_difference ["AiDialogueSimulationEvent.count", "AiUsageReservation.count",
      "AiEvidenceReviewEvent.count", "Message.count", "Notification.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      assert_equal :ask_planned, validate.call.status
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        validate.call(evidence: evidence.to_h)
      end
      forged = evidence.dup
      forged.fingerprint = "0" * 64
      assert_raises(AiWorkspace::Errors::InvalidSelection) { validate.call(evidence: forged) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { validate.call(actor: @peer) }
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { validate.call }
      end
      # The existing offline validator must not accept product evidence.
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        service.validate!(**args, evidence: evidence, body: payload)
      end
      assert_raises(AiWorkspace::Errors::InvalidSelection) { validate.call(body: " " * 4097) }
      message.update_columns(body: "Correction: the staging reproduction is withdrawn; no estimate or implementation is approved.")
      assert_raises(AiWorkspace::Errors::InvalidSelection) { validate.call }
      fresh = observer.observe_next_product!(**args)
      assert_equal :ask_planned, validate.call(evidence: fresh).status
      set_intake_activation(grant, event: activation, enabled: false)
      assert_raises(AiWorkspace::Errors::InvalidSelection) { validate.call(evidence: fresh) }
    end
  ensure
    travel_back
  end

  test "product durable suggestion atomically binds exact evidence and blocks subsequent results until resolution" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify redacted staging order validation before any quote or production decision.")
    publish_shared_product!
    grant = product_grant
    set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    second = @room.messages.create!(user: @peer,
      body: "Please also review the zero-quantity staging request; no price or implementation is approved.")
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    observer = AiWorkspace::DialogueEvidenceObservation.new
    evidence = observer.observe_next_product!(**args)
    assert_equal first.id, evidence.source_message_id
    payload = JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
      "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}])
    record = ->(**changes) { AiWorkspace::DialogueSimulationJournal.new.record_next_product_result!(
      **args.merge(evidence: evidence, body: payload, confirmed: true).merge(changes)) }
    assert_no_difference ["AiDialogueSimulation.count", "AiEvidenceReviewEvent.count", "AiUsageReservation.count",
      "Message.count", "Notification.count", "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      assert_no_difference "AiDialogueSimulationEvent.count" do
        assert_raises(AiWorkspace::Errors::Unauthorized) { record.call(confirmed: false) }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { record.call(actor: @peer) }
        assert_raises(AiWorkspace::Errors::Unauthorized) do
          Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { record.call }
        end
        ActiveRecord::Base.transaction(requires_new: true) do
          result = record.call
          assert_equal [evidence.run_id, :awaiting_approval, 5], [result.id, result.state, result.sequence]
          raise ActiveRecord::Rollback
        end
      end
      assert_equal evidence, observer.observe_next_product!(**args)
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        result = record.call
        assert_equal [evidence.run_id, :awaiting_approval, 5], [result.id, result.state, result.sequence]
      end
      event = AiDialogueSimulationEvent.find_by!(ai_dialogue_simulation_id: evidence.run_id, sequence: 5)
      assert_equal ["plan_suggestion", "awaiting_approval", nil, evidence.fingerprint],
        [event.event, event.state, event.reason, event.product_evidence_fingerprint]
      assert event.readonly?
      assert_not_includes event.attributes.to_s, first.body
      assert_not_includes event.attributes.to_s, payload
      next_evidence = observer.observe_next_product!(**args)
      assert_equal second.id, next_evidence.source_message_id
      assert_no_difference "AiDialogueSimulationEvent.count" do
        assert_raises(AiWorkspace::Errors::InvalidSelection) { record.call }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { record.call(evidence: next_evidence) }
        assert_raises(AiWorkspace::Errors::Unauthorized) do
          AiWorkspace::DialogueSimulationJournal.new.read(**args, id: evidence.run_id)
        end
      end
    end
  ensure
    travel_back
  end

  test "product durable handoff rejects stale evidence and records only a conservative terminal result" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Review redacted staging validation; no estimate or implementation is approved.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    second = @room.messages.create!(user: @peer,
      body: "A second redacted staging request needs clarification; no deployment is authorized.")
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    observer = AiWorkspace::DialogueEvidenceObservation.new
    evidence = observer.observe_next_product!(**args)
    payload = JSON.generate("version" => 1, "proposed_action" => "complete", "risk_flags" => ["unapproved_commitment"],
      "facts" => [{"id" => "request_clarified", "state" => "source_reported", "value" => true, "source_ref" => "M#{first.id}"}])
    record = ->(snapshot) { AiWorkspace::DialogueSimulationJournal.new.record_next_product_result!(
      **args, evidence: snapshot, body: payload, confirmed: true) }
    first.update_columns(body: "Correction: staging reproduction is withdrawn; no quote is approved.")
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiEvidenceReviewEvent.count", "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      assert_no_difference "AiDialogueSimulationEvent.count" do
        assert_raises(AiWorkspace::Errors::InvalidSelection) { record.call(evidence) }
      end
      fresh = observer.observe_next_product!(**args)
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        result = record.call(fresh)
        assert_equal [fresh.run_id, :escalated, 5, "unapproved_commitment"],
          [result.id, result.state, result.sequence, result.stop_reason]
      end
      event = AiDialogueSimulationEvent.find_by!(ai_dialogue_simulation_id: fresh.run_id, sequence: 5)
      assert_equal ["escalate", "escalated", "unapproved_commitment", fresh.fingerprint],
        [event.event, event.state, event.reason, event.product_evidence_fingerprint]
      next_evidence = observer.observe_next_product!(**args)
      assert_equal second.id, next_evidence.source_message_id
      set_intake_activation(grant, event: activation, enabled: false)
      assert_no_difference "AiDialogueSimulationEvent.count" do
        assert_raises(AiWorkspace::Errors::InvalidSelection) { record.call(next_evidence) }
      end
      # The database itself rejects result bindings on unrelated sequences.
      assert_no_difference "AiDialogueSimulationEvent.count" do
        assert_raises(ActiveRecord::StatementInvalid) do
          ActiveRecord::Base.transaction(requires_new: true) do
            AiDialogueSimulationEvent.create!(ai_dialogue_simulation_id: fresh.run_id,
              sequence: 6, event: "escalate", state: "escalated", reason: "human_takeover",
              product_evidence_fingerprint: fresh.fingerprint)
          end
        end
      end
    end
  ensure
    travel_back
  end

  test "product stored suggestion read reconstructs the canonical question and denies stale or foreign access" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify redacted staging order validation before any price or deployment decision.")
    publish_shared_product!
    grant = product_grant
    set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    second = @room.messages.create!(user: @peer,
      body: "Please also investigate the zero-quantity staging request; no implementation is approved.")
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    evidence = AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(**args)
    payload = JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
      "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}])
    AiWorkspace::DialogueSimulationJournal.new.record_next_product_result!(
      **args, evidence: evidence, body: payload, confirmed: true)
    read = ->(**changes) { AiWorkspace::DialogueSimulationJournal.new.read_product_result!(
      **args.merge(id: evidence.run_id).merge(changes)) }
    assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count",
      "AiEvidenceReviewEvent.count", "AiUsageReservation.count", "Message.count", "Notification.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      result = read.call
      assert_equal [evidence.run_id, :awaiting_approval, 5, 1, first.id],
        [result.id, result.state, result.sequence, result.policy_revision, result.source_message_id]
      assert_equal ["clarify", "request_clarified", :missing_required_fact],
        [result.step_id, result.fact_id, result.reason]
      policy = AiDialogueSimulation.find(evidence.run_id).ai_dialogue_policy_revision.snapshot
      assert_equal policy.configuration.script.evaluate(facts: {}).question, result.question
      assert result.frozen?
      assert_equal result, read.call
      refute result.fact_verified?
      refute result.paid_authorized?
      refute result.send_authorized?
      assert_not_includes result.inspect, first.body
      assert_not_includes result.inspect, evidence.fingerprint
      assert_raises(AiWorkspace::Errors::Unauthorized) { read.call(actor: @peer) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        read.call(id: AiDialogueSimulation.find_by!(source_message_id: second.id).id)
      end
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { read.call }
      end
      first.update_columns(body: "Correction: the staging reproduction is withdrawn; no estimate or implementation is approved.")
      assert_raises(AiWorkspace::Errors::InvalidSelection) { read.call }
    end
  ensure
    travel_back
  end

  test "product stored handoff read rechecks exact activation and exposes no proposed question or fact" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Review the redacted staging order validation; no quote or production change is approved.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    message = inbound
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    evidence = AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(**args)
    payload = JSON.generate("version" => 1, "proposed_action" => "complete", "risk_flags" => ["unapproved_commitment"],
      "facts" => [{"id" => "request_clarified", "state" => "source_reported", "value" => true, "source_ref" => "M#{message.id}"}])
    AiWorkspace::DialogueSimulationJournal.new.record_next_product_result!(
      **args, evidence: evidence, body: payload, confirmed: true)
    read = -> { AiWorkspace::DialogueSimulationJournal.new.read_product_result!(**args, id: evidence.run_id) }
    assert_no_difference ["AiDialogueSimulationEvent.count", "AiEvidenceReviewEvent.count",
      "AiUsageReservation.count", "Message.count", "Notification.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
      result = read.call
      assert_equal [:escalated, 5, "unapproved_commitment"], [result.state, result.sequence, result.reason]
      assert_nil result.question
      assert_nil result.step_id
      assert_nil result.fact_id
      refute result.fact_verified?
      refute result.paid_authorized?
      refute result.send_authorized?
      set_intake_activation(grant, event: activation, enabled: false)
      assert_raises(AiWorkspace::Errors::InvalidSelection) { read.call }
    end
  ensure
    travel_back
  end

  test "product explicit discard is atomic exact and releases the next result without approval or send" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify redacted staging order validation before any quote or production decision.")
    publish_shared_product!
    grant = product_grant
    set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    second = @room.messages.create!(user: @peer,
      body: "Please clarify the zero-quantity staging request; no implementation or price is approved.")
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    observer = AiWorkspace::DialogueEvidenceObservation.new
    evidence = observer.observe_next_product!(**args)
    payload = JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
      "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}])
    record = ->(snapshot) { AiWorkspace::DialogueSimulationJournal.new.record_next_product_result!(
      **args, evidence: snapshot, body: payload, confirmed: true) }
    record.call(evidence)
    next_evidence = observer.observe_next_product!(**args)
    assert_equal second.id, next_evidence.source_message_id
    discard = ->(**changes) { AiWorkspace::DialogueSimulationJournal.new.discard_product_result!(
      **args.merge(id: evidence.run_id, expected_revision: 1, expected_sequence: 5, confirmed: true).merge(changes)) }
    assert_no_difference ["AiDialogueSimulation.count", "Message.count", "Notification.count", "AiUsageReservation.count",
      "AiEvidenceReviewEvent.count", "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count",
      "AiDialogueIntakeActivationEvent.count", "AiDialogueConsentEvent.count", "AiDialoguePolicyRevision.count"] do
      assert_no_difference "AiDialogueSimulationEvent.count" do
        assert_raises(AiWorkspace::Errors::Unauthorized) { discard.call(confirmed: false) }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { discard.call(actor: @peer) }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { discard.call(id: next_evidence.run_id) }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { discard.call(expected_revision: 2) }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { discard.call(expected_sequence: 4) }
        assert_raises(AiWorkspace::Errors::Unauthorized) do
          Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { discard.call }
        end
        ActiveRecord::Base.transaction(requires_new: true) do
          result = discard.call
          assert_equal [evidence.run_id, :escalated, 6, "human_takeover"],
            [result.id, result.state, result.sequence, result.stop_reason]
          raise ActiveRecord::Rollback
        end
        assert_raises(AiWorkspace::Errors::InvalidSelection) { record.call(next_evidence) }
      end
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        result = discard.call
        assert_equal [evidence.run_id, :escalated, 6, "human_takeover"],
          [result.id, result.state, result.sequence, result.stop_reason]
      end
      events = AiDialogueSimulation.find(evidence.run_id).ai_dialogue_simulation_events.order(:sequence)
      assert_equal evidence.fingerprint, events.find_by!(sequence: 5).product_evidence_fingerprint
      assert_nil events.find_by!(sequence: 6).product_evidence_fingerprint
      assert_no_difference "AiDialogueSimulationEvent.count" do
        assert_raises(AiWorkspace::Errors::InvalidSelection) { discard.call }
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          AiWorkspace::DialogueSimulationJournal.new.read_product_result!(**args, id: evidence.run_id)
        end
      end
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        assert_equal :awaiting_approval, record.call(observer.observe_next_product!(**args)).state
      end
      assert_raises(AiWorkspace::Errors::InvalidSelection) { discard.call }
      assert_equal :armed, intake_activation.status
    end
  ensure
    travel_back
  end

  test "product explicit discard can stop an old unreadable result without reviving obsolete authority" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Review the redacted staging order issue; no quote or deployment is approved.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    observer = AiWorkspace::DialogueEvidenceObservation.new
    evidence = observer.observe_next_product!(**args)
    payload = JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
      "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}])
    AiWorkspace::DialogueSimulationJournal.new.record_next_product_result!(
      **args, evidence: evidence, body: payload, confirmed: true)
    first.update_columns(body: "Correction: staging reproduction is withdrawn; no estimate or implementation is approved.")
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      AiWorkspace::DialogueSimulationJournal.new.read_product_result!(**args, id: evidence.run_id)
    end
    set_intake_activation(grant, event: activation, enabled: false)
    policy = publish_shared_product!(shared_product_selection.merge(expected_revision: 1))
    assert_equal 2, policy.revision
    fresh_grant = product_grant(expected_revision: 2)
    set_intake_activation(fresh_grant, expected_revision: 2)
    travel 2.seconds
    second = inbound
    travel 3.seconds
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    fresh = observer.observe_next_product!(**args)
    assert_equal [2, second.id], [fresh.policy_revision, fresh.source_message_id]
    record = -> { AiWorkspace::DialogueSimulationJournal.new.record_next_product_result!(
      **args, evidence: fresh, body: payload, confirmed: true) }
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count", "AiEvidenceReviewEvent.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count", "AiDialogueIntakeActivationEvent.count",
      "AiDialogueConsentEvent.count", "AiDialoguePolicyRevision.count"] do
      assert_no_difference "AiDialogueSimulationEvent.count" do
        assert_raises(AiWorkspace::Errors::InvalidSelection) { record.call }
      end
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        stopped = AiWorkspace::DialogueSimulationJournal.new.discard_product_result!(
          **args, id: evidence.run_id, expected_revision: 1, expected_sequence: 5, confirmed: true)
        assert_equal [1, :escalated, "human_takeover"], [stopped.policy_revision, stopped.state, stopped.stop_reason]
      end
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        assert_equal :awaiting_approval, record.call.state
      end
      assert_equal [:armed, 2], [intake_activation.status, intake_activation.revision]
    end
  ensure
    travel_back
  end

  test "pending product identity survives denied result reads and known stale retirement is atomic and bounded" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify redacted staging order validation before any quote or production decision.")
    publish_shared_product!
    grant = product_grant
    set_intake_activation(grant)
    travel 2.seconds
    first = inbound
    second = @room.messages.create!(user: @peer,
      body: "Please also clarify the zero-quantity staging request; no implementation or price is approved.")
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    observer = AiWorkspace::DialogueEvidenceObservation.new
    evidence = observer.observe_next_product!(**args)
    payload = JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
      "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}])
    discover = ->(**changes) { AiWorkspace::DialogueSimulationJournal.new.observe_pending_product_result!(**args.merge(changes)) }
    retire = ->(**changes) { AiWorkspace::DialogueSimulationJournal.new.retire_next_stale_product_result!(**args.merge(changes)) }
    record = ->(snapshot) { AiWorkspace::DialogueSimulationJournal.new.record_next_product_result!(
      **args, evidence: snapshot, body: payload, confirmed: true) }
    assert_nil discover.call
    assert_nil retire.call
    record.call(evidence)
    identity = discover.call
    assert_equal({id: evidence.run_id, policy_revision: 1, sequence: 5}, identity.to_h)
    assert identity.frozen?
    assert_nil discover.call(actor: @peer)
    assert_nil retire.call(actor: @peer)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count", "AiEvidenceReviewEvent.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count", "AiDialogueIntakeActivationEvent.count",
      "AiDialogueConsentEvent.count", "AiDialoguePolicyRevision.count", "AiDialogueSimulation.count"] do
      assert_no_difference "AiDialogueSimulationEvent.count" do
        assert_nil retire.call
        assert_raises(AiWorkspace::Errors::Unauthorized) do
          Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { discover.call }
        end
        assert_raises(AiWorkspace::Errors::Unauthorized) do
          Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { retire.call }
        end
        store = AiWorkspace::DialoguePolicyStore.new
        %i[usage_unavailable configuration_unavailable cooldown_active outstanding_usage
          outside_working_hours shared_budget_unavailable unknown_future_blocker].each do |reason|
          blocked = AiWorkspace::DialoguePolicyStore::ProductInboundObservation.new(status: :blocked, reason: reason)
          store.stub(:observe_armed_product_inbound, blocked) do
            AiWorkspace::DialoguePolicyStore.stub(:new, store) { assert_nil retire.call }
          end
        end
        # Same timestamp content mismatch denies the question, but is
        # deliberately not classified as known stale by this maintenance.
        first.update_columns(body: "Correction: staging reproduction is withdrawn; no quote or implementation is approved.")
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          AiWorkspace::DialogueSimulationJournal.new.read_product_result!(**args, id: identity.id)
        end
        assert_equal identity, discover.call
        assert_nil retire.call
      end
      travel 1.second
      first.update!(body: "Updated correction: the staging issue remains unverified; no deployment is approved.")
      assert_no_difference "AiDialogueSimulationEvent.count" do
        ActiveRecord::Base.transaction(requires_new: true) do
          stopped = retire.call
          assert_equal [identity.id, :failed, 6, "permission_changed"],
            [stopped.id, stopped.state, stopped.sequence, stopped.stop_reason]
          raise ActiveRecord::Rollback
        end
      end
      assert_equal identity, discover.call
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        stopped = retire.call
        assert_equal [identity.id, :failed, 6, "permission_changed"],
          [stopped.id, stopped.state, stopped.sequence, stopped.stop_reason]
      end
      assert_nil discover.call
      assert_nil retire.call
      next_evidence = observer.observe_next_product!(**args)
      assert_equal second.id, next_evidence.source_message_id
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        assert_equal :awaiting_approval, record.call(next_evidence).state
      end
      assert_equal next_evidence.run_id, discover.call.id
    end
  ensure
    travel_back
  end

  test "pending product maintenance retires expired proposal once without changing activation or reading content" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Review redacted staging order validation before any price or production decision.")
    publish_shared_product!
    grant = product_grant
    activation = set_intake_activation(grant)
    travel 2.seconds
    inbound
    travel 3.seconds
    args = {actor: @owner, room: @room}
    AiWorkspace::DialogueProductWorker.new.run_batch!(**args)
    evidence = AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(**args)
    payload = JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
      "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}])
    journal = AiWorkspace::DialogueSimulationJournal.new
    journal.record_next_product_result!(**args, evidence: evidence, body: payload, confirmed: true)
    travel 301.seconds
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count", "AiDialogueIntakeActivationEvent.count"] do
      assert_equal evidence.run_id, journal.observe_pending_product_result!(**args).id
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        stop = journal.retire_next_stale_product_result!(**args)
        assert_equal [evidence.run_id, :failed, 6, "limit_exhausted"],
          [stop.id, stop.state, stop.sequence, stop.stop_reason]
      end
      assert_nil journal.retire_next_stale_product_result!(**args)
      assert_nil journal.observe_pending_product_result!(**args)
      assert_equal [:armed, activation], [intake_activation.status, intake_activation.activation_event_id]
    end
  ensure
    travel_back
  end

  test "product cycle discovers bounded rotating scopes from durable journal without caller source selection" do
    original_room, original_peer = @room, @peer
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify the redacted staging order reproduction before any quote or deployment.")
    publish_shared_product!
    set_intake_activation(product_grant)
    travel 2.seconds
    first = inbound
    first_extra = @room.messages.create!(user: @peer,
      body: "The same redacted staging validation affects a second order; no implementation is approved.")
    first_run = AiDialogueSimulation.find_by!(source_message_id: first.id)
    extra_run = AiDialogueSimulation.find_by!(source_message_id: first_extra.id)

    @peer = User.create!(email: "product-cycle-peer@example.test", password: "synthetic-password-123")
    @room = Room.create_private_room([@owner, @peer], "private_#{[@owner.id, @peer.id].sort.join('_')}")
    [@owner, @peer].each do |user|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
    end
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Review redacted staging request validation; no price or production change is approved.")
    publish_shared_product!
    set_intake_activation(product_grant)
    travel 2.seconds
    second = inbound
    second_run = AiDialogueSimulation.find_by!(source_message_id: second.id)
    travel 3.seconds

    cycle = AiWorkspace::DialogueProductCycle.new
    keys = [[original_room.id, @owner.id], [@room.id, @owner.id]].sort
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count", "AiEvidenceReviewEvent.count",
      "AiDialogueSimulation.count", "AiDialogueIntakeActivationEvent.count", "AiDialoguePolicyRevision.count",
      "AiDialogueConsentEvent.count"] do
      assert_no_difference "AiDialogueSimulationEvent.count" do
        [0, 9, "1", nil].each do |limit|
          assert_raises(AiWorkspace::Errors::InvalidSelection) { cycle.run_page!(limit: limit) }
        end
        assert_raises(AiWorkspace::Errors::InvalidSelection) { cycle.run_page!(cursor: [0, @owner.id]) }
        assert_raises(AiWorkspace::Errors::Unauthorized) do
          Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { cycle.run_page! }
        end
      end
      cursor = nil
      assert_difference "AiDialogueSimulationEvent.count", 4 do
        2.times do
          keys.each_with_index do |key, index|
            page = AiWorkspace::DialogueProductCycle.new.run_page!(limit: 1, cursor: cursor)
            outcome = page.outcomes.sole
            assert_equal key + [:progress], [outcome.room_id, outcome.owner_id, outcome.status]
            assert_equal(index.zero? ? key : nil, page.next_cursor)
            assert page.frozen?
            assert outcome.frozen?
            refute page.paid_authorized?
            refute page.send_authorized?
            cursor = page.next_cursor
          end
        end
      end
      assert_equal "policy_checked", first_run.ai_dialogue_simulation_events.order(:sequence).last.state
      assert_equal "queue_planned", extra_run.ai_dialogue_simulation_events.order(:sequence).last.state
      assert_equal "policy_checked", second_run.ai_dialogue_simulation_events.order(:sequence).last.state
      assert_no_difference "AiDialogueSimulationEvent.count" do
        page = cycle.run_page!
        assert_equal [:checked, :checked], page.outcomes.map(&:status)
        assert_nil page.next_cursor
      end
    end
  ensure
    @room, @peer = original_room, original_peer
    travel_back
  end

  test "product cycle preserves pending and ambiguous evidence barriers and retires only known stale head" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify redacted staging order validation before any quote or deployment decision.")
    publish_shared_product!
    set_intake_activation(product_grant)
    travel 2.seconds
    first = inbound
    second = @room.messages.create!(user: @peer,
      body: "Please investigate the zero-quantity staging request; no implementation is approved.")
    args = {actor: @owner, room: @room}
    cycle = AiWorkspace::DialogueProductCycle.new
    status = -> { cycle.run_page!.outcomes.sole.status }
    assert_equal :deferred, status.call
    travel 3.seconds
    assert_equal :progress, status.call
    assert_equal :progress, status.call
    assert_equal :checked, status.call
    evidence = AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(**args)
    payload = JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
      "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}])
    AiWorkspace::DialogueSimulationJournal.new.record_next_product_result!(
      **args, evidence: evidence, body: payload, confirmed: true)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count", "AiEvidenceReviewEvent.count",
      "AiDialogueSimulation.count", "AiDialogueIntakeActivationEvent.count", "AiDialoguePolicyRevision.count",
      "AiDialogueConsentEvent.count"] do
      assert_no_difference "AiDialogueSimulationEvent.count" do
        assert_equal :awaiting_review, status.call
        first.update_columns(body: "Correction: the staging report remains unverified; no price is approved.")
        assert_equal :awaiting_review, status.call
      end
      travel 1.second
      first.update!(body: "Updated correction: the original staging reproduction is withdrawn; no change is approved.")
      assert_difference "AiDialogueSimulationEvent.count", 1 do
        assert_equal :retired, status.call
      end
      assert_difference "AiDialogueSimulationEvent.count", 2 do
        assert_equal :progress, status.call
        assert_equal :progress, status.call
      end
      assert_equal :checked, status.call
      assert_equal second.id, AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(**args).source_message_id
    end
  ensure
    travel_back
  end

  test "product preview runner checks isolated database and reports actual durable planning without paid authority" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify the redacted staging order reproduction before any quote or deployment.")
    publish_shared_product!
    set_intake_activation(product_grant)
    travel 2.seconds
    source = inbound
    run = AiDialogueSimulation.find_by!(source_message_id: source.id)
    travel 3.seconds
    database = ActiveRecord::Base.connection.select_value("SELECT current_database()")
    runner = AiWorkspace::DialogueProductRunner.new
    args = {expected_database: database, confirmed: true, max_pages: 1, page_limit: 1}
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count", "AiEvidenceReviewEvent.count",
      "AiDialogueSimulation.count", "AiDialogueIntakeActivationEvent.count", "AiDialoguePolicyRevision.count",
      "AiDialogueConsentEvent.count"] do
      assert_no_difference "AiDialogueSimulationEvent.count" do
        assert_raises(AiWorkspace::Errors::Unauthorized) { runner.run!(**args.merge(confirmed: false)) }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { runner.run!(**args.merge(expected_database: "turbo_chat_pro")) }
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          runner.run!(**args.merge(expected_database: "turbo_chat_product_preview"))
        end
        assert_raises(AiWorkspace::Errors::InvalidSelection) { runner.run!(**args.merge(max_pages: 17)) }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { runner.run!(**args.merge(page_limit: 0)) }
        assert_raises(AiWorkspace::Errors::Unauthorized) do
          Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { runner.run!(**args) }
        end
      end
      assert_difference "AiDialogueSimulationEvent.count", 2 do
        2.times do
          report = AiWorkspace::DialogueProductRunner.new.run!(**args)
          assert_equal [:sweep_complete, 1, 1, nil], [report.status, report.pages, report.counts[:progress], report.next_cursor]
          assert report.frozen?
          assert report.counts.frozen?
          refute report.paid_authorized?
          refute report.send_authorized?
        end
      end
      assert_equal "policy_checked", run.ai_dialogue_simulation_events.order(:sequence).last.state
      assert_no_difference "AiDialogueSimulationEvent.count" do
        report = runner.run!(**args)
        assert_equal 1, report.counts[:checked]
        assert_equal 0, report.counts[:progress]
        assert_nil report.next_cursor
        assert_equal 1, report.counts.values.sum
      end
    end
  ensure
    travel_back
  end

  test "product preview runner continues bounded pages and propagates infrastructure failure" do
    database = ActiveRecord::Base.connection.select_value("SELECT current_database()")
    args = {expected_database: database, confirmed: true, page_limit: 1, max_pages: 2}
    type = AiWorkspace::DialogueProductCycle
    first = [10, 20].freeze
    second = [11, 20].freeze
    page = ->(status, cursor) do
      type::Page.new(outcomes: [type::ScopeOutcome.new(room_id: 10, owner_id: 20, status: status).freeze].freeze,
        next_cursor: cursor).freeze
    end
    mock = Minitest::Mock.new
    mock.expect(:run_page!, page.call(:blocked, first), [], limit: 1, cursor: nil)
    mock.expect(:run_page!, page.call(:progress, second), [], limit: 1, cursor: first)
    type.stub(:new, mock) do
      report = AiWorkspace::DialogueProductRunner.new.run!(**args)
      assert_equal [:page_limit, 2, second], [report.status, report.pages, report.next_cursor]
      assert_equal [1, 1, 2], [report.counts[:blocked], report.counts[:progress], report.counts.values.sum]
      assert report.next_cursor.frozen?
    end
    mock.verify
    resumed = Minitest::Mock.new
    resumed.expect(:run_page!, page.call(:checked, nil), [], limit: 1, cursor: second)
    type.stub(:new, resumed) do
      report = AiWorkspace::DialogueProductRunner.new.run!(**args.merge(cursor: second))
      assert_equal [:sweep_complete, 1, nil], [report.status, report.pages, report.next_cursor]
      assert_equal 1, report.counts[:checked]
    end
    resumed.verify
    broken = type.new
    broken.stub(:run_page!, ->(**) { raise ActiveRecord::ConnectionNotEstablished, "synthetic unavailable connection" }) do
      type.stub(:new, broken) do
        assert_raises(ActiveRecord::ConnectionNotEstablished) { AiWorkspace::DialogueProductRunner.new.run!(**args) }
      end
    end
  end

  test "product checkpoint resumes a bounded sweep from private durable cursor and preserves state on failure" do
    require "tmpdir"
    database = ActiveRecord::Base.connection.select_value("SELECT current_database()")
    type = AiWorkspace::DialogueProductCycle
    cursor = [10, 20].freeze
    page = ->(status, next_cursor) do
      type::Page.new(outcomes: [type::ScopeOutcome.new(room_id: 10, owner_id: 20, status: status).freeze].freeze,
        next_cursor: next_cursor).freeze
    end
    Dir.mktmpdir("dialogue-preview-checkpoint-") do |directory|
      args = {directory: directory, expected_database: database, confirmed: true, max_pages: 1, page_limit: 1}
      service = AiWorkspace::DialogueProductCheckpoint
      path = File.join(directory, service::STATE_FILE)
      first = Minitest::Mock.new
      first.expect(:run_page!, page.call(:progress, cursor), [], limit: 1, cursor: nil)
      type.stub(:new, first) do
        result = service.new.run!(**args)
        assert_equal [:page_limit, cursor], [result.status, result.next_cursor]
        refute result.paid_authorized?
        refute result.send_authorized?
      end
      first.verify
      saved = File.binread(path)
      state = JSON.parse(saved)
      assert_equal [1, database, cursor], state.values_at("version", "database", "cursor")
      assert_equal 0o600, File.stat(path).mode & 0o777

      failing = type.new
      failing.stub(:run_page!, ->(**) { raise ActiveRecord::ConnectionNotEstablished, "synthetic unavailable connection" }) do
        type.stub(:new, failing) do
          assert_raises(ActiveRecord::ConnectionNotEstablished) { service.new.run!(**args) }
        end
      end
      assert_equal saved, File.binread(path)
      File.open(File.join(directory, service::LOCK_FILE), File::RDWR) do |lock|
        assert lock.flock(File::LOCK_EX | File::LOCK_NB)
        assert_raises(service::Busy) { service.new.run!(**args) }
        assert_equal saved, File.binread(path)
      end

      resumed = Minitest::Mock.new
      resumed.expect(:run_page!, page.call(:checked, nil), [], limit: 1, cursor: cursor)
      type.stub(:new, resumed) do
        assert_equal :sweep_complete, service.new.run!(**args).status
      end
      resumed.verify
      assert_nil JSON.parse(File.binread(path)).fetch("cursor")
      restarted = Minitest::Mock.new
      restarted.expect(:run_page!, page.call(:checked, nil), [], limit: 1, cursor: nil)
      type.stub(:new, restarted) { assert_equal :sweep_complete, service.new.run!(**args).status }
      restarted.verify
    end
  end

  test "product checkpoint refuses wrong database permissions malformed state and production without advancing journal" do
    require "tmpdir"
    database = ActiveRecord::Base.connection.select_value("SELECT current_database()")
    service = AiWorkspace::DialogueProductCheckpoint
    Dir.mktmpdir("dialogue-preview-denial-") do |directory|
      args = {directory: directory, expected_database: database, confirmed: true, max_pages: 1}
      path = File.join(directory, service::STATE_FILE)
      assert_no_difference ["AiDialogueSimulationEvent.count", "Message.count", "Notification.count",
        "AiUsageReservation.count", "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
        assert_raises(AiWorkspace::Errors::Unauthorized) { service.new.run!(**args.merge(confirmed: false)) }
        assert_raises(AiWorkspace::Errors::Unauthorized) do
          Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) { service.new.run!(**args) }
        end
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          service.new.run!(**args.merge(expected_database: "turbo_chat_product_preview"))
        end
        assert_empty Dir.children(directory)
        File.chmod(0o755, directory)
        assert_raises(AiWorkspace::Errors::InvalidSelection) { service.new.run!(**args) }
        File.chmod(0o700, directory)
        File.write(path, "{malformed")
        File.chmod(0o600, path)
        assert_raises(AiWorkspace::Errors::InvalidSelection) { service.new.run!(**args) }
        assert_equal "{malformed", File.binread(path)
        File.write(path, JSON.generate(version: 1, database: "other_preview", cursor: nil,
          last_completed_at: "2026-12-12T12:00:00Z"))
        assert_raises(AiWorkspace::Errors::InvalidSelection) { service.new.run!(**args) }
        File.unlink(path)
        target = File.join(directory, "unrelated")
        File.write(target, "unchanged")
        File.symlink(target, path)
        assert_raises(Errno::ELOOP) { service.new.run!(**args) }
        assert_equal "unchanged", File.binread(target)
      end
    end
  end

  test "product preset review binds exact terms and publishes once without inheriting execution authority" do
    args = {actor: @owner, room: @room}
    selection = product_preset_selection
    review = nil
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
      "AiUsageReservation.count", "Message.count", "Notification.count"] do
      review = @store.review_product_preset!(**args, **selection)
      assert_equal :review, review[:status]
      assert_equal "suggest", review[:configured_mode]
      assert_equal 0, review[:knowledge_count]
      assert_equal [false, false, false], review.values_at(:activation_available, :paid_authorized, :send_authorized)
      assert_not review.key?(:knowledge_receipt)
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        @store.apply_product_preset!(**args, **selection, review_token: review.fetch(:review_token), confirmed: false)
      end
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) do
        @store.apply_product_preset!(**args, **selection.merge(max_turns: 3), review_token: review.fetch(:review_token), confirmed: true)
      end
    end
    assert_difference "AiDialoguePolicyRevision.count", 1 do
      assert_no_difference ["AiDialogueConsentEvent.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
        result = @store.apply_product_preset!(**args, **selection, review_token: review.fetch(:review_token), confirmed: true)
        assert_equal "suggest", result.mode
        assert_equal :ask, result.configuration.script.evaluate(facts: {}).status
        assert_equal :handoff, result.configuration.script.evaluate(facts: {"request_clarified" => true}).status
        assert_equal :automation_consent_required, @store.observe_product_financial_readiness(**args).reason
        assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) do
          @store.apply_product_preset!(**args, **selection, review_token: review.fetch(:review_token), confirmed: true)
        end
      end
    end
  end

  test "product preset review refuses changed empty source set, revised goal and expired proof" do
    args = {actor: @owner, room: @room}
    selection = product_preset_selection
    review = -> { @store.review_product_preset!(**args, **selection) }
    apply = ->(token) { @store.apply_product_preset!(**args, **selection, review_token: token, confirmed: true) }
    empty = review.call
    assets = AiWorkspace::KnowledgeAssets.new
    asset = assets.create!(room: @room, actor: @peer, text: "Staging checkout reproduction requires a redacted order payload. No production changes or price are approved.")
    assets.share!(room: @room, actor: @peer, id: asset.id, expected_revision: asset.lock_version, confirmed: true)
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { apply.call(empty.fetch(:review_token)) }
      shared = review.call
      assert_equal 1, shared[:knowledge_count]
      goal = AiConversationGoal.find_by!(room: @room, user: @owner)
      goal.update!(revision: goal.revision + 1, purpose: "Collect staging validation evidence before proposing changes; no price or deadline approved.")
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { apply.call(shared.fetch(:review_token)) }
      fresh = review.call
      travel 11.minutes do
        assert_raises(AiWorkspace::Errors::InvalidSelection) { apply.call(fresh.fetch(:review_token)) }
      end
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        @store.review_product_preset!(actor: @owner, room: rooms(:one), **selection)
      end
    end
    current = review.call
    published = apply.call(current.fetch(:review_token))
    assert_equal [asset.id], published.configuration.knowledge_receipt.fetch("ids")
    assert_equal 2, published.goal_revision
  end

  test "configuration observation needs no inbound event and never grants runtime authority" do
    observe = -> { @store.observe_configuration(actor: @owner, room: @room) }
    assert_equal [:off, :policy_off, 0, "off"], observe.call.to_a
    publish(mode: "autonomous")
    assert_equal [:blocked, :automation_consent_required, 1, "autonomous"], observe.call.to_a
    grant = consent
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueSimulation.count", "AiDialogueSimulationEvent.count", "AiDialogueOwnerReceipt.count",
      "AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count"] do
      result = observe.call
      assert_equal [:configuration_current, :event_and_runtime_checks_required, 1, "autonomous"], result.to_a
      assert_equal :unavailable, result.runtime_status
      refute result.paid_authorized?
      refute result.send_authorized?
      assert result.frozen?
      assert_equal result, observe.call
      peer = @store.observe_configuration(actor: @peer, room: @room)
      assert_equal [:off, :policy_off, 0, "off"], peer.to_a
      denied = @store.observe_configuration(actor: nil, room: @room)
      assert_equal [:blocked, :permission_required, nil, nil], denied.to_a
    end
    consent(granted: false, expected_event_id: grant)
    assert_equal :automation_consent_required, observe.call.reason
    publish(expected_revision: 1, mode: "suggest")
    assert_equal [:blocked, :automation_consent_required, 2, "suggest"], observe.call.to_a
    consent(expected_revision: 2)
    assert_equal :configuration_current, observe.call.status
    publish(expected_revision: 2, mode: "off")
    assert_equal [:off, :policy_off, 3, "off"], observe.call.to_a
  end

  test "configuration observation uses the exact current schedule and shared dependency gate" do
    travel_to Time.utc(2026, 12, 7, 8, 55) do
      schedule = AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC", windows: [[1, 540, 600]])
      publish(schedule: schedule)
      consent
      observe = -> { @store.observe_configuration(actor: @owner, room: @room) }
      assert_equal :outside_working_hours, observe.call.reason
      travel 10.minutes
      assert_equal :configuration_current, observe.call.status
      message = inbound
      assert_equal :dry_run_candidate, check(message).status
      context = AiRoomContextConsent.find_by!(room: @room, user: @peer)
      context.revoke!
      assert_equal :policy_dependencies_changed, observe.call.reason
      assert_equal observe.call.reason, check(message).reason
      context.grant!
      assert_equal :policy_dependencies_changed, observe.call.reason
      assert_equal observe.call.reason, check(message).reason
    end
  end

  test "configuration observation cannot reveal or revive another membership policy" do
    publish
    consent
    @room.participants.find_by!(user: @peer).destroy!
    assert_equal :policy_dependencies_changed, @store.observe_configuration(actor: @owner, room: @room).reason
    denied = @store.observe_configuration(actor: @peer, room: @room)
    assert_equal [:blocked, :permission_required, nil, nil], denied.to_a
    @room.participants.create!(user: @peer)
    assert_equal :policy_dependencies_changed, @store.observe_configuration(actor: @owner, room: @room).reason
    assert_equal [:off, :policy_off, 0, "off"], @store.observe_configuration(actor: @peer, room: @room).to_a
  end

  test "default off and configuration is durable auditable and never dispatches" do
    assert_equal "off", @store.read(actor: @owner, room: @room).mode
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_difference "AiDialoguePolicyRevision.count", 1 do
        assert_equal 1, publish.revision
      end
      assert_equal "suggest", AiWorkspace::DialoguePolicyStore.new.read(actor: @owner, room: @room).mode
      assert_equal "off", @store.read(actor: @peer, room: @room).mode
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { publish }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { publish(expected_revision: 1, confirmed: false) }
    end
    message = inbound
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_equal :automation_consent_required, check(message).reason
      event = consent
      assert_equal :dry_run_candidate, check(message).status
      assert_equal :offline_only, check(message).reason
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { consent }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { consent(actor: @owner) }
      consent(granted: false, expected_event_id: event)
      assert_equal :automation_consent_required, check(message).reason
      assert_equal 2, AiDialogueConsentEvent.count
      assert_equal 2, publish(expected_revision: 1, mode: "off").revision
      assert_equal :stale_policy, check(message).reason
      assert_equal :off, check(message, revision: 2).status
      assert_equal %w[suggest off], AiDialoguePolicyRevision.order(:revision).pluck(:mode)
      assert_raises(ActiveRecord::ReadOnlyRecord) { AiDialoguePolicyRevision.first.update!(mode: "off") }
    end
  end

  test "new policy revision never inherits peer grant and a pre-policy event is refused" do
    old_message = inbound
    travel 1.second do
      publish
      consent
      assert_equal :event_outside_policy, check(old_message).reason
      publish(expected_revision: 1, mode: "auto_limited", max_turns: 1)
      message = inbound
      assert_equal :stale_policy, check(message).reason
      assert_equal :automation_consent_required, check(message, revision: 2).reason
      assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { consent }
      consent(expected_revision: 2)
      assert_equal :dry_run_candidate, check(message, revision: 2).status
    end
  end

  test "manual context revocation and regrant invalidates the stored policy" do
    publish
    consent
    message = inbound
    assert_equal :dry_run_candidate, check(message).status
    travel 1.second do
      grant = AiRoomContextConsent.find_by!(room: @room, user: @peer)
      grant.revoke!
      assert_equal :policy_dependencies_changed, check(message).reason
      grant.grant!
      assert_equal :policy_dependencies_changed, check(message).reason
    end
  end

  test "peer membership deletion and rejoin cannot revive old consent" do
    publish
    consent
    message = inbound
    @room.participants.find_by!(user: @peer).destroy!
    assert_equal :policy_dependencies_changed, check(message).reason
    @room.participants.create!(user: @peer)
    assert_equal :policy_dependencies_changed, check(message).reason
    assert_raises(AiWorkspace::Errors::Unauthorized) { consent }
  end

  test "persisted working hours gate both event and evaluation time" do
    travel_to Time.utc(2026, 12, 7, 8, 55) do
      schedule = AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC", windows: [[1, 540, 600]])
      publish(schedule: schedule)
      consent
      early = inbound
      assert_equal :outside_working_hours, check(early).reason
      travel 10.minutes
      assert_equal :outside_working_hours, check(early).reason
      current = inbound
      assert_equal :dry_run_candidate, check(current).status
      assert_equal schedule.windows, @store.read(actor: @owner, room: @room).configuration.schedule.windows
      travel 55.minutes
      assert_equal :outside_working_hours, check(current).reason
    end
  end

  test "active policy requires explicit channel and schedule and historical nil config stays blocked" do
    assert_raises(AiWorkspace::Errors::InvalidSelection) { publish(schedule: nil) }
    assert_raises(AiWorkspace::Errors::InvalidSelection) { publish(channel: "email") }
    publish
    consent
    message = inbound
    # Simulate a pre-DIA1c row, not a supported editing API.
    AiDialoguePolicyRevision.update_all(configuration: nil)
    assert_equal :configuration_required, check(message).reason
    assert_raises(AiWorkspace::Errors::ConsentRequired) do
      consent(expected_event_id: AiDialogueConsentEvent.last.id)
    end
    assert_equal 2, publish(expected_revision: 1, mode: "off", schedule: nil, channel: nil).revision
    assert_equal :off, check(message, revision: 2).status
  end

  test "exact instruction and shared knowledge references persist without text and stale sources fail closed" do
    text = "Clarify the staging 422 reproduction; do not approve an estimate or production release."
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1, content: text)
    service = AiWorkspace::KnowledgeAssets.new
    asset = service.create!(room: @room, actor: @peer,
      text: "Quantity zero reproduces HTTP 422 in staging. Price and delivery remain unapproved.")
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      service.prepare!(room: @room, actor: @owner, ids: [asset.id])
    end
    asset = service.share!(room: @room, actor: @peer, id: asset.id,
      expected_revision: asset.lock_version, confirmed: true)
    receipt = service.prepare!(room: @room, actor: @owner, ids: [asset.id]).receipt
    assert_raises(AiWorkspace::Errors::InvalidSelection) { publish(instruction_revision: 2) }
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      publish(knowledge_receipt: receipt.merge("fingerprint" => "0" * 64))
    end
    publish(instruction_revision: 1, knowledge_receipt: receipt)
    consent
    message = inbound
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_equal :dry_run_candidate, check(message).status
      stored = AiDialoguePolicyRevision.last.configuration
      assert_equal receipt, stored.fetch("knowledge_receipt")
      assert_equal 1, stored.fetch("instruction_revision")
      assert_not_includes stored.to_json, text
      assert_not_includes stored.to_json, asset.body
      service.revoke!(room: @room, actor: @peer, id: asset.id, expected_revision: asset.lock_version)
      assert_equal :configuration_dependencies_changed, check(message).reason
    end
    publish(expected_revision: 1, instruction_revision: 1)
    consent(expected_revision: 2)
    second = inbound
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_equal :dry_run_candidate, check(second, revision: 2).status
      RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 2,
        content: "Request redacted logs for the staging validation error; no delivery commitment.")
      assert_equal :configuration_dependencies_changed, check(second, revision: 2).reason
    end
  end

  test "financial observation shares dialogue and global caps without an inbound event or reservation" do
    ledger = AiWorkspace::PostgresUsageLedger.new
    observe = -> { @store.observe_financial_readiness(actor: @owner, room: @room) }
    assert_equal :off, observe.call.status
    publish(max_spend_ticks: AiWorkspace::PostgresUsageLedger::REQUEST_TICKS - 1)
    assert_equal :automation_consent_required, observe.call.reason
    consent
    assert_equal :spend_limit_reached, observe.call.reason
    publish(expected_revision: 1, max_spend_ticks: 3_000_000_000)
    consent(expected_revision: 2)
    assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count",
      "AiDialogueSimulation.count", "AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count"] do
      result = observe.call
      assert_equal :capacity_observed, result.status
      assert_equal :unavailable, result.runtime_status
      refute result.paid_authorized?
      refute result.send_authorized?
    end
    3.times do
      ledger.reserve!(actor: @owner, room: @room, request_id: SecureRandom.uuid, purpose: "beautify")
    end
    assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count"] do
      assert_equal :shared_budget_unavailable, observe.call.reason
      assert_equal :configuration_current, @store.observe_configuration(actor: @owner, room: @room).status
      assert_equal :permission_required, @store.observe_financial_readiness(actor: nil, room: @room).reason
    end
  end

  test "financial observation preserves uncertain dialogue holds across new revisions and cooldown" do
    travel_to Time.utc(2026, 12, 7, 9) do
      publish(max_spend_ticks: 3_000_000_000, max_turns: 1)
      consent
      ledger = AiWorkspace::PostgresUsageLedger.new
      observe = -> { @store.observe_financial_readiness(actor: @owner, room: @room) }
      entry = ledger.reserve!(actor: @owner, room: @room, request_id: SecureRandom.uuid,
        purpose: "reply_unattended")
      ledger.mark_uncertain!(reservation: entry)
      assert_equal :outstanding_usage, observe.call.reason
      travel 1.second
      publish(expected_revision: 1, max_spend_ticks: 3_000_000_000, max_turns: 1)
      consent(expected_revision: 2)
      assert_equal :outstanding_usage, observe.call.reason
      ledger.settle!(reservation: entry, cost_ticks: 0)
      assert_equal :cooldown_active, observe.call.reason
      travel 59.seconds
      assert_equal :capacity_observed, observe.call.status
      second = ledger.reserve!(actor: @owner, room: @room, request_id: SecureRandom.uuid,
        purpose: "reply_unattended")
      ledger.settle!(reservation: second, cost_ticks: 0)
      assert_equal :turn_limit_reached, observe.call.reason
      assert_equal :turn_limit_reached, check(inbound, revision: 2).reason
    end
  end

  test "remaining dialogue spend reserves full request allowance and includes settled actual cost" do
    publish(max_spend_ticks: AiWorkspace::PostgresUsageLedger::REQUEST_TICKS - 1)
    consent
    first = inbound
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_equal :spend_limit_reached, check(first).reason
    end
    publish(expected_revision: 1, max_spend_ticks: 1_000_000_000)
    consent(expected_revision: 2)
    second = inbound
    ledger = AiWorkspace::PostgresUsageLedger.new
    entry = ledger.reserve!(actor: @owner, room: @room, request_id: SecureRandom.uuid,
      purpose: "reply_unattended")
    assert_equal :outstanding_usage, check(second, revision: 2).reason
    ledger.settle!(reservation: entry, cost_ticks: 1)
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_equal :spend_limit_reached, check(second, revision: 2).reason
      assert_equal 1, AiUsageReservation.find(entry.id).allocated_ticks
    end
  end

  test "zero-cost unattended attempts count as turns and old uncertain holds survive republishing" do
    publish(max_turns: 1, max_spend_ticks: 3_000_000_000)
    consent
    ledger = AiWorkspace::PostgresUsageLedger.new
    entry = ledger.reserve!(actor: @owner, room: @room, request_id: SecureRandom.uuid,
      purpose: "reply_unattended")
    ledger.settle!(reservation: entry, cost_ticks: 0)
    assert_equal :turn_limit_reached, check(inbound).reason
    hold = ledger.reserve!(actor: @owner, room: @room, request_id: SecureRandom.uuid,
      purpose: "reply_unattended")
    ledger.mark_uncertain!(reservation: hold)
    travel 61.seconds do
      publish(expected_revision: 1, max_spend_ticks: 3_000_000_000)
      consent(expected_revision: 2)
      message = inbound
      assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
        assert_equal :outstanding_usage, check(message, revision: 2).reason
        assert_equal "uncertain", AiUsageReservation.find(hold.id).state
        assert_equal 1_000_000_000, AiUsageReservation.find(hold.id).allocated_ticks
      end
    end
  end

  test "cooldown spans revisions and expired incoming events never rearm" do
    travel_to Time.utc(2026, 12, 7, 9) do
      publish(max_spend_ticks: 3_000_000_000)
      consent
      ledger = AiWorkspace::PostgresUsageLedger.new
      entry = ledger.reserve!(actor: @owner, room: @room, request_id: SecureRandom.uuid,
        purpose: "reply_unattended")
      ledger.settle!(reservation: entry, cost_ticks: 0)
      travel 1.second
      publish(expected_revision: 1, max_spend_ticks: 3_000_000_000)
      consent(expected_revision: 2)
      message = inbound
      assert_equal :cooldown_active, check(message, revision: 2).reason
      travel 59.seconds
      assert_equal :dry_run_candidate, check(message, revision: 2).status
      travel 241.seconds
      assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
        assert_equal :event_expired, check(message, revision: 2).reason
      end
    end
  end

  test "manual and other actor ledger purposes do not become dialogue attempts" do
    publish(max_turns: 1)
    consent
    ledger = AiWorkspace::PostgresUsageLedger.new
    ledger.reserve!(actor: @owner, room: @room, request_id: SecureRandom.uuid, purpose: "reply_proposal")
    ledger.reserve!(actor: @peer, room: @room, request_id: SecureRandom.uuid, purpose: "reply_unattended")
    message = inbound
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_equal :dry_run_candidate, check(message).status
    end
  end

  test "script is bound to the exact persisted policy revision and preview has no side effects" do
    assert_raises(AiWorkspace::Errors::InvalidSelection) { publish(script: nil) }
    policy = publish
    consent
    message = inbound
    script = policy.configuration.script
    preview = ->(facts, **changes) do
      @store.simulate_script(**{actor: @owner, room: @room, source_message_id: message.id,
        expected_revision: 1, expected_script_sha256: script.sha256, facts: facts}.merge(changes))
    end
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_equal :ask, preview.call({}).status
      assert_equal :goal_met, preview.call({"staging_reproduced" => true}).status
      assert_equal :handoff, preview.call({"staging_reproduced" => false}).status
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        preview.call({}, expected_script_sha256: "0" * 64)
      end
      assert_raises(AiWorkspace::Errors::InvalidSelection) { preview.call({}, actor: @peer) }
      assert_equal script.sha256, @store.read(actor: @owner, room: @room).configuration.script.sha256
      changed = dialogue_script
      changed["steps"].first["question"] = "Does the redacted staging reproduction still return HTTP 422 for zero quantity? Do not confirm a price."
      next_policy = publish(expected_revision: 1, script: changed)
      assert_not_equal script.sha256, next_policy.configuration.script.sha256
      assert_equal :stale_policy, check(message).reason
      assert_raises(AiWorkspace::Errors::InvalidSelection) { preview.call({}) }
    end
    assert_equal :automation_consent_required, check(inbound, revision: 2).reason
  end

  test "legacy configuration with no script remains readable but cannot preview or receive a new grant" do
    publish
    consent
    message = inbound
    record = AiDialoguePolicyRevision.last
    old = record.configuration.except("script", "script_sha256")
    AiDialoguePolicyRevision.where(id: record.id).update_all(configuration: old)
    assert_nil @store.read(actor: @owner, room: @room).configuration.script
    assert_equal :script_required, check(message).reason
    assert_raises(AiWorkspace::Errors::ConsentRequired) do
      consent(expected_event_id: AiDialogueConsentEvent.last.id)
    end
    assert_equal "off", publish(expected_revision: 1, mode: "off", script: nil).mode
  end

  def start_simulation(policy, message)
    AiWorkspace::DialogueSimulationJournal.new.start!(actor: @owner, room: @room,
      source_message_id: message.id, expected_revision: policy.revision,
      expected_script_sha256: policy.configuration.script.sha256)
  end

  def advance_simulation(run, event, **changes)
    AiWorkspace::DialogueSimulationJournal.new.advance!(**{actor: @owner, room: @room,
      id: run.id, expected_revision: run.policy_revision, expected_sequence: run.sequence,
      event: event}.merge(changes))
  end

  test "journal persists one simulation per source and revision and rejects stale sequences" do
    policy = publish
    consent
    message = inbound
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      run = start_simulation(policy, message)
      assert_equal :eligible, run.state
      assert_equal 1, run.sequence
      assert_raises(AiWorkspace::DialogueSimulationJournal::Conflict) { start_simulation(policy, message) }
      next_run = advance_simulation(run, :plan_queue)
      assert_equal :queue_planned, next_run.state
      assert_raises(AiWorkspace::DialogueSimulationJournal::Conflict) { advance_simulation(run, :plan_queue) }
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        advance_simulation(next_run, :plan_context, actor: @peer)
      end
      assert_equal next_run, AiWorkspace::DialogueSimulationJournal.new.read(actor: @owner, room: @room, id: run.id)
      assert_equal 1, AiDialogueSimulation.count
      assert_equal [1, 2], AiDialogueSimulationEvent.order(:sequence).pluck(:sequence)
      assert_raises(ActiveRecord::ReadOnlyRecord) { AiDialogueSimulationEvent.first.update!(state: "failed") }
    end
  end

  test "journal completes only synthetic goal validation with no actual send transition" do
    policy = publish
    consent
    message = inbound
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      run = start_simulation(policy, message)
      %i[plan_queue plan_context policy_checked plan_suggestion simulate_review].each do |event|
        run = advance_simulation(run, event)
      end
      assert_raises(AiWorkspace::Errors::InvalidSelection) { advance_simulation(run, :send) }
      run = advance_simulation(run, :simulate_validation, facts: {"staging_reproduced" => true})
      assert_equal :validated, run.state
      run = advance_simulation(run, :finish_simulation)
      assert_equal :simulation_completed, run.state
      assert_equal 8, run.sequence
      assert_raises(AiWorkspace::Errors::InvalidSelection) { advance_simulation(run, :send) }
      assert_equal 8, AiDialogueSimulationEvent.count
    end
  end

  test "journal hands off on missing facts and does not rearm after consent revoke and regrant" do
    policy = publish
    grant = consent
    first = inbound
    second = inbound
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      run = start_simulation(policy, first)
      %i[plan_queue plan_context policy_checked plan_suggestion simulate_review].each do |event|
        run = advance_simulation(run, event)
      end
      stop = advance_simulation(run, :simulate_validation, facts: {})
      assert_equal :escalated, stop.state
      assert_equal "missing_required_fact", stop.stop_reason
      other = start_simulation(policy, second)
      revoked = consent(granted: false, expected_event_id: grant)
      consent(expected_event_id: revoked)
      stopped = advance_simulation(other, :plan_queue)
      assert_equal :failed, stopped.state
      assert_equal "permission_changed", stopped.stop_reason
      assert_raises(AiWorkspace::Errors::InvalidSelection) { advance_simulation(stopped, :plan_queue) }
    end
  end

  test "journal invalidates on new policy and permits explicit pause without renewed consent" do
    policy = publish
    grant = consent
    first = inbound
    second = inbound
    run = start_simulation(policy, first)
    other = start_simulation(policy, second)
    consent(granted: false, expected_event_id: grant)
    paused = advance_simulation(run, :pause, reason: "human_takeover")
    assert_equal :paused, paused.state
    publish(expected_revision: 1)
    assert_equal :failed, advance_simulation(other, :plan_queue).state
    assert_raises(AiWorkspace::DialogueSimulationJournal::Conflict) do
      advance_simulation(other, :plan_queue, expected_revision: 2)
    end
  end

  def intake_receipt(message, **changes)
    AiWorkspace::DialogueInboundIntake.new.capture(**{actor: @owner, room: @room,
      source_message_id: message.id, expected_revision: 1, confirmed: true}.merge(changes))
  end

  def accept_intake(receipt, **changes)
    AiWorkspace::DialogueInboundIntake.new.accept!(**{actor: @owner, room: @room,
      receipt: receipt}.merge(changes))
  end

  test "offline intake atomically plans one queue entry and duplicate delivery never advances it" do
    publish
    consent
    message = inbound
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      receipt = intake_receipt(message)
      assert receipt.frozen?
      assert receipt.source_version.frozen?
      assert_equal 0, AiDialogueSimulation.count
      first = accept_intake(receipt)
      assert_equal :accepted, first.status
      assert_equal :queue_planned, first.simulation.state
      assert_equal 2, first.simulation.sequence
      duplicate = accept_intake(receipt)
      assert_equal :duplicate, duplicate.status
      assert_equal first.simulation, duplicate.simulation
      assert_equal 1, AiDialogueSimulation.count
      assert_equal [1, 2], AiDialogueSimulationEvent.order(:sequence).pluck(:sequence)
      paused = advance_simulation(first.simulation, :pause, reason: "human_takeover")
      assert_equal paused, accept_intake(receipt).simulation
      assert_equal 3, AiDialogueSimulationEvent.count
    end
  end

  test "intake rejects pre-consent events unconfirmed capture and foreign scope" do
    publish
    old = inbound
    travel 1.second do
      consent
      assert_raises(AiWorkspace::Errors::InvalidSelection) { intake_receipt(old) }
      message = inbound
      assert_raises(AiWorkspace::Errors::InvalidSelection) { intake_receipt(message, confirmed: false) }
      receipt = intake_receipt(message)
      assert_raises(AiWorkspace::Errors::InvalidSelection) { accept_intake(receipt, actor: @peer) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { accept_intake(receipt, room: rooms(:one)) }
      own = @room.messages.create!(user: @owner, body: "Please review the staging validation report; no price is approved.")
      assert_raises(AiWorkspace::Errors::InvalidSelection) { intake_receipt(own) }
      assert_equal 0, AiDialogueSimulation.count
    end
  end

  test "edited or deleted source and old consent receipts cannot be delivered" do
    publish
    grant = consent
    edited = inbound
    deleted = inbound
    other = inbound
    receipts = [edited, deleted, other].map { |message| intake_receipt(message) }
    travel 1.second do
      edited.update!(body: "The staging HTTP 422 report is superseded; the reproduction is not confirmed.")
      deleted.destroy!
      assert_raises(AiWorkspace::Errors::InvalidSelection) { accept_intake(receipts[0]) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { accept_intake(receipts[1]) }
      revoked = consent(granted: false, expected_event_id: grant)
      consent(expected_event_id: revoked)
      assert_raises(AiWorkspace::Errors::InvalidSelection) { accept_intake(receipts[2]) }
      assert_equal 0, AiDialogueSimulation.count
    end
  end

  test "republished policy cannot adopt old intake receipt and messages do not automatically enqueue" do
    publish
    consent
    message = inbound
    receipt = intake_receipt(message)
    travel 1.second do
      publish(expected_revision: 1)
      consent(expected_revision: 2)
      assert_raises(AiWorkspace::Errors::InvalidSelection) { accept_intake(receipt) }
      fresh = inbound
      assert_equal 0, AiDialogueSimulation.count
      assert_equal 0, AiDialogueSimulationEvent.count
      accepted = accept_intake(intake_receipt(fresh, expected_revision: 2))
      assert_equal 2, accepted.simulation.policy_revision
      assert_equal :queue_planned, accepted.simulation.state
    end
  end

  test "offline poller resumes from persisted sequence and processes FIFO without dispatch" do
    publish
    consent
    first = inbound
    second = inbound
    a = accept_intake(intake_receipt(first)).simulation
    b = accept_intake(intake_receipt(second)).simulation
    tick = -> { AiWorkspace::DialogueOfflinePoller.new.tick!(actor: @owner, room: @room, confirmed: true) }
    assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
      assert_raises(AiWorkspace::Errors::Unauthorized) do
        AiWorkspace::DialogueOfflinePoller.new.tick!(actor: @owner, room: @room)
      end
      assert_equal intake_receipt(first).source_version, AiDialogueSimulation.find(a.id).source_version
      # Abort one short transaction: a new poller must see the old sequence.
      ActiveRecord::Base.transaction(requires_new: true) do
        assert_equal :context_planned, tick.call.state
        raise ActiveRecord::Rollback
      end
      assert_equal 2, AiWorkspace::DialogueSimulationJournal.new.read(actor: @owner, room: @room, id: a.id).sequence
      assert_equal [a.id, :context_planned], tick.call.then { |run| [run.id, run.state] }
      assert_equal [a.id, :policy_checked], tick.call.then { |run| [run.id, run.state] }
      assert_equal [b.id, :context_planned], tick.call.then { |run| [run.id, run.state] }
      assert_equal [b.id, :policy_checked], tick.call.then { |run| [run.id, run.state] }
      assert_nil tick.call
      assert_equal 8, AiDialogueSimulationEvent.count
    end
  end

  test "poller refuses changed source and legacy unversioned journal without rearming" do
    publish
    consent
    first = inbound
    second = inbound
    a = accept_intake(intake_receipt(first)).simulation
    b = accept_intake(intake_receipt(second)).simulation
    AiDialogueSimulation.where(id: b.id).update_all(source_version: nil)
    travel 1.second do
      first.update!(body: "The staging HTTP 422 reproduction was withdrawn; do not treat it as confirmed.")
      tick = -> { AiWorkspace::DialogueOfflinePoller.new.tick!(actor: @owner, room: @room, confirmed: true) }
      assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
        assert_raises(AiWorkspace::Errors::InvalidSelection) { accept_intake(intake_receipt(first)) }
        stopped = tick.call
        assert_equal [a.id, :failed, "permission_changed"], [stopped.id, stopped.state, stopped.stop_reason]
        stopped = tick.call
        assert_equal [b.id, :failed, "permission_changed"], [stopped.id, stopped.state, stopped.stop_reason]
        assert_nil tick.call
      end
    end
  end

  def with_offline_scope(revision: 1, grant:)
    key = AiWorkspace::DialogueOfflineScope::ENV_KEY
    previous = ENV[key]
    ENV[key] = [@owner.id, @room.id, revision, grant].join(":")
    yield
  ensure
    ENV[key] = previous
  end

  test "transactional producer is default off and scoped to current revision and consent" do
    publish
    grant = consent
    excluded = inbound
    assert_equal 0, AiDialogueSimulation.count
    with_offline_scope(grant: grant) do
      # Check exact source identities with the query cache disabled; no
      # after_commit notification or journal may survive the rollback.
      rolled_back_id = nil
      ActiveRecord::Base.uncached do
        assert_no_difference ["Message.count", "AiDialogueSimulation.count", "AiDialogueSimulationEvent.count", "Notification.count"] do
          ActiveRecord::Base.transaction(requires_new: true) do
            rolled_back = @room.messages.create!(user: @peer,
              body: "Withdrawn staging report: the first reproduction was not confirmed.")
            rolled_back_id = rolled_back.id
            run = AiDialogueSimulation.find_by!(source_message_id: rolled_back_id)
            assert_equal %w[eligible queue_planned], run.ai_dialogue_simulation_events.order(:sequence).pluck(:state)
            raise ActiveRecord::Rollback
          end
        end
        refute Message.exists?(rolled_back_id)
        refute AiDialogueSimulation.exists?(source_message_id: rolled_back_id)
        refute Notification.exists?(message_id: rolled_back_id)
      end
      message = inbound
      assert_equal [message.id], ActiveRecord::Base.uncached { AiDialogueSimulation.pluck(:source_message_id) }
      refute Message.exists?(room_id: @room.id,
        body: "Withdrawn staging report: the first reproduction was not confirmed.")
      refute AiDialogueSimulation.exists?(source_message_id: excluded.id)
      run = AiDialogueSimulation.find_by!(source_message_id: message.id)
      assert_equal message.id, run.source_message_id
      assert_equal grant, run.consent_event_id
      assert_equal %w[eligible queue_planned], run.ai_dialogue_simulation_events.order(:sequence).pluck(:state)
      assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count",
        "Message.count", "AiUsageReservation.count", "Notification.count"] do
        assert_equal :duplicate, accept_intake(intake_receipt(message)).status
      end
      @room.messages.create!(user: @peer, body: "AI-assisted draft: the staging report is not an approved estimate.",
        ai_assisted: true, origin: "ai_generated")
      assert_equal 1, AiDialogueSimulation.count
      revoked = consent(granted: false, expected_event_id: grant)
      consent(expected_event_id: revoked)
      inbound
      assert_equal 1, AiDialogueSimulation.count
      assert_empty AiWorkspace::DialogueOfflineWorker.new.run_batch!
    end
  end

  test "transactional producer rolls back source and journal on database write failure" do
    publish
    grant = consent
    with_offline_scope(grant: grant) do
      assert_no_difference ["Message.count", "AiDialogueSimulation.count", "AiDialogueSimulationEvent.count",
        "AiUsageReservation.count", "Notification.count"] do
        ActiveRecord::Base.transaction(requires_new: true) do
          AiDialogueSimulationEvent.stub(:create!, ->(*) { raise ActiveRecord::StatementInvalid, "synthetic outbox write failure" }) do
            assert_raises(ActiveRecord::StatementInvalid) { inbound }
          end
          # Even if the caller catches the write failure and commits its
          # surrounding transaction, neither the source nor journal survives.
          assert_equal 0, AiDialogueSimulation.count
          assert_equal 0, AiDialogueSimulationEvent.count
        end
      end
      # Also cover the non-bang public persistence entry point.
      message = @room.messages.build(user: @peer,
        body: "The staging POST /orders still returns HTTP 422; do not approve the estimate.")
      assert message.save
      assert_equal [message.id], AiDialogueSimulation.pluck(:source_message_id)
      assert_equal [1, 2], AiDialogueSimulationEvent.order(:sequence).pluck(:sequence)
    end
  end

  def attempt_readiness(run, **changes)
    AiWorkspace::DialogueAttemptReadiness.new.inspect_attempt(**{actor: @owner, room: @room,
      id: run.id, expected_revision: run.policy_revision, expected_sequence: run.sequence}.merge(changes))
  end

  test "offline attempt attribution is stable scoped and never authorizes spend or send" do
    policy = publish(mode: "auto_limited", max_turns: 2)
    grant = consent
    first, second = inbound, inbound
    runs = [first, second].map do |message|
      start_simulation(policy, message).then do |run|
        %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
      end
    end
    assert_equal :offline_scope_required, attempt_readiness(runs.first).reason
    with_offline_scope(grant: grant) do
      assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
        "AiDialogueSimulation.count", "AiDialogueSimulationEvent.count"] do
        result = attempt_readiness(runs.first)
        assert_equal :offline_candidate, result.status
        assert_equal :atomic_claim_required, result.reason
        assert_equal "reply_unattended", result.purpose
        assert_equal AiWorkspace::PostgresUsageLedger::REQUEST_TICKS, result.reservation_ticks
        assert_match(/\A[0-9a-f]{64}\z/, result.fingerprint)
        assert result.frozen?
        assert result.fingerprint.frozen?
        refute result.paid_authorized?
        refute result.send_authorized?
        assert_equal result, attempt_readiness(runs.first)
        refute_equal result.fingerprint, attempt_readiness(runs.last).fingerprint
        assert_equal :stale_sequence, attempt_readiness(runs.first, expected_sequence: 3).reason
        assert_equal :offline_scope_required, attempt_readiness(runs.first, actor: @peer).reason
        assert_equal :offline_scope_required, attempt_readiness(runs.first, room: rooms(:one)).reason
      end
      travel 1.second do
        first.update!(body: "The staging reproduction was withdrawn; no price or fix is approved.")
        assert_equal :source_changed, attempt_readiness(runs.first).reason
        revoked = consent(granted: false, expected_event_id: grant)
        consent(expected_event_id: revoked)
        assert_equal :scope_changed, attempt_readiness(runs.last).reason
      end
    end
  end

  test "settled attempt attribution remains unavailable after the ordinary cooldown" do
    policy = publish(mode: "auto_limited", max_turns: 2)
    grant = consent
    run = start_simulation(policy, inbound)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    with_offline_scope(grant: grant) do
      result = attempt_readiness(run)
      assert_equal :offline_candidate, result.status
      # Synthetic settled accounting row, no actual provider or charge.
      AiUsageReservation.create!(user: @owner, room: @room, purpose: result.purpose,
        operation_fingerprint: result.fingerprint, request_key_hash: Digest::SHA256.hexdigest("dia3-synthetic-settled"),
        day_utc: Time.current.utc.to_date, month_utc: Time.current.utc.to_date.beginning_of_month,
        state: "settled", reserved_ticks: result.reservation_ticks, allocated_ticks: 0,
        actual_ticks: 0, settled_at: Time.current)
      travel 61.seconds do
        assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count", "AiDialogueSimulationEvent.count"] do
          blocked = attempt_readiness(run)
          assert_equal :already_attributed, blocked.reason
          assert_nil blocked.fingerprint
          refute blocked.paid_authorized?
          refute blocked.send_authorized?
        end
      end
    end
  end

  test "suggest mode cannot enter unattended attribution and unchecked runs are refused" do
    policy = publish
    grant = consent
    run = start_simulation(policy, inbound)
    with_offline_scope(grant: grant) do
      assert_equal :manual_review_required, attempt_readiness(run).reason
      refute attempt_readiness(run).paid_authorized?
    end
    policy = publish(expected_revision: 1, mode: "auto_limited")
    grant = consent(expected_revision: 2)
    run = start_simulation(policy, inbound)
    with_offline_scope(revision: 2, grant: grant) do
      assert_equal :not_policy_checked, attempt_readiness(run).reason
      assert_nil attempt_readiness(run).fingerprint
      assert_equal :invalid_identity, attempt_readiness(run, expected_sequence: "1").reason
    end
    assert_equal 0, AiUsageReservation.count
  end

  def claim_attempt(run, **changes)
    AiWorkspace::PostgresUsageLedger.new.reserve_dialogue_test_attempt!(**{
      actor: @owner, room: @room, id: run.id, expected_revision: run.policy_revision,
      expected_sequence: run.sequence, confirmed: true}.merge(changes))
  end

  test "synthetic atomic claim persists exactly one canonical hold and rolls back with caller" do
    policy = publish(mode: "auto_limited")
    grant = consent
    run = start_simulation(policy, inbound)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    assert_raises(AiWorkspace::Errors::Unauthorized) { claim_attempt(run) }
    with_offline_scope(grant: grant) do
      assert_raises(AiWorkspace::Errors::Unauthorized) { claim_attempt(run, confirmed: false) }
      assert_raises(AiWorkspace::Errors::BudgetExceeded) { claim_attempt(run, expected_sequence: 3) }
      assert_no_difference ["Message.count", "Notification.count", "AiDialogueSimulationEvent.count"] do
        assert_no_difference "AiUsageReservation.count" do
          ActiveRecord::Base.transaction(requires_new: true) do
            result = claim_attempt(run)
            assert_equal :synthetic_reserved, result.fetch(:status)
            assert AiUsageReservation.exists?(dialogue_simulation_id: run.id)
            raise ActiveRecord::Rollback
          end
        end
        result = nil
        assert_difference "AiUsageReservation.count", 1 do
          result = claim_attempt(run)
        end
        row = AiUsageReservation.find(result.fetch(:reservation_id))
        assert_equal run.id, row.dialogue_simulation_id
        assert_equal "reply_unattended", row.purpose
        assert_equal "reserved", row.state
        assert_equal AiWorkspace::PostgresUsageLedger::REQUEST_TICKS, row.allocated_ticks
        assert_nil row.actual_ticks
        assert_equal false, result.fetch(:paid_authorized)
        assert_equal false, result.fetch(:send_authorized)
        assert_raises(AiWorkspace::Errors::BudgetExceeded) { claim_attempt(run) }
        assert_equal 1, AiUsageReservation.count
      end
    end
  end

  def observe_evidence(run, **changes)
    AiWorkspace::DialogueEvidenceObservation.new.observe!(**{
      actor: @owner, room: @room, id: run.id, expected_revision: run.policy_revision,
      expected_sequence: run.sequence}.merge(changes))
  end

  def evidence_recheck(snapshot)
    AiWorkspace::DialogueEvidenceObservation.new.revalidate!(actor: @owner,
      room: @room, snapshot: snapshot)
  end

  test "evidence uses canonical source versions and personal stance but never verifies a fact" do
    policy = publish(mode: "auto_limited")
    grant = consent
    message = inbound
    run = start_simulation(policy, message)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    assert_raises(AiWorkspace::Errors::Unauthorized) { observe_evidence(run) }
    with_offline_scope(grant: grant) do
      assert_raises(AiWorkspace::Errors::Unauthorized) { observe_evidence(run, actor: @peer) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { observe_evidence(run, expected_sequence: 3) }
      original = observe_evidence(run)
      assert_equal message.id, original.source_message_id
      assert_equal "not_reviewed", original.personal_stance
      assert original.frozen?
      assert original.fingerprint.frozen?
      assert_equal original, evidence_recheck(original)
      assert_not_includes original.inspect, message.body
      refute original.fact_verified?
      refute original.paid_authorized?
      refute original.send_authorized?

      coverage = AiWorkspace::ConversationCoverageSnapshotV2.new.build(room: @room, actor: @owner)
      version = coverage.sources.find { |entry| entry.message_id == message.id }.version_sha256
      recorder = AiWorkspace::EvidenceReviewRecorderV1.new
      record = ->(stance) { recorder.call(room: @room, actor: @owner, message_id: message.id,
        source_version: version, stance: stance, request_key: SecureRandom.uuid) }
      record.call("acknowledged")
      acknowledged = observe_evidence(run)
      assert_equal "acknowledged", acknowledged.personal_stance
      refute acknowledged.fact_verified?
      assert_raises(AiWorkspace::Errors::InvalidSelection) { evidence_recheck(original) }
      record.call("disputed")
      assert_raises(AiWorkspace::Errors::InvalidSelection) { evidence_recheck(acknowledged) }
      assert_equal "disputed", observe_evidence(run).personal_stance
      record.call("withdrawn")
      withdrawn = observe_evidence(run)
      assert_equal "withdrawn", withdrawn.personal_stance
      assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
        "AiEvidenceReviewEvent.count", "AiDialogueSimulationEvent.count"] do
        assert_equal withdrawn, evidence_recheck(withdrawn)
        refute withdrawn.fact_verified?
        refute withdrawn.send_authorized?
      end
    end
  end

  test "evidence revalidation rejects same timestamp content changes and revoked scope" do
    policy = publish(mode: "auto_limited")
    grant = consent
    message = inbound
    run = start_simulation(policy, message)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    with_offline_scope(grant: grant) do
      original = observe_evidence(run)
      # An administrative write bypasses timestamps. The canonical source
      # signature must still invalidate an earlier observation.
      message.update_columns(body: "The staging reproduction is withdrawn; no price or production change is approved.")
      assert_equal run.id, observe_evidence(run).run_id
      refute_equal original.fingerprint, observe_evidence(run).fingerprint
      assert_raises(AiWorkspace::Errors::InvalidSelection) { evidence_recheck(original) }
      current = observe_evidence(run)
      travel 1.second do
        message.update!(body: "Please investigate the redacted staging request again; the estimate remains unapproved.")
        assert_raises(AiWorkspace::Errors::InvalidSelection) { evidence_recheck(current) }
      end
      revoked = consent(granted: false, expected_event_id: grant)
      consent(expected_event_id: revoked)
      assert_raises(AiWorkspace::Errors::InvalidSelection) { observe_evidence(run) }
      assert_equal 0, AiUsageReservation.count
    end
  end

  test "structured output never promotes a model boolean or source citation into verified facts" do
    policy = publish(mode: "auto_limited")
    grant = consent
    message = inbound
    run = start_simulation(policy, message)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    with_offline_scope(grant: grant) do
      evidence = observe_evidence(run)
      service = AiWorkspace::DialogueStructuredOutput.new
      payload = {"version" => 1, "proposed_action" => "complete", "risk_flags" => [],
        "facts" => [{"id" => "staging_reproduced", "state" => "source_reported",
          "value" => true, "source_ref" => "M#{message.id}"}]}
      validate = ->(data) { service.validate!(actor: @owner, room: @room,
        evidence: evidence, body: JSON.generate(data)) }
      assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
        "AiDialogueSimulationEvent.count", "AiEvidenceReviewEvent.count"] do
        result = validate.call(payload)
        assert_equal :handoff, result.status
        assert_equal :missing_required_fact, result.reason
        assert_equal ["staging_reproduced"], result.unverified_fact_ids
        refute result.fact_verified?
        refute result.paid_authorized?
        refute result.send_authorized?
        ask = validate.call(payload.merge("proposed_action" => "ask"))
        assert_equal :ask_planned, ask.status
        assert_equal "reproduction", ask.step_id
        assert_equal "staging_reproduced", ask.fact_id
        refute ask.send_authorized?
        risk = validate.call(payload.merge("risk_flags" => ["unapproved_commitment", "payment_or_refund"]))
        assert_equal :handoff, risk.status
        assert_equal :payment_or_refund, risk.reason
        assert_equal :human_takeover, validate.call(payload.merge("risk_flags" => ["human_takeover"])).reason
      end
    end
  end

  test "structured dialogue output rejects malformed fabricated foreign and stale evidence" do
    policy = publish(mode: "auto_limited")
    grant = consent
    message = inbound
    run = start_simulation(policy, message)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    with_offline_scope(grant: grant) do
      evidence = observe_evidence(run)
      service = AiWorkspace::DialogueStructuredOutput.new
      fact = {"id" => "staging_reproduced", "state" => "unknown", "value" => nil, "source_ref" => nil}
      payload = {"version" => 1, "proposed_action" => "ask", "risk_flags" => [], "facts" => [fact]}
      validate = ->(body) { service.validate!(actor: @owner, room: @room, evidence: evidence, body: body) }
      invalid = [
        payload.merge("facts" => []),
        payload.merge("facts" => [fact, fact]),
        payload.merge("facts" => [fact.merge("id" => "approved_price")]),
        payload.merge("facts" => [fact.merge("state" => "verified", "value" => true)]),
        payload.merge("facts" => [fact.merge("state" => "inferred", "value" => "true")]),
        payload.merge("facts" => [fact.merge("state" => "source_reported", "value" => true, "source_ref" => "M#{message.id + 1}")]),
        payload.merge("facts" => [fact.merge("value" => false)]),
        payload.merge("proposed_action" => "send"),
        payload.merge("risk_flags" => ["safe"]),
        payload.merge("text" => "Approve the USD 1,200 estimate.")
      ]
      assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
        "AiDialogueSimulationEvent.count", "AiEvidenceReviewEvent.count"] do
        invalid.each do |item|
          assert_raises(AiWorkspace::Errors::InvalidSelection) { validate.call(JSON.generate(item)) }
        end
        duplicate = JSON.generate(payload).sub('{"version":1', '{"version":1,"version":1')
        assert_raises(AiWorkspace::Errors::InvalidSelection) { validate.call(duplicate) }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { validate.call("[") }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { validate.call(" " * 4097) }
        assert_equal :ask_planned, validate.call(JSON.generate(payload)).status
      end
      message.update_columns(body: "The staging validation report was withdrawn; no estimate was approved.")
      assert_raises(AiWorkspace::Errors::InvalidSelection) { validate.call(JSON.generate(payload)) }
      assert_equal 0, AiUsageReservation.count
    end
  end

  test "explicit offline handoff writes exactly one terminal event without claiming facts or spending" do
    policy = publish(mode: "auto_limited")
    grant = consent
    message = inbound
    run = start_simulation(policy, message)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    with_offline_scope(grant: grant) do
      evidence = observe_evidence(run)
      payload = JSON.generate("version" => 1, "proposed_action" => "complete", "risk_flags" => ["unapproved_commitment"],
        "facts" => [{"id" => "staging_reproduced", "state" => "source_reported",
          "value" => true, "source_ref" => "M#{message.id}"}])
      handoff = AiWorkspace::DialogueOfflineHandoff.new
      record = ->(**changes) { handoff.record!(**{actor: @owner, room: @room,
        evidence: evidence, body: payload, confirmed: true}.merge(changes)) }
      assert_raises(AiWorkspace::Errors::Unauthorized) { record.call(confirmed: false) }
      assert_raises(AiWorkspace::Errors::Unauthorized) { record.call(actor: @peer) }
      assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count", "AiEvidenceReviewEvent.count"] do
        result = nil
        assert_difference "AiDialogueSimulationEvent.count", 1 do
          result = record.call
        end
        assert_equal :escalated, result.state
        assert_equal "unapproved_commitment", result.stop_reason
        assert_equal run.sequence + 1, result.sequence
        assert_no_difference "AiDialogueSimulationEvent.count" do
          assert_raises(AiWorkspace::Errors::InvalidSelection) { record.call }
        end
        assert_equal result, AiWorkspace::DialogueSimulationJournal.new.read(actor: @owner, room: @room, id: run.id)
      end
    end
  end

  test "offline handoff rejects changed evidence and retains existing uncertain accounting" do
    policy = publish(mode: "auto_limited")
    grant = consent
    message = inbound
    run = start_simulation(policy, message)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    with_offline_scope(grant: grant) do
      hold = AiUsageReservation.find(claim_attempt(run).fetch(:reservation_id))
      hold.update!(state: "uncertain", uncertain_at: Time.current)
      evidence = observe_evidence(run)
      payload = JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
        "facts" => [{"id" => "staging_reproduced", "state" => "unknown", "value" => nil, "source_ref" => nil}])
      handoff = AiWorkspace::DialogueOfflineHandoff.new
      record = ->(snapshot) { handoff.record!(actor: @owner, room: @room,
        evidence: snapshot, body: payload, confirmed: true) }
      message.update_columns(body: "The staging reproduction was withdrawn; no estimate or production change is approved.")
      assert_no_difference "AiDialogueSimulationEvent.count" do
        assert_raises(AiWorkspace::Errors::InvalidSelection) { record.call(evidence) }
      end
      assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
        result = record.call(observe_evidence(run))
        assert_equal :escalated, result.state
        assert_equal "missing_required_fact", result.stop_reason
        assert_equal "uncertain", hold.reload.state
        assert_equal hold.reserved_ticks, hold.allocated_ticks
        assert_nil hold.actual_ticks
      end
    end
  end

  test "explicit takeover atomically stops a selected run and invalidates the whole old revision" do
    policy = publish(mode: "auto_limited")
    grant = consent
    message = inbound
    pending = inbound
    run = start_simulation(policy, message)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    queued = advance_simulation(start_simulation(policy, pending), :plan_queue)
    with_offline_scope(grant: grant) do
      hold = AiUsageReservation.find(claim_attempt(run).fetch(:reservation_id))
      hold.update!(state: "uncertain", uncertain_at: Time.current)
      evidence = observe_evidence(run)
      control = AiWorkspace::DialogueOfflineControl.new
      takeover = ->(**changes) { control.takeover!(**{actor: @owner, room: @room, id: run.id,
        expected_revision: 1, expected_sequence: run.sequence, confirmed: true}.merge(changes)) }
      assert_raises(AiWorkspace::Errors::Unauthorized) { takeover.call(actor: @peer) }
      assert_raises(AiWorkspace::Errors::Unauthorized) { takeover.call(confirmed: false) }
      assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueSimulationEvent.count"] do
        assert_raises(AiWorkspace::DialogueSimulationJournal::Conflict) { takeover.call(expected_sequence: 3) }
        Room.transaction(requires_new: true) do
          assert_equal 2, takeover.call.policy_revision
          raise ActiveRecord::Rollback
        end
      end
      assert_equal 1, @store.read(actor: @owner, room: @room).revision
      assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
        result = takeover.call
        assert_equal 2, result.policy_revision
        assert_equal :paused, result.run.state
        assert_equal "human_takeover", result.run.stop_reason
        assert_equal "off", @store.read(actor: @owner, room: @room).mode
        assert AiWorkspace::DialogueOfflineWorker.new.run_batch!.empty?
        assert_equal queued, AiWorkspace::DialogueSimulationJournal.new.read(actor: @owner, room: @room, id: queued.id)
        assert_raises(AiWorkspace::Errors::InvalidSelection) { evidence_recheck(evidence) }
        assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { takeover.call }
        assert_equal "uncertain", hold.reload.state
        assert_equal hold.reserved_ticks, hold.allocated_ticks
      end
      # OFF scope cannot create any more journal entries.
      assert_no_difference "AiDialogueSimulation.count" do
        @room.messages.create!(user: @peer,
          body: "Please wait for the manual investigation before proposing a production change.")
      end
    end
  end

  test "manual owner message and OFF revision commit or roll back together" do
    policy = publish(mode: "auto_limited")
    grant = consent
    run = start_simulation(policy, inbound)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    with_offline_scope(grant: grant) do
      assert_no_difference ["Message.count", "AiDialoguePolicyRevision.count", "Notification.count"] do
        Room.transaction(requires_new: true) do
          @room.messages.create!(user: @owner, body: "I will investigate the staging reproduction manually; no price is approved.")
          assert_equal "off", @store.read(actor: @owner, room: @room).mode
          raise ActiveRecord::Rollback
        end
      end
      assert_equal 1, @store.read(actor: @owner, room: @room).revision
      assert_equal :offline_candidate, attempt_readiness(run).status
      assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count", "AiUsageReservation.count"] do
        assert_difference "AiDialoguePolicyRevision.count", 1 do
          @room.messages.create!(user: @owner, body: "I am taking over the staging investigation. Do not approve the estimate.")
        end
        assert_equal "off", @store.read(actor: @owner, room: @room).mode
        assert_empty AiWorkspace::DialogueOfflineWorker.new.run_batch!
        assert_raises(AiWorkspace::Errors::BudgetExceeded) { claim_attempt(run) }
        @room.messages.create!(user: @owner, body: "I will report the results after reviewing the redacted logs.")
        assert_equal 2, @store.read(actor: @owner, room: @room).revision
      end
    end
  end

  test "takeover does not require peer automation consent to remain granted" do
    policy = publish(mode: "auto_limited")
    grant = consent
    run = advance_simulation(start_simulation(policy, inbound), :plan_queue)
    consent(granted: false, expected_event_id: grant)
    with_offline_scope(grant: grant) do
      result = AiWorkspace::DialogueOfflineControl.new.takeover!(actor: @owner, room: @room,
        id: run.id, expected_revision: 1, expected_sequence: run.sequence, confirmed: true)
      assert_equal :paused, result.run.state
      assert_equal "off", @store.read(actor: @owner, room: @room).mode
    end
    publish(expected_revision: 2, mode: "auto_limited")
    assert_equal :automation_consent_required, check(inbound, revision: 3).reason
  end

  test "post claim observation never grants dispatch or releases the existing hold" do
    policy = publish(mode: "auto_limited", max_turns: 1)
    grant = consent
    message = inbound
    run = start_simulation(policy, message)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    inspect_claim = -> { AiWorkspace::DialogueAttemptReadiness.new.inspect_claim(actor: @owner,
      room: @room, id: run.id, expected_revision: run.policy_revision, expected_sequence: run.sequence) }
    assert_equal :offline_scope_required, inspect_claim.call.reason
    with_offline_scope(grant: grant) do
      assert_equal :claim_missing, inspect_claim.call.reason
      row = AiUsageReservation.find(claim_attempt(run).fetch(:reservation_id))
      assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count", "AiDialogueSimulationEvent.count"] do
        observed = inspect_claim.call
        assert_equal :observed, observed.status
        assert_equal :dispatch_unproven, observed.reason
        assert_nil observed.fingerprint
        refute observed.paid_authorized?
        refute observed.send_authorized?
        assert_equal :outstanding_usage, attempt_readiness(run).reason
        assert_raises(AiWorkspace::Errors::BudgetExceeded) { claim_attempt(run) }
        # Simulate an uncertain provider outcome in accounting only.
        row.update!(state: "uncertain", uncertain_at: Time.current)
        assert_equal :billing_uncertain, inspect_claim.call.reason
        assert_equal row.reserved_ticks, row.reload.allocated_ticks
        assert_nil row.actual_ticks
        travel 1.second do
          message.update!(body: "The staging report was withdrawn; do not treat the reproduction or estimate as approved.")
          assert_equal :source_changed, inspect_claim.call.reason
        end
        assert_equal "uncertain", row.reload.state
      end
    end
  end

  test "claim rejects stale selected knowledge and room instruction without reserving" do
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Investigate the staging 422 without approving a production release.")
    knowledge = AiWorkspace::KnowledgeAssets.new
    asset = knowledge.create!(room: @room, actor: @peer,
      text: "Quantity zero appears to reproduce HTTP 422 in staging; price remains unapproved.")
    asset = knowledge.share!(room: @room, actor: @peer, id: asset.id,
      expected_revision: asset.lock_version, confirmed: true)
    receipt = knowledge.prepare!(room: @room, actor: @owner, ids: [asset.id]).receipt
    policy = publish(mode: "auto_limited", instruction_revision: 1, knowledge_receipt: receipt)
    grant = consent
    run = start_simulation(policy, inbound)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    with_offline_scope(grant: grant) do
      assert_equal :offline_candidate, attempt_readiness(run).status
      knowledge.revoke!(room: @room, actor: @peer, id: asset.id, expected_revision: asset.lock_version)
      assert_no_difference "AiUsageReservation.count" do
        assert_raises(AiWorkspace::Errors::BudgetExceeded) { claim_attempt(run) }
      end
    end
    policy = publish(expected_revision: 1, mode: "auto_limited", instruction_revision: 1)
    grant = consent(expected_revision: 2)
    run = start_simulation(policy, inbound)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    with_offline_scope(revision: 2, grant: grant) do
      RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 2,
        content: "Request new redacted logs; no estimate or implementation is approved.")
      assert_no_difference "AiUsageReservation.count" do
        assert_raises(AiWorkspace::Errors::BudgetExceeded) { claim_attempt(run) }
      end
    end
  end

  test "synthetic atomic claim obeys shared daily cap and rejects edited source" do
    policy = publish(mode: "auto_limited")
    grant = consent
    message = inbound
    run = start_simulation(policy, message)
    run = %i[plan_queue plan_context policy_checked].reduce(run) { |state, event| advance_simulation(state, event) }
    with_offline_scope(grant: grant) do
      ledger = AiWorkspace::PostgresUsageLedger.new
      3.times do
        ledger.reserve!(actor: @owner, room: @room, request_id: SecureRandom.uuid, purpose: "beautify")
      end
      assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count"] do
        assert_raises(AiWorkspace::Errors::BudgetExceeded) { claim_attempt(run) }
        assert_nil AiUsageReservation.find_by(dialogue_simulation_id: run.id)
      end
      travel 1.second do
        message.update!(body: "The staging reproduction was withdrawn; no implementation or price is approved.")
        assert_no_difference "AiUsageReservation.count" do
          assert_raises(AiWorkspace::Errors::BudgetExceeded) { claim_attempt(run) }
        end
      end
    end
  end

  test "scoped worker debounces a burst and resumes bounded FIFO planning with no send or spend" do
    travel_to Time.utc(2026, 12, 7, 9) do
      publish
      grant = consent
      with_offline_scope(grant: grant) do
        first = inbound
        travel 1.second
        second = inbound
        assert_equal 2, AiDialogueSimulation.count
        assert_empty AiWorkspace::DialogueOfflineWorker.new.run_batch!
        travel 1.second
        assert_empty AiWorkspace::DialogueOfflineWorker.new.run_batch!
        travel 1.second
        assert_no_difference ["Message.count", "AiUsageReservation.count", "Notification.count"] do
          one = AiWorkspace::DialogueOfflineWorker.new.run_batch!(limit: 1)
          assert_equal [:context_planned], one.map(&:state)
          assert_equal first.id, AiDialogueSimulation.find(one.first.id).source_message_id
          rest = AiWorkspace::DialogueOfflineWorker.new.run_batch!
          assert_equal [:policy_checked, :context_planned, :policy_checked], rest.map(&:state)
          assert_equal second.id, AiDialogueSimulation.find(rest.last.id).source_message_id
          assert_empty AiWorkspace::DialogueOfflineWorker.new.run_batch!
        end
      end
    end
  end

  test "public scope and unrelated peer selection are rejected" do
    assert_raises(AiWorkspace::Errors::Unauthorized) { publish(room: rooms(:one)) }
    assert_raises(AiWorkspace::Errors::Unauthorized) { publish(allowed_peer_ids: [@peer.id + @owner.id + 1]) }
    assert_equal 0, AiDialoguePolicyRevision.count
  end
  test "explicit resume publishes a new configuration without inheriting consent or historical work" do
    travel_to Time.utc(2026, 12, 7, 9) do
      policy = publish(mode: "auto_limited")
      grant = consent
      old_source = inbound
      run = advance_simulation(start_simulation(policy, old_source), :plan_queue)
      control = AiWorkspace::DialogueOfflineControl.new
      options = {actor: @owner, room: @room, expected_off_revision: 2,
        confirmed: true, mode: "auto_limited", allowed_peer_ids: [@peer.id],
        max_spend_ticks: 1_000_000_000, max_turns: 2, max_duration_seconds: 300,
        goal_revision: 1, schedule: policy.configuration.schedule,
        channel: "chat", script: dialogue_script}
      resume = ->(**changes) { control.resume!(**options.merge(changes)) }
      assert_raises(AiWorkspace::Errors::Unauthorized) { resume.call }
      with_offline_scope(grant: grant) do
        assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { resume.call }
        control.takeover!(actor: @owner, room: @room, id: run.id,
          expected_revision: 1, expected_sequence: run.sequence, confirmed: true)
        assert_raises(AiWorkspace::Errors::Unauthorized) { resume.call(actor: @peer) }
        assert_raises(AiWorkspace::Errors::Unauthorized) { resume.call(confirmed: false) }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { resume.call(mode: "off") }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { resume.call(expected_off_revision: 1) }
        assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count"] do
          Room.transaction(requires_new: true) do
            assert_equal 3, resume.call.revision
            raise ActiveRecord::Rollback
          end
        end
        assert_equal "off", @store.read(actor: @owner, room: @room).mode
        travel 1.second
        assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
          "AiDialogueConsentEvent.count", "AiDialogueSimulation.count", "AiDialogueSimulationEvent.count"] do
          assert_difference "AiDialoguePolicyRevision.count", 1 do
            assert_equal 3, resume.call.revision
          end
          assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { resume.call }
          assert_empty AiWorkspace::DialogueOfflineWorker.new.run_batch!
          assert_equal :automation_consent_required, check(old_source, revision: 3).reason
        end
      end
      travel 1.second
      before_grant = inbound
      travel 1.second
      fresh_grant = consent(expected_revision: 3)
      with_offline_scope(revision: 3, grant: fresh_grant) do
        assert_empty AiWorkspace::DialogueOfflineWorker.new.run_batch!
        [old_source, before_grant].each do |message|
          assert_raises(AiWorkspace::Errors::InvalidSelection) do
            AiWorkspace::DialogueInboundIntake.new.capture(actor: @owner, room: @room,
              source_message_id: message.id, expected_revision: 3, confirmed: true)
          end
        end
        travel 1.second
        assert_difference "AiDialogueSimulation.count", 1 do
          inbound
        end
      end
      assert_equal :paused, AiWorkspace::DialogueSimulationJournal.new.read(actor: @owner, room: @room, id: run.id).state
    end
  end

  test "resume rejects a fabricated historical grant and stale goal without publishing" do
    policy = publish(mode: "auto_limited")
    grant = consent
    run = advance_simulation(start_simulation(policy, inbound), :plan_queue)
    control = AiWorkspace::DialogueOfflineControl.new
    with_offline_scope(grant: grant) do
      control.takeover!(actor: @owner, room: @room, id: run.id,
        expected_revision: 1, expected_sequence: run.sequence, confirmed: true)
    end
    options = {actor: @owner, room: @room, expected_off_revision: 2, confirmed: true,
      mode: "auto_limited", allowed_peer_ids: [@peer.id], max_spend_ticks: 1_000_000_000,
      max_turns: 2, max_duration_seconds: 300, goal_revision: 1,
      schedule: policy.configuration.schedule, channel: "chat", script: dialogue_script}
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count", "Message.count",
      "Notification.count", "AiUsageReservation.count", "AiDialogueSimulationEvent.count"] do
      with_offline_scope(grant: grant + 1000000) do
        assert_raises(AiWorkspace::Errors::Unauthorized) { control.resume!(**options) }
      end
      with_offline_scope(grant: grant) do
        assert_raises(AiWorkspace::Errors::InvalidSelection) { control.resume!(**options.merge(goal_revision: 2)) }
      end
    end
    assert_equal "off", @store.read(actor: @owner, room: @room).mode
  end

  test "owner event history replays durable offline mode changes and terminal events without delivery" do
    policy = publish(mode: "auto_limited")
    consent
    escalation = advance_simulation(start_simulation(policy, inbound), :escalate, reason: "missing_required_fact")
    failure = advance_simulation(start_simulation(policy, inbound), :fail, reason: "permission_changed")
    publish(expected_revision: 1, mode: "auto_limited")
    publish(expected_revision: 2, mode: "off")
    publish(expected_revision: 3, mode: "suggest")
    history = AiWorkspace::DialogueOwnerEventHistory.new
    read = ->(**changes) { history.read(**{actor: @owner, room: @room}.merge(changes)) }
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialoguePolicyRevision.count", "AiDialogueSimulationEvent.count", "AiDialogueConsentEvent.count"] do
      page = read.call
      assert_equal [1, 3, 4], page.mode_changes.map { |entry| entry.fetch(:policy_revision) }
      assert_equal [%w[off auto_limited], %w[auto_limited off], %w[off suggest]],
        page.mode_changes.map { |entry| entry.values_at(:old_mode, :new_mode) }
      assert_equal [true, false, true], page.mode_changes.map { |entry| entry.fetch(:new_consent_required_at_publication) }
      assert_equal [escalation.id, failure.id], page.simulation_events.map { |entry| entry.fetch(:simulation_id) }
      assert_equal [:simulation_escalation, :simulation_failure], page.simulation_events.map { |entry| entry.fetch(:kind) }
      assert_equal %w[missing_required_fact permission_changed], page.simulation_events.map { |entry| entry.fetch(:reason) }
      entries = page.mode_changes + page.simulation_events
      assert_equal entries.length, entries.map { |entry| entry.fetch(:event_key) }.uniq.length
      assert entries.all? { |entry| entry[:status] == :recorded && entry[:origin] == :offline && entry.frozen? }
      assert_equal page, read.call
      assert_equal 4, page.next_revision
      refute page.more_revisions
      refute page.more_events
      first = read.call(limit: 1)
      assert first.more_revisions
      assert first.more_events
      second = read.call(limit: 1, after_revision: first.next_revision, after_event_id: first.next_event_id)
      assert_empty second.mode_changes # Same-mode revision still advances the cursor.
      assert_equal 2, second.next_revision
      assert_equal [failure.id], second.simulation_events.map { |entry| entry.fetch(:simulation_id) }
      refute second.more_events
      last = read.call(after_revision: second.next_revision, after_event_id: second.next_event_id)
      assert_equal page.mode_changes.drop(1), last.mode_changes
      assert_empty last.simulation_events
      assert_empty read.call(actor: @peer).mode_changes
      assert_empty read.call(actor: @peer).simulation_events
      assert_raises(AiWorkspace::Errors::Unauthorized) { read.call(room: rooms(:one)) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { read.call(limit: 101) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { read.call(after_event_id: -1) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { read.call(after_revision: "1") }
    end
    assert_equal :automation_consent_required, check(inbound, revision: 4).reason
    @room.participants.find_by!(user: @owner).destroy!
    assert_raises(AiWorkspace::Errors::Unauthorized) { read.call }
  end

  test "owner event history excludes rolled back stops and OFF and never creates synthetic notifications" do
    policy = publish(mode: "auto_limited")
    grant = consent
    run = start_simulation(policy, inbound)
    history = AiWorkspace::DialogueOwnerEventHistory.new
    read = -> { history.read(actor: @owner, room: @room) }
    original = read.call
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count"] do
      Room.transaction(requires_new: true) do
        advance_simulation(run, :fail, reason: "permission_changed")
        publish(expected_revision: 1, mode: "off")
        raise ActiveRecord::Rollback
      end
      assert_equal original, read.call
      with_offline_scope(grant: grant) do
        AiWorkspace::DialogueOfflineControl.new.takeover!(actor: @owner, room: @room,
          id: run.id, expected_revision: 1, expected_sequence: run.sequence, confirmed: true)
      end
      stopped = read.call
      assert_equal %w[auto_limited off], stopped.mode_changes.map { |entry| entry.fetch(:new_mode) }
      assert_empty stopped.simulation_events # A human pause is not a provider failure.
      assert_equal stopped, read.call
    end
  end

  test "offline owner receipts are source-bound idempotent and separate from message mute and delivery" do
    policy = publish(mode: "auto_limited")
    consent
    run = advance_simulation(start_simulation(policy, inbound), :escalate, reason: "missing_required_fact")
    publish(expected_revision: 1, mode: "auto_limited")
    same_mode = AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: 2)
    publish(expected_revision: 2, mode: "off")
    page = AiWorkspace::DialogueOwnerEventHistory.new.read(actor: @owner, room: @room)
    keys = (page.mode_changes + page.simulation_events).map { |e| e.fetch(:event_key) }
    assert_equal 3, keys.size
    store = AiWorkspace::DialogueOwnerReceiptStore.new
    call = ->(method, key, **changes) { store.public_send(method, **{actor: @owner,
      room: @room, event_key: key}.merge(changes)) }
    ConversationNotificationPreference.create_or_find_by!(room: @room, user: @owner).update!(muted: true)
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialoguePolicyRevision.count", "AiDialogueSimulationEvent.count"] do
      assert_equal :not_recorded, call.call(:read, keys.first)[:receipt_status]
      assert_raises(AiWorkspace::Errors::InvalidSelection) { call.call(:acknowledge!, keys.first, confirmed: true) }
      assert_difference "AiDialogueOwnerReceipt.count", 3 do
        keys.each do |key|
          pending = call.call(:record!, key)
          assert_equal :pending, pending[:receipt_status]
          assert_equal :not_attempted, pending[:delivery_status]
          assert_equal pending, call.call(:record!, key)
        end
      end
      assert_raises(AiWorkspace::Errors::Unauthorized) { call.call(:record!, "dialogue-policy:#{same_mode.id}") }
      assert_raises(AiWorkspace::Errors::Unauthorized) { call.call(:record!, keys.first, actor: @peer) }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { call.call(:record!, "message:1") }
      assert_raises(AiWorkspace::Errors::InvalidSelection) { call.call(:acknowledge!, keys.first, confirmed: false) }
      ack = call.call(:acknowledge!, keys.first, confirmed: true)
      assert_equal :acknowledged, ack[:receipt_status]
      assert_equal :not_attempted, ack[:delivery_status]
      assert ack[:acknowledged_at]
      travel 1.second do
        assert_equal ack, call.call(:acknowledge!, keys.first, confirmed: true)
        assert_equal ack, call.call(:record!, keys.first)
      end
      assert_equal :pending, call.call(:read, keys.last)[:receipt_status]
      assert_equal run.id, call.call(:read, keys.last).fetch(:event).fetch(:simulation_id)
    end
    @room.participants.find_by!(user: @owner).destroy!
    assert_raises(AiWorkspace::Errors::Unauthorized) { call.call(:read, keys.first) }
    assert_raises(AiWorkspace::Errors::Unauthorized) { call.call(:acknowledge!, keys.last, confirmed: true) }
  end

  test "offline receipt creation and acknowledgement roll back with canonical source or caller" do
    publish
    store = AiWorkspace::DialogueOwnerReceiptStore.new
    first = AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: 1)
    args = {actor: @owner, room: @room, event_key: "dialogue-policy:#{first.id}"}
    assert_no_difference "AiDialogueOwnerReceipt.count" do
      Room.transaction(requires_new: true) do
        publish(expected_revision: 1, mode: "off")
        off = AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: 2)
        store.record!(**args.merge(event_key: "dialogue-policy:#{off.id}"))
        raise ActiveRecord::Rollback
      end
      assert_equal :not_recorded, store.read(**args)[:receipt_status]
    end
    store.record!(**args)
    Room.transaction(requires_new: true) do
      assert_equal :acknowledged, store.acknowledge!(**args, confirmed: true)[:receipt_status]
      raise ActiveRecord::Rollback
    end
    assert_equal :pending, store.read(**args)[:receipt_status]
    assert_raises(ActiveRecord::RecordNotUnique) do
      AiDialogueOwnerReceipt.transaction(requires_new: true) do
        AiDialogueOwnerReceipt.create!(ai_dialogue_policy_revision: first)
      end
    end
    assert_equal 1, AiDialogueOwnerReceipt.count
  end

  test "offline transport trace distinguishes pre-dispatch failure and uncertain acceptance without real delivery" do
    publish
    key = AiWorkspace::DialogueOwnerEventHistory.new.read(actor: @owner, room: @room)
      .mode_changes.first.fetch(:event_key)
    store = AiWorkspace::DialogueOwnerReceiptStore.new
    args = {actor: @owner, room: @room, event_key: key}
    preview = ->(events, **changes) { store.simulate_transport(**args.merge(confirmed: true, events: events).merge(changes)) }
    assert_raises(AiWorkspace::Errors::InvalidSelection) { preview.call([:simulate_dispatch]) }
    pending = store.record!(**args)
    assert_no_difference ["AiDialogueOwnerReceipt.count", "Message.count", "Notification.count",
      "AiUsageReservation.count", "AiDialogueSimulationEvent.count", "AiDialoguePolicyRevision.count"] do
      failed = preview.call([:simulate_pre_dispatch_failure])
      assert_equal :simulated_pre_dispatch_failed, failed[:simulation_state]
      assert failed[:explicit_retry_possible]
      refute failed[:automatic_retry]
      accepted = preview.call([:simulate_pre_dispatch_failure, :explicit_retry, :simulate_dispatch,
        :simulate_transport_acceptance])
      assert_equal :simulated_accepted, accepted[:simulation_state]
      assert_equal 2, accepted[:attempt]
      assert accepted[:terminal]
      assert_equal :not_attempted, accepted[:delivery_status]
      assert_equal pending[:receipt_id], accepted[:receipt_id]
      assert_equal key, accepted[:event_key]
      assert_equal accepted, preview.call([:simulate_pre_dispatch_failure, :explicit_retry,
        :simulate_dispatch, :simulate_transport_acceptance])
      [:simulate_timeout, :simulate_disconnect].each do |event|
        uncertain = preview.call([:simulate_dispatch, event])
        assert_equal :simulated_uncertain, uncertain[:simulation_state]
        assert uncertain[:terminal]
        refute uncertain[:explicit_retry_possible]
        refute uncertain[:automatic_retry]
        assert_equal :not_attempted, uncertain[:delivery_status]
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          preview.call([:simulate_dispatch, event, :explicit_retry])
        end
      end
      rejected = preview.call([:simulate_dispatch, :simulate_definitive_rejection])
      assert_equal :simulated_rejected, rejected[:simulation_state]
      refute rejected[:explicit_retry_possible]
      exhausted = preview.call([:simulate_pre_dispatch_failure, :explicit_retry, :simulate_pre_dispatch_failure])
      assert exhausted[:terminal]
      refute exhausted[:explicit_retry_possible]
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        preview.call([:simulate_pre_dispatch_failure, :explicit_retry, :simulate_pre_dispatch_failure, :explicit_retry])
      end
      assert_equal pending, store.read(**args)
    end
  end

  test "offline transport simulation requires exact current owner pending receipt and rejects invented delivery evidence" do
    publish
    key = AiWorkspace::DialogueOwnerEventHistory.new.read(actor: @owner, room: @room)
      .mode_changes.first.fetch(:event_key)
    store = AiWorkspace::DialogueOwnerReceiptStore.new
    args = {actor: @owner, room: @room, event_key: key}
    store.record!(**args)
    preview = ->(events, **changes) { store.simulate_transport(**args.merge(confirmed: true, events: events).merge(changes)) }
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count", "AiDialogueOwnerReceipt.count"] do
      [[], [:delivered], ["simulate_dispatch"], [:simulate_transport_acceptance],
        [:simulate_dispatch, :simulate_transport_acceptance, :simulate_dispatch],
        [:simulate_dispatch] * 6, {status: "delivered"}].each do |events|
        assert_raises(AiWorkspace::Errors::InvalidSelection) { preview.call(events) }
      end
      assert_raises(AiWorkspace::Errors::InvalidSelection) { preview.call([:simulate_dispatch], confirmed: false) }
      assert_raises(AiWorkspace::Errors::Unauthorized) { preview.call([:simulate_dispatch], actor: @peer) }
      store.acknowledge!(**args, confirmed: true)
      assert_raises(AiWorkspace::Errors::InvalidSelection) { preview.call([:simulate_dispatch]) }
      assert_equal :acknowledged, store.read(**args)[:receipt_status]
      assert_equal :not_attempted, store.read(**args)[:delivery_status]
      @room.participants.find_by!(user: @owner).destroy!
      assert_raises(AiWorkspace::Errors::Unauthorized) { preview.call([:simulate_dispatch]) }
    end
  end

  test "durable offline transport journal resumes exact sequence and retains uncertainty without automatic retry" do
    publish
    key = AiWorkspace::DialogueOwnerEventHistory.new.read(actor: @owner, room: @room)
      .mode_changes.first.fetch(:event_key)
    args = {actor: @owner, room: @room, event_key: key}
    receipts = AiWorkspace::DialogueOwnerReceiptStore.new
    journal = AiWorkspace::DialogueOwnerTransportJournal.new
    append = ->(sequence, event, **changes) { journal.append!(**args.merge(expected_sequence: sequence,
      event: event, confirmed: true).merge(changes)) }
    assert_raises(AiWorkspace::Errors::InvalidSelection) { journal.read(**args) }
    original = receipts.record!(**args)
    assert_equal :ready, journal.read(**args)[:simulation_state]
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialogueOwnerReceipt.count", "AiDialogueSimulationEvent.count"] do
      assert_difference "AiDialogueOwnerTransportEvent.count", 2 do
        first = append.call(0, :simulate_dispatch)
        assert_equal :simulated_in_flight, first[:simulation_state]
        assert_equal first, AiWorkspace::DialogueOwnerTransportJournal.new.read(**args)
        assert_raises(AiWorkspace::DialogueOwnerTransportJournal::Conflict) { append.call(0, :simulate_dispatch) }
        # Recovery is explicit synthetic disconnect classification, not a
        # claim about actual network behavior or proof of non-delivery.
        uncertain = append.call(1, :simulate_disconnect)
        assert_equal :simulated_uncertain, uncertain[:simulation_state]
        assert_equal 2, uncertain[:sequence]
        assert_equal :not_attempted, uncertain[:delivery_status]
        assert uncertain[:terminal]
        refute uncertain[:automatic_retry]
        refute uncertain[:explicit_retry_possible]
        assert_equal uncertain, AiWorkspace::DialogueOwnerTransportJournal.new.read(**args)
        assert_raises(AiWorkspace::Errors::InvalidSelection) { append.call(2, :explicit_retry) }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { append.call(2, :simulate_transport_acceptance) }
      end
      assert_equal original, receipts.read(**args)
      receipts.acknowledge!(**args, confirmed: true)
      assert_equal :simulated_uncertain, journal.read(**args)[:simulation_state]
      assert_raises(AiWorkspace::Errors::InvalidSelection) { append.call(2, :simulate_dispatch) }
      assert_raises(AiWorkspace::Errors::Unauthorized) { journal.read(**args.merge(actor: @peer)) }
      @room.participants.find_by!(user: @owner).destroy!
      assert_raises(AiWorkspace::Errors::Unauthorized) { journal.read(**args) }
    end
  end

  test "durable offline transport retry is explicit bounded and transactional" do
    publish
    key = AiWorkspace::DialogueOwnerEventHistory.new.read(actor: @owner, room: @room)
      .mode_changes.first.fetch(:event_key)
    args = {actor: @owner, room: @room, event_key: key}
    receipt = AiWorkspace::DialogueOwnerReceiptStore.new.record!(**args)
    journal = AiWorkspace::DialogueOwnerTransportJournal.new
    append = ->(sequence, event, **changes) { journal.append!(**args.merge(expected_sequence: sequence,
      event: event, confirmed: true).merge(changes)) }
    assert_raises(AiWorkspace::Errors::InvalidSelection) { append.call(0, :simulate_dispatch, confirmed: false) }
    assert_no_difference "AiDialogueOwnerTransportEvent.count" do
      Room.transaction(requires_new: true) do
        append.call(0, :simulate_pre_dispatch_failure)
        raise ActiveRecord::Rollback
      end
      assert_equal 0, journal.read(**args)[:sequence]
      assert_raises(AiWorkspace::Errors::InvalidSelection) { append.call(0, :delivered) }
    end
    failed = append.call(0, :simulate_pre_dispatch_failure)
    assert failed[:explicit_retry_possible]
    assert_equal 2, append.call(1, :explicit_retry)[:attempt]
    append.call(2, :simulate_dispatch)
    accepted = append.call(3, :simulate_transport_acceptance)
    assert_equal :simulated_accepted, accepted[:simulation_state]
    assert_equal :not_attempted, accepted[:delivery_status]
    assert accepted[:terminal]
    assert_equal 4, AiDialogueOwnerTransportEvent.count
    assert_raises(ActiveRecord::ReadOnlyRecord) { AiDialogueOwnerTransportEvent.first.update!(event: "simulate_timeout") }
    assert_raises(ActiveRecord::RecordNotUnique) do
      AiDialogueOwnerTransportEvent.transaction(requires_new: true) do
        AiDialogueOwnerTransportEvent.create!(ai_dialogue_owner_receipt_id: receipt.fetch(:receipt_id),
          sequence: 1, event: "simulate_dispatch")
      end
    end
    assert_equal accepted, journal.read(**args)
  end

  test "offline owner inbox reads and prepares bounded pages without inventing auto-send events or delivery" do
    policy = publish(mode: "auto_limited")
    consent
    advance_simulation(start_simulation(policy, inbound), :escalate, reason: "missing_required_fact")
    publish(expected_revision: 1, mode: "auto_limited")
    publish(expected_revision: 2, mode: "off")
    # An AI-assisted message can be deliberately sent by its human owner.
    # Its origin alone does not establish an unattended committed output.
    @room.messages.create!(user: @owner, ai_assisted: true, origin: "ai_generated",
      body: "I will review the redacted staging reproduction. No price or production change is approved.")
    inbox = AiWorkspace::DialogueOwnerNotificationInbox.new
    args = {actor: @owner, room: @room}
    first = nil
    assert_no_difference ["Message.count", "Notification.count", "AiUsageReservation.count",
      "AiDialoguePolicyRevision.count", "AiDialogueSimulationEvent.count", "AiDialogueOwnerTransportEvent.count"] do
      assert_no_difference "AiDialogueOwnerReceipt.count" do
        initial = inbox.read(**args)
        assert_equal 2, initial[:mode_changes].size
        assert_equal 1, initial[:simulation_events].size
        assert_equal :committed_attribution_required, initial[:auto_send_status]
        refute initial[:actual_delivery_authorized]
        refute initial[:actual_auto_send_authorized]
        assert initial[:mode_changes].all? { |row| row[:receipt][:receipt_status] == :not_recorded && row[:transport].nil? }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { inbox.prepare!(**args, confirmed: false) }
        assert_raises(AiWorkspace::Errors::InvalidSelection) { inbox.read(**args, limit: 21) }
      end
      assert_difference "AiDialogueOwnerReceipt.count", 2 do
        first = inbox.prepare!(**args, limit: 1, confirmed: true)
      end
      assert first[:more_revisions]
      refute first[:more_events]
      assert_equal :pending, first[:mode_changes].first[:receipt][:receipt_status]
      assert_equal :ready, first[:mode_changes].first[:transport][:simulation_state]
      assert_equal :not_attempted, first[:mode_changes].first[:delivery_status]
      assert_no_difference "AiDialogueOwnerReceipt.count" do
        assert_equal first, inbox.prepare!(**args, limit: 1, confirmed: true)
      end
      second = inbox.prepare!(**args, limit: 1, after_revision: first[:next_revision],
        after_event_id: first[:next_event_id], confirmed: true)
      assert_empty second[:mode_changes]
      assert_equal 2, second[:next_revision]
      assert second[:more_revisions]
      assert_empty second[:simulation_events]
      last = inbox.prepare!(**args, limit: 1, after_revision: second[:next_revision],
        after_event_id: second[:next_event_id], confirmed: true)
      assert_equal "off", last[:mode_changes].first[:receipt][:event][:new_mode]
      refute last[:more_revisions]
      assert_equal 3, AiDialogueOwnerReceipt.count
      assert_empty inbox.read(**args.merge(actor: @peer))[:mode_changes]
      assert_empty inbox.read(**args.merge(actor: @peer))[:simulation_events]
    end
    key = first[:mode_changes].first[:receipt][:event][:event_key]
    journal = AiWorkspace::DialogueOwnerTransportJournal.new
    journal.append!(**args, event_key: key, expected_sequence: 0, event: :simulate_dispatch, confirmed: true)
    journal.append!(**args, event_key: key, expected_sequence: 1, event: :simulate_timeout, confirmed: true)
    AiWorkspace::DialogueOwnerReceiptStore.new.acknowledge!(**args, event_key: key, confirmed: true)
    row = inbox.read(**args)[:mode_changes].first
    assert_equal :acknowledged, row[:receipt][:receipt_status]
    assert_equal :simulated_uncertain, row[:transport][:simulation_state]
    assert_equal :not_attempted, row[:delivery_status]
    @room.participants.find_by!(user: @owner).destroy!
    assert_raises(AiWorkspace::Errors::Unauthorized) { inbox.read(**args) }
    assert_raises(AiWorkspace::Errors::Unauthorized) { inbox.prepare!(**args, confirmed: true) }
  end

  test "offline inbox preparation rolls back with source and never writes on read" do
    publish
    inbox = AiWorkspace::DialogueOwnerNotificationInbox.new
    args = {actor: @owner, room: @room}
    assert_no_difference ["AiDialogueOwnerReceipt.count", "AiDialoguePolicyRevision.count",
      "AiDialogueOwnerTransportEvent.count", "Message.count", "AiUsageReservation.count", "Notification.count"] do
      Room.transaction(requires_new: true) do
        publish(expected_revision: 1, mode: "off")
        page = inbox.prepare!(**args, confirmed: true)
        assert_equal 2, page[:mode_changes].size
        assert page[:mode_changes].all? { |row| row[:receipt][:receipt_status] == :pending }
        raise ActiveRecord::Rollback
      end
      page = inbox.read(**args)
      assert_equal 1, page[:mode_changes].size
      assert_equal :not_recorded, page[:mode_changes].first[:receipt][:receipt_status]
      assert_nil page[:mode_changes].first[:transport]
    end
  end

  test "product readiness observes the current owner policy and capacity without activation or writes" do
    summary = AiWorkspace::DialogueRoomAutomationSummary.new
    args = {actor: @owner, room: @room}
    observe = -> { summary.observe_readiness(**args) }
    assert_equal :off, observe.call[:status]
    assert_equal :configure_policy, observe.call[:next_step]
    publish(mode: "autonomous", max_spend_ticks: 3_000_000_000)
    assert_equal :request_peer_consent, observe.call[:next_step]
    assert_equal :not_checked, observe.call[:capacity_status]
    grant = consent
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
      "AiDialogueSimulation.count", "AiDialogueSimulationEvent.count", "AiDialogueOwnerReceipt.count",
      "AiDialogueOwnerTransportEvent.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
      observed = observe.call
      assert_equal({status: :checks_observed, blocker: :runtime_unavailable, next_step: :await_runtime,
        configuration_status: :observed, capacity_status: :observed, configured_mode: "autonomous",
        revision: 1, runtime_status: :unavailable, activation_available: false,
        paid_authorized: false, send_authorized: false}, observed)
      assert observed.frozen?
      assert_equal observed, observe.call
      assert_equal :off, summary.observe_readiness(**args.merge(actor: @peer))[:status]
      assert_nil summary.read(**args)[:configured_mode]
    end
    ledger = AiWorkspace::PostgresUsageLedger.new
    hold = ledger.reserve!(actor: @owner, room: @room, request_id: SecureRandom.uuid,
      purpose: "reply_unattended")
    ledger.mark_uncertain!(reservation: hold)
    assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count"] do
      observed = observe.call
      assert_equal :outstanding_usage, observed[:blocker]
      assert_equal :reconcile_usage, observed[:next_step]
      assert_equal :observed, observed[:configuration_status]
      assert_equal :blocked, observed[:capacity_status]
      refute observed[:activation_available]
      refute observed[:paid_authorized]
      refute observed[:send_authorized]
    end
    consent(granted: false, expected_event_id: grant)
    assert_equal :automation_consent_required, observe.call[:blocker]
    assert_equal :not_checked, observe.call[:capacity_status]
    @room.participants.find_by!(user: @owner).destroy!
    denied = observe.call
    assert_equal :permission_required, denied[:blocker]
    assert_nil denied[:configured_mode]
    assert_nil denied[:revision]
    assert_equal :none, denied[:next_step]
  end

  test "product readiness allowlists blockers and fails closed on unknown or inconsistent observations" do
    summary = AiWorkspace::DialogueRoomAutomationSummary.new
    args = {actor: @owner, room: @room}
    known = {
      policy_dependencies_changed: [:review_configuration, :blocked, :not_checked],
      configuration_required: [:review_configuration, :blocked, :not_checked],
      script_required: [:review_configuration, :blocked, :not_checked],
      automation_consent_required: [:request_peer_consent, :blocked, :not_checked],
      configuration_dependencies_changed: [:review_configuration, :blocked, :not_checked],
      outside_working_hours: [:wait_for_working_hours, :blocked, :not_checked],
      outstanding_usage: [:reconcile_usage, :observed, :blocked],
      turn_limit_reached: [:review_dialogue_limits, :observed, :blocked],
      spend_limit_reached: [:review_dialogue_limits, :observed, :blocked],
      cooldown_active: [:wait_for_cooldown, :observed, :blocked],
      shared_budget_unavailable: [:review_shared_capacity, :observed, :blocked]
    }
    project = ->(status, reason, mode = "auto_limited", revision = 1) do
      observation = AiWorkspace::DialoguePolicyStore::ConfigurationReadiness.new(
        status: status, reason: reason, mode: mode, revision: revision).freeze
      @store.stub(:observe_financial_readiness, observation) do
        AiWorkspace::DialoguePolicyStore.stub(:new, @store) { summary.observe_readiness(**args) }
      end
    end
    known.each do |reason, expected|
      result = project.call(:blocked, reason)
      assert_equal :blocked, result[:status]
      assert_equal reason, result[:blocker]
      assert_equal expected, result.values_at(:next_step, :configuration_status, :capacity_status)
      assert_equal [false, false, false], result.values_at(:activation_available, :paid_authorized, :send_authorized)
    end
    [:permission_required, :scope_mismatch, :configuration_unavailable, :usage_unavailable, :unexpected].each do |reason|
      result = project.call(:blocked, reason)
      assert_nil result[:configured_mode]
      assert_nil result[:revision]
      assert_equal :unavailable, result[:runtime_status]
      assert_equal [false, false, false], result.values_at(:activation_available, :paid_authorized, :send_authorized)
      expected = case reason
      when :scope_mismatch then :permission_required
      when :unexpected then :readiness_unavailable
      else reason
      end
      assert_equal expected, result[:blocker]
    end
    [project.call(:capacity_observed, :unexpected), project.call(:capacity_observed,
      :event_and_runtime_checks_required, "off", 0), project.call(:unexpected, :event_and_runtime_checks_required),
      project.call(:blocked, :shared_budget_unavailable, nil, nil)].each do |result|
      assert_equal :readiness_unavailable, result[:blocker]
      assert_equal :blocked, result[:status]
      assert_nil result[:configured_mode]
      assert_nil result[:revision]
      assert_equal [false, false, false], result.values_at(:activation_available, :paid_authorized, :send_authorized)
    end
  end

  test "product publication never promotes a legacy or offline revision or reuses its peer grant" do
    summary = AiWorkspace::DialogueRoomAutomationSummary.new
    args = {actor: @owner, room: @room}
    observe = -> { summary.observe_product_readiness(**args) }
    initial = observe.call
    assert_equal :product_setup_required, initial[:blocker]
    assert_nil initial[:revision]
    legacy = AiDialoguePolicyRevision.create!(room: @room, user: @owner, revision: 1, mode: "off")
    assert_equal "unclassified", legacy.publication_origin
    assert_equal initial, observe.call
    publish(expected_revision: 1, mode: "autonomous")
    old_row = AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: 2)
    assert_equal "offline", old_row.publication_origin
    old_grant = consent(expected_revision: 2)
    assert_equal initial, observe.call
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      @store.publish_product_setup!(**policy_attributes.merge(confirmed: false))
    end
    assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) do
      @store.publish_product_setup!(**policy_attributes.merge(expected_revision: 2))
    end
    assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count",
      "AiDialogueSimulation.count", "AiDialogueConsentEvent.count"] do
      product = @store.publish_product_setup!(**policy_attributes.merge(mode: "auto_limited"))
      assert_equal 3, product.revision
      row = AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: 3)
      assert_equal "product_setup", row.publication_origin
      assert row.readonly?
      assert_equal "unclassified", legacy.reload.publication_origin
      assert_equal "offline", old_row.reload.publication_origin
      assert_equal old_grant, old_row.ai_dialogue_consent_events.last.id
      assert_empty row.ai_dialogue_consent_events
      assert_equal :automation_consent_required, observe.call[:blocker]
      assert_equal 3, observe.call[:revision]
      assert_equal [false, false, false], observe.call.values_at(:activation_available, :paid_authorized, :send_authorized)
      assert_raises(AiWorkspace::Errors::Unauthorized) { publish(expected_revision: 3, mode: "off") }
      assert_raises(AiWorkspace::Errors::Unauthorized) { consent(expected_revision: 3) }
      assert_raises(AiWorkspace::Errors::Unauthorized) { @store.read(**args) }
      denied = @store.check_current(**args, source_message_id: 1, expected_revision: 3)
      assert_equal :product_runtime_unavailable, denied.reason
      assert_nil denied.policy_revision
      assert_nil summary.read(**args)[:configured_mode]
      assert_equal initial, summary.observe_product_readiness(**args.merge(actor: @peer))
    end
    assert_equal 3, AiDialoguePolicyRevision.where(room: @room, user: @owner).count
  end

  test "product peer decision is exact and separate from offline execution and future activation" do
    summary = AiWorkspace::DialogueRoomAutomationSummary.new
    args = {actor: @owner, room: @room}
    @store.publish_product_setup!(**policy_attributes.merge(max_spend_ticks: 3_000_000_000))
    peer_args = {actor: @peer, room: @room, owner_id: @owner.id, expected_revision: 1,
      expected_event_id: nil, granted: true, confirmed: true}
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      @store.record_product_peer_consent!(**peer_args.merge(actor: @owner))
    end
    assert_raises(AiWorkspace::Errors::Unauthorized) { consent }
    grant = @store.record_product_peer_consent!(**peer_args)
    assert_no_difference ["AiUsageReservation.count", "Message.count", "Notification.count",
      "AiDialogueSimulation.count", "AiDialogueConsentEvent.count", "AiDialoguePolicyRevision.count"] do
      result = summary.observe_product_readiness(**args)
      assert_equal :checks_observed, result[:status]
      assert_equal :runtime_unavailable, result[:blocker]
      assert_equal [false, false, false], result.values_at(:activation_available, :paid_authorized, :send_authorized)
      with_offline_scope(grant: grant) do
        assert_nil AiWorkspace::DialogueOfflineScope.current_policy(AiWorkspace::DialogueOfflineScope.current, @owner, @room)
        assert_nil summary.read(**args)[:configured_mode]
      end
    end
    @store.record_product_peer_consent!(**peer_args.merge(expected_event_id: grant, granted: false))
    assert_equal :automation_consent_required, summary.observe_product_readiness(**args)[:blocker]
    @store.publish_product_setup!(**policy_attributes.merge(expected_revision: 1, mode: "off"))
    assert_equal :off, summary.observe_product_readiness(**args)[:status]
    assert_raises(AiWorkspace::DialoguePolicyStore::Conflict) { @store.record_product_peer_consent!(**peer_args) }
    @room.participants.find_by!(user: @owner).destroy!
    denied = summary.observe_product_readiness(**args)
    assert_equal :permission_required, denied[:blocker]
    assert_nil denied[:revision]
  end

  test "product setup reload and peer review are separate read-only projections of exact current terms" do
    owner_args = {actor: @owner, room: @room}
    peer_args = {actor: @peer, room: @room}
    assert_equal :not_configured, @store.read_product_setup(**owner_args)[:status]
    assert_equal :not_configured, @store.review_product_peer(**peer_args)[:status]
    publish
    consent
    assert_equal 0, @store.read_product_setup(**owner_args)[:revision]
    assert_equal 0, @store.review_product_peer(**peer_args)[:revision]
    @store.publish_product_setup!(**policy_attributes.merge(mode: "auto_limited"))
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
      "AiDialogueSimulation.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
      owner = AiWorkspace::DialoguePolicyStore.new.read_product_setup(**owner_args)
      peer = AiWorkspace::DialoguePolicyStore.new.review_product_peer(**peer_args)
      assert_equal :configured, owner[:status]
      assert_equal :configured, peer[:status]
      assert_equal 2, owner[:revision]
      assert_equal owner.values_at(:revision, :configured_mode, :schedule, :max_spend_ticks, :max_turns,
        :max_duration_seconds), peer.values_at(:revision, :configured_mode, :schedule, :max_spend_ticks,
        :max_turns, :max_duration_seconds)
      assert_equal 1, owner[:goal_revision]
      assert_equal 0, owner[:knowledge_count]
      assert_equal :pending, peer[:peer_decision]
      assert_nil peer[:expected_event_id]
      assert peer[:grant_available]
      refute peer[:withdraw_available]
      [:goal_revision, :instruction_selected, :knowledge_count, :script, :knowledge_receipt,
        :owner_id, :instruction_revision].each { |key| refute peer.key?(key) }
      [owner, peer].each do |snapshot|
        assert snapshot.frozen?
        assert_equal [false, false, false], snapshot.values_at(:activation_available, :paid_authorized, :send_authorized)
      end
      assert_equal :not_configured, @store.read_product_setup(**peer_args)[:status]
      assert_equal :not_configured, @store.review_product_peer(**owner_args)[:status]
      assert_raises(AiWorkspace::Errors::Unauthorized) { @store.review_product_peer(actor: @peer, room: rooms(:one)) }
    end
  end

  test "product review masks stale terms while preserving exact withdrawal and replacement" do
    owner_args = {actor: @owner, room: @room}
    peer_args = {actor: @peer, room: @room}
    @store.publish_product_setup!(**policy_attributes)
    decision = peer_args.merge(owner_id: @owner.id, expected_revision: 1,
      expected_event_id: nil, granted: true, confirmed: true)
    grant = @store.record_product_peer_consent!(**decision)
    assert @store.review_product_peer(**peer_args)[:withdraw_available]
    AiRoomContextConsent.find_by!(room: @room, user: @peer).revoke!
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueConsentEvent.count",
      "AiUsageReservation.count", "Message.count", "Notification.count"] do
      owner = @store.read_product_setup(**owner_args)
      peer = @store.review_product_peer(**peer_args)
      assert_equal :review_required, owner[:status]
      assert_equal :review_required, peer[:status]
      assert_equal 1, owner[:revision]
      assert_equal 1, peer[:revision]
      refute owner.key?(:goal_revision)
      refute peer.key?(:schedule)
      refute peer[:grant_available]
      assert peer[:withdraw_available]
      assert_equal grant, peer[:expected_event_id]
    end
    @store.record_product_peer_consent!(**decision.merge(expected_event_id: grant, granted: false))
    refute @store.review_product_peer(**peer_args)[:withdraw_available]
    @room.participants.find_by!(user: @peer).destroy!
    assert_raises(AiWorkspace::Errors::Unauthorized) { @store.review_product_peer(**peer_args) }
    @room.participants.create!(user: @peer)
    assert_equal :not_configured, @store.review_product_peer(**peer_args)[:status]
    assert_equal :review_required, @store.read_product_setup(**owner_args)[:status]
    @store.publish_product_setup!(**policy_attributes.merge(expected_revision: 1, mode: "off"))
    assert_equal :off, @store.read_product_setup(**owner_args)[:status]
    assert_equal 0, @store.review_product_peer(**peer_args)[:revision]
  end

  test "room automation presentation is unavailable by default and only shows exact synthetic owner configuration" do
    summary = AiWorkspace::DialogueRoomAutomationSummary.new
    args = {actor: @owner, room: @room}
    assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueOwnerReceipt.count",
      "AiUsageReservation.count", "Message.count", "Notification.count"] do
      baseline = summary.read(**args)
      assert_equal :unavailable, baseline[:runtime_status]
      assert_nil baseline[:configured_mode]
      assert_nil summary.read(**args.merge(room: rooms(:one)))
    end
    publish(mode: "auto_limited")
    grant = consent
    assert_nil summary.read(**args)[:configured_mode]
    with_offline_scope(grant: grant) do
      assert_no_difference ["AiDialoguePolicyRevision.count", "AiDialogueOwnerReceipt.count",
        "AiDialogueOwnerTransportEvent.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
        observed = summary.read(**args)
        assert_equal({runtime_status: :unavailable, configured_mode: "auto_limited",
          revision: 1, origin: :offline_snapshot}, observed)
        assert_nil summary.read(**args.merge(actor: @peer))[:configured_mode]
        refute observed.key?(:script)
        refute observed.key?(:peer_id)
      end
      consent(granted: false, expected_event_id: grant)
      assert_nil summary.read(**args)[:configured_mode]
      @room.participants.find_by!(user: @owner).destroy!
      assert_nil summary.read(**args)
    end
  end
end
