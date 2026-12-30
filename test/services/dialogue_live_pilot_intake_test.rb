# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class DialogueLivePilotIntakeTest < ActiveSupport::TestCase
  Scope = AiWorkspace::DialoguePilotScope
  Store = AiWorkspace::DialoguePolicyStore
  Errors = AiWorkspace::Errors

  setup do
    @old_scope = ENV.delete(Scope::ENV_KEY)
    @old_api_key = ENV.delete("XAI_API_KEY")
    @old_intent = ENV.delete(AiWorkspace::PostgresUsageLedger::LIVE_INTENT_ENV)
    @old_dispatch = ENV.delete(AiWorkspace::DialogueLiveDispatch::ENV_KEY)
    @owner, @customer = users(:one), users(:two)
    @room = Room.create_private_room([@owner, @customer],
      "private_#{[@owner.id, @customer.id].sort.join('_')}")
    [@owner, @customer].each do |actor|
      AiRoomContextConsent.find_or_initialize_by(room: @room, user: actor).grant!
    end
    RoomAiInstructionRevision.create!(room: @room, editor: @owner, revision_number: 1,
      content: "Clarify staging POST /orders quantity validation; no price, deadline, refund or production change is approved.")
    @store = Store.new
  end

  teardown do
    ENV[Scope::ENV_KEY] = @old_scope
    ENV["XAI_API_KEY"] = @old_api_key
    ENV[AiWorkspace::PostgresUsageLedger::LIVE_INTENT_ENV] = @old_intent
    ENV[AiWorkspace::DialogueLiveDispatch::ENV_KEY] = @old_dispatch
    travel_back
  end

  def production(&block)
    Rails.stub(:env, ActiveSupport::StringInquirer.new("production"), &block)
  end

  def scope(epoch = "a" * 32)
    ENV[Scope::ENV_KEY] = "#{@room.id}:#{@owner.id}:#{@customer.id}:#{epoch}"
  end

  def selection(revision: 0)
    {actor: @owner, room: @room, expected_revision: revision,
      preset: "clarify_and_handoff_v1", locale: "en",
      max_spend_ticks: 1_000_000_000, max_turns: 1, max_duration_seconds: 300,
      schedule: AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC",
        windows: (1..7).map { |day| [day, 0, 1440] }),
      goal_source: "room_instructions", use_instruction: true}
  end

  def publish_live(revision: 0)
    args = selection(revision: revision)
    review = @store.review_pilot_preset!(**args)
    assert_equal "auto_limited", review[:configured_mode]
    assert_equal false, review[:paid_authorized]
    assert_equal false, review[:send_authorized]
    @store.apply_pilot_preset!(**args, review_token: review[:review_token], confirmed: true)
  end

  def consent(revision, previous: nil, granted: true)
    @store.record_pilot_peer_consent!(actor: @customer, room: @room, owner_id: @owner.id,
      expected_revision: revision, expected_event_id: previous, granted: granted, confirmed: true)
  end

  def activation(revision, grant, previous: nil, enabled: true)
    @store.set_pilot_intake_activation!(actor: @owner, room: @room, expected_revision: revision,
      expected_consent_event_id: grant, expected_activation_event_id: previous,
      enabled: enabled, confirmed: true)
  end

  def observe_activation
    Store.new.observe_pilot_intake_activation(actor: @owner, room: @room)
  end

  def inbound
    @room.messages.create!(user: @customer,
      body: "The staging POST /orders returns HTTP 422 for zero quantity. Can you confirm the rule? No estimate or deadline is approved.")
  end

  def observe_message(message, revision, activation_id)
    Store.new.observe_pilot_armed_inbound(actor: @owner, room: @room, source_message_id: message.id,
      expected_revision: revision, expected_activation_event_id: activation_id)
  end

  def accept(message, revision, grant, activation_id)
    AiWorkspace::DialogueSimulationJournal.new.accept_pilot_inbound!(actor: @owner, room: @room,
      source_message_id: message.id, expected_revision: revision,
      expected_consent_event_id: grant, expected_activation_event_id: activation_id,
      expected_source_version: message.updated_at.utc.iso8601(6))
  end

  test "configured chat admission binds the ordered roles without granting AI access" do
    previous = ENV.delete(PilotCohortAccess::ENV_KEY)
    expected = [@room.id, @owner.id, @customer.id].join(":")
    production do
      ENV[PilotCohortAccess::ENV_KEY] = expected
      assert_nil Scope.current
      scope
      assert_equal @owner.id, Scope.authorize!(actor: @owner, room: @room, role: :owner).owner_id
      assert_equal @customer.id, Scope.authorize!(actor: @customer, room: @room, role: :customer).customer_id

      ENV[PilotCohortAccess::ENV_KEY] = [@room.id, @customer.id, @owner.id].join(":")
      assert @room.accessible_to?(@owner)
      assert @room.accessible_to?(@customer)
      assert_nil Scope.current
      assert_raises(Errors::Unauthorized) { @store.review_pilot_preset!(**selection) }

      ["", "malformed", "0#{expected}", "9#{expected}"].each do |mismatch|
        ENV[PilotCohortAccess::ENV_KEY] = mismatch
        assert_nil Scope.current
      end
    end
  ensure
    ENV[PilotCohortAccess::ENV_KEY] = previous
  end

  test "default off, exact one DM and roles, distinct signed review and hard bound" do
    preview = @store.review_product_preset!(**selection)
    assert_raises(Errors::Unauthorized) { @store.review_pilot_preset!(**selection) }
    production do
      assert_nil Scope.current
      assert_raises(Errors::Unauthorized) { @store.review_pilot_preset!(**selection) }
      ENV[Scope::ENV_KEY] = "#{@room.id}:#{@owner.id}:#{@owner.id}:#{'a' * 32}"
      assert_nil Scope.current
      scope
      assert_raises(Errors::Unauthorized) do
        @store.review_pilot_preset!(**selection.merge(actor: @customer))
      end
      assert_raises(Errors::Unauthorized) do
        @store.review_pilot_preset!(**selection.merge(room: rooms(:one)))
      end
      assert_raises(Errors::InvalidSelection) do
        @store.review_pilot_preset!(**selection.merge(max_turns: 2))
      end
      assert_no_difference "AiDialoguePolicyRevision.count" do
        assert_raises(Errors::InvalidSelection) do
          @store.apply_pilot_preset!(**selection, review_token: preview[:review_token], confirmed: true)
        end
        live = @store.review_pilot_preset!(**selection)
        assert_raises(Errors::InvalidSelection) do
          @store.apply_product_preset!(**selection, review_token: live[:review_token], confirmed: true)
        end
        scope("b" * 32)
        assert_raises(Store::Conflict) do
          @store.apply_pilot_preset!(**selection, review_token: live[:review_token], confirmed: true)
        end
      end
    end
  end

  test "fresh live revision cannot inherit preview consent or activate without exact customer grant" do
    preview = @store.review_product_preset!(**selection)
    old = @store.apply_product_preset!(**selection, review_token: preview[:review_token], confirmed: true)
    old_grant = @store.record_product_peer_consent!(actor: @customer, room: @room, owner_id: @owner.id,
      expected_revision: old.revision, expected_event_id: nil, granted: true, confirmed: true)
    scope
    production do
      live = publish_live(revision: old.revision)
      assert_equal old.revision + 1, live.revision
      row = AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: live.revision)
      assert row.pilot_live?
      assert_equal "product_setup", row.publication_origin
      assert_equal Scope.current.fingerprint, live.configuration.pilot_scope_fingerprint
      malformed = row.configuration.except("pilot_origin")
      assert_raises(Errors::InvalidSelection) { AiWorkspace::DialogueConfiguration.from_storage(malformed) }
      assert_raises(Errors::InvalidSelection) do
        @store.publish_product_setup!(pilot_scope_fingerprint: Scope.current.fingerprint)
      end
      assert_equal :not_armed, observe_activation.status
      assert_raises(Errors::ConsentRequired) { activation(live.revision, old_grant) }
      assert_raises(Errors::Unauthorized) do
        @store.record_product_peer_consent!(actor: @customer, room: @room, owner_id: @owner.id,
          expected_revision: live.revision, expected_event_id: nil, granted: true, confirmed: true)
      end
      terms = @store.review_pilot_peer(actor: @customer, room: @room)
      assert_equal "auto_limited", terms[:configured_mode]
      assert terms[:grant_available]
      grant = consent(live.revision)
      assert_no_difference ["AiDialogueSimulation.count", "AiUsageReservation.count", "Message.count", "AiDialoguePaidGrantEvent.count"] do
        first = activation(live.revision, grant)
        assert_equal [:armed, first, grant], [observe_activation.status,
          observe_activation.activation_event_id, observe_activation.consent_event_id]
        refute observe_activation.paid_authorized?
        refute observe_activation.send_authorized?
        assert_raises(Store::Conflict) { activation(live.revision, grant, previous: first) }
        assert_raises(Errors::Unauthorized) { @store.set_product_intake_activation!(
          actor: @owner, room: @room, expected_revision: live.revision, expected_consent_event_id: grant,
          expected_activation_event_id: first, enabled: false, confirmed: true) }
      end
    end
  end

  test "ordinary human source atomically journals once only after live activation; no provider or send grant" do
    scope
    production do
      live = publish_live
      grant = consent(live.revision)
      travel 2.seconds
      before_activation = nil
      assert_no_difference "AiDialogueSimulation.count" do
        before_activation = inbound
      end
      travel 2.seconds
      armed = activation(live.revision, grant)
      assert_equal :event_before_activation, observe_message(before_activation, live.revision, armed).reason
      travel 2.seconds
      assert_no_difference ["Message.count", "AiDialogueSimulation.count", "AiDialogueSimulationEvent.count", "Notification.count"] do
        Message.transaction(requires_new: true) do
          inbound
          raise ActiveRecord::Rollback
        end
      end
      source = nil
      assert_difference({"AiDialogueSimulation.count" => 1, "AiDialogueSimulationEvent.count" => 2, "Message.count" => 1}) do
        assert_no_difference ["AiUsageReservation.count", "AiDialoguePaidGrantEvent.count",
          "AiDialogueOwnerReceipt.count", "AiDialogueOwnerTransportEvent.count"] do
          source = inbound
        end
      end
      run = AiDialogueSimulation.find_by!(source_message_id: source.id)
      assert_equal [armed, grant, source.updated_at.utc.iso8601(6)], [run.activation_event_id, run.consent_event_id, run.source_version]
      assert_equal %w[eligible queue_planned], run.ai_dialogue_simulation_events.order(:sequence).pluck(:state)
      assert_no_difference ["AiDialogueSimulation.count", "AiDialogueSimulationEvent.count", "AiUsageReservation.count"] do
        result = accept(source, live.revision, grant, armed)
        assert_equal :duplicate, result.status
        refute result.paid_authorized?
        refute result.send_authorized?
        assert_raises(Errors::Unauthorized) do
          AiWorkspace::DialogueProductWorker.new.run_batch!(actor: @owner, room: @room)
        end
      end
      source.update_columns(body: "Correction: the staging result has not been confirmed.", updated_at: Time.current + 1.second)
      assert_raises(Errors::InvalidSelection) { accept(source.reload, live.revision, grant, armed) }
      travel 2.seconds
      assert_no_difference "AiDialogueSimulation.count" do
        @room.messages.create!(user: @customer, body: "AI-assisted staging summary; no quote is approved.",
          ai_assisted: true, origin: "ai_generated")
      end
      assert_equal :armed, observe_activation.status
      assert_no_difference "AiDialogueSimulation.count" do
        @room.messages.create!(user: @owner, body: "I will inspect the redacted staging request manually; no fix is promised.")
      end
      assert_equal :paused, observe_activation.status
      assert_no_difference "AiDialogueSimulation.count" do
        inbound
      end
    end
  end

  test "scope kill, epoch change, revocation and pause fail closed without touching old queue or ledger" do
    scope
    production do
      live = publish_live
      grant = consent(live.revision)
      armed = activation(live.revision, grant)
      travel 2.seconds
      source = inbound
      ENV.delete(Scope::ENV_KEY)
      assert_equal :blocked, observe_activation.status
      assert_raises(Errors::InvalidSelection) { accept(source, live.revision, grant, armed) }
      assert_no_difference "AiDialogueSimulation.count" do
        inbound
      end
      pause = activation(live.revision, grant, previous: armed, enabled: false)
      withdrawn = consent(live.revision, previous: grant, granted: false)
      assert AiDialogueIntakeActivationEvent.find(pause).persisted?
      refute AiDialogueConsentEvent.find(withdrawn).granted?
      scope("b" * 32)
      assert_equal :pilot_scope_changed, observe_activation.reason
      assert_raises(Errors::Unauthorized) { consent(live.revision, previous: withdrawn) }
      assert_raises(Errors::Unauthorized) { activation(live.revision, grant, previous: pause) }
      next_policy = publish_live(revision: live.revision)
      assert_equal :not_armed, observe_activation.status
      assert_equal live.revision + 1, next_policy.revision
      assert_no_difference ["AiDialogueSimulation.count", "AiUsageReservation.count", "AiDialoguePaidGrantEvent.count"] do
        inbound
      end
    end
  end

  # Synthetic persisted metadata, constructed locally without transport.
  # The production guard runs against the isolated test DB only.
  def pilot_profile(origin: "live_api")
    verifier = AiWorkspace::XaiAccountProfileVerifier
    ENV["XAI_API_KEY"] = "xai-pilot-test-never-real"
    prices = verifier::PRICE_FIELDS.to_h { |field| [field, 1] }.merge("unit" => "usd_cents_per_100m_tokens")
    catalog = {model_catalog_id: "grok-4.3", model_aliases: ["grok-4.3-latest"],
      model_fingerprint: "synthetic-pilot-model", model_input_modalities: ["text"],
      model_output_modalities: ["text"], model_pricing: prices}
    identity = {provider: "xai", model: "grok-4.3", verification_origin: origin,
      credential_fingerprint: verifier.credential_fingerprint(ENV.fetch("XAI_API_KEY")),
      provider_api_key_id: "synthetic-key", provider_user_id: "synthetic-user",
      provider_team_id: "synthetic-team", zdr_status: "zdr",
      api_key_acls: ["api-key:model:grok-4.3", "api-key:endpoint:*"],
      model_catalog_fingerprint: verifier.model_catalog_fingerprint_for(**catalog),
      verified_at: Time.current, expires_at: Time.current + 5.minutes}
    AiDialogueProviderProfile.create!(**identity, **catalog,
      profile_fingerprint: verifier.profile_fingerprint_for(**identity))
  end

  # Synthetic attestation; no external payment, actual provider or Send.
  def activate_paid_period(**overrides)
    AiWorkspace::DialoguePaidPeriod.new.activate!(**{
      actor: @owner, room: @room, payment_reference_sha256: "a" * 64,
      evidence_sha256: "b" * 64, amount_minor: 100, currency: "USD",
      paid_at: Time.current - 1.minute, expires_at: Time.current + 1.day,
      max_total_ticks: 1_000_000_000, max_turns: 1,
      confirmation: AiWorkspace::DialoguePaidPeriod::CONFIRMATION
    }.merge(overrides))
  end

  def live_grant_args(policy, armed, profile, with_period: true)
    if with_period && Rails.env.production? && Scope.current && !AiDialoguePaidPeriod.exists?(owner_id: @owner.id)
      activate_paid_period
    end
    {actor: @owner, room: @room, expected_revision: policy.revision,
      expected_activation_event_id: armed, expected_event_id: nil,
      expected_profile_fingerprint: profile.profile_fingerprint,
      max_total_ticks: 1_000_000_000, max_request_ticks: 1_000_000_000, max_turns: 1,
      expires_at: Time.current + 2.minutes, confirmed: true}
  end

  test "live paid decision is bounded, immutable, one per revision and withdrawable after kill switch" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    service = AiWorkspace::DialogueLivePaidGrant.new
    profile = pilot_profile
    assert profile.integrity_valid?
    production do
      live = publish_live
      peer = consent(live.revision)
      armed = activation(live.revision, peer)
      args = live_grant_args(live, armed, profile)
      assert_equal :not_recorded, service.observe(actor: @owner, room: @room)[:status]
      recorded = nil
      assert_difference "AiDialoguePaidGrantEvent.count", 1 do
        assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulation.count", "Message.count",
          "AiDialogueOwnerTransportEvent.count"] do
          recorded = service.grant!(**args)
        end
      end
      assert_equal :recorded, recorded[:status]
      refute recorded[:paid_authorized]
      refute recorded[:send_authorized]
      event = AiDialoguePaidGrantEvent.find(recorded[:event_id])
      assert event.readonly?
      policy_id = AiDialoguePolicyRevision.find_by!(room: @room, user: @owner, revision: live.revision).id
      assert_equal ["live_pilot", policy_id, armed, profile.profile_fingerprint],
        [event.origin, event.ai_dialogue_policy_revision_id, event.activation_event_id, event.profile_fingerprint]
      assert_raises(ActiveRecord::ReadOnlyRecord) { event.update!(max_turns: 2) }
      # The database still rejects any unrecognized paid origin, even if
      # a caller bypasses model validation via an insert.
      assert_no_difference "AiDialoguePaidGrantEvent.count" do
        assert_raises(ActiveRecord::StatementInvalid) do
          AiDialoguePaidGrantEvent.transaction(requires_new: true) do
            attrs = event.attributes.except("id", "created_at", "updated_at")
            AiDialoguePaidGrantEvent.insert_all!([attrs.merge("origin" => "untrusted", "previous_event_id" => event.id)])
          end
        end
      end
      observed = AiWorkspace::DialogueLivePaidGrant.new.observe(actor: @owner, room: @room)
      assert_equal :current, observed[:status]
      assert_equal recorded[:fingerprint], observed[:fingerprint]
      refute observed[:paid_authorized]
      refute observed[:send_authorized]
      assert_no_difference "AiDialoguePaidGrantEvent.count" do
        assert_raises(Store::Conflict) { service.grant!(**args) }
        assert_raises(Errors::Unauthorized) { service.revoke!(actor: @customer, room: @room,
          expected_event_id: event.id, confirmed: true) }
      end
      ENV.delete(Scope::ENV_KEY)
      assert_equal :unavailable, service.observe(actor: @owner, room: @room)[:status]
      revoked = nil
      assert_difference "AiDialoguePaidGrantEvent.count", 1 do
        assert_no_difference ["AiUsageReservation.count", "Message.count"] do
          revoked = service.revoke!(actor: @owner, room: @room, expected_event_id: event.id, confirmed: true)
        end
      end
      assert_equal :revoked, revoked[:status]
      refute AiDialoguePaidGrantEvent.find(revoked[:event_id]).granted?
      assert_equal event.id, AiDialoguePaidGrantEvent.find(revoked[:event_id]).previous_event_id
      scope
      assert_equal :revoked, service.observe(actor: @owner, room: @room)[:status]
      assert_raises(Store::Conflict) { service.grant!(**args) }
      assert_raises(Store::Conflict) { service.revoke!(actor: @owner, room: @room,
        expected_event_id: event.id, confirmed: true) }
    end
  end

  test "live grant rejects test profile, disabled scope, stale confirmation and invalid bounds without writes" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    service = AiWorkspace::DialogueLivePaidGrant.new
    fixture = pilot_profile(origin: "test_fixture")
    production do
      live = publish_live
      peer = consent(live.revision)
      armed = activation(live.revision, peer)
      args = live_grant_args(live, armed, fixture)
      assert_no_difference ["AiDialoguePaidGrantEvent.count", "AiUsageReservation.count", "Message.count"] do
        assert_raises(Errors::ConsentRequired) { service.grant!(**args) }
        profile = pilot_profile
        args = live_grant_args(live, armed, profile)
        assert_raises(Errors::Unauthorized) { service.grant!(**args.merge(actor: @customer)) }
        assert_raises(Errors::InvalidSelection) { service.grant!(**args.merge(confirmed: false)) }
        assert_raises(Store::Conflict) { service.grant!(**args.merge(expected_revision: live.revision + 1)) }
        assert_raises(Errors::ConsentRequired) { service.grant!(**args.merge(expected_activation_event_id: armed + 1)) }
        assert_raises(Errors::ConsentRequired) { service.grant!(**args.merge(expected_profile_fingerprint: "0" * 64)) }
        assert_raises(Errors::InvalidSelection) { service.grant!(**args.merge(max_total_ticks: 2_000_000_000)) }
        assert_raises(Errors::InvalidSelection) { service.grant!(**args.merge(max_request_ticks: 1)) }
        assert_raises(Errors::InvalidSelection) { service.grant!(**args.merge(max_turns: 2)) }
        assert_raises(Errors::InvalidSelection) { service.grant!(**args.merge(expires_at: Time.current + 6.minutes)) }
        ENV.delete(Scope::ENV_KEY)
        assert_raises(Errors::Unauthorized) { service.grant!(**args) }
        scope
        activation(live.revision, peer, previous: armed, enabled: false)
        assert_raises(Errors::ConsentRequired) { service.grant!(**args) }
      end
    end
    assert_raises(Errors::Unauthorized) { service.grant!(**live_grant_args(
      AiDialoguePolicyRevision.where(room: @room, user: @owner).last, 1, fixture)) }
  end

  test "live paid decision fails closed on profile rotation, consent drift and expiry" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    profile = pilot_profile
    service = AiWorkspace::DialogueLivePaidGrant.new
    production do
      live = publish_live
      peer = consent(live.revision)
      armed = activation(live.revision, peer)
      args = live_grant_args(live, armed, profile)
      service.grant!(**args)
      assert_no_difference ["AiDialoguePaidGrantEvent.count", "AiUsageReservation.count", "Message.count"] do
        ENV["XAI_API_KEY"] = "xai-pilot-test-rotated"
        assert_equal :profile_unavailable, service.observe(actor: @owner, room: @room)[:status]
        ENV["XAI_API_KEY"] = "xai-pilot-test-never-real"
        assert_equal :current, service.observe(actor: @owner, room: @room)[:status]
        consent(live.revision, previous: peer, granted: false)
        assert_equal :stale, service.observe(actor: @owner, room: @room)[:status]
        travel 2.minutes
        assert_equal :expired, service.observe(actor: @owner, room: @room)[:status]
      end
    end
  end

  def live_claim
    AiWorkspace::PostgresUsageLedger.new.claim_next_pilot_attempt!(actor: @owner, room: @room)
  end

  def prepared_live_hold
    live = publish_live
    peer = consent(live.revision)
    armed = activation(live.revision, peer)
    profile = pilot_profile
    grant = AiWorkspace::DialogueLivePaidGrant.new.grant!(**live_grant_args(live, armed, profile))
    travel 2.seconds
    source = inbound
    travel 3.seconds
    claimed = live_claim
    assert_equal :claimed, claimed[:status]
    [AiUsageReservation.find(claimed.fetch(:reservation_id)), source, grant, live, peer, armed]
  end

  def live_intent(**overrides)
    AiWorkspace::PostgresUsageLedger.new.record_live_pilot_dispatch_intent!(
      **{actor: @owner, room: @room, confirmed: true}.merge(overrides))
  end

  test "live intent binds exact selected source and quarantines once without network or Send" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    production do
      hold, source = prepared_live_hold
      assert_raises(Errors::Unauthorized) { live_intent }
      ENV[AiWorkspace::PostgresUsageLedger::LIVE_INTENT_ENV] = "1"
      assert_raises(Errors::Unauthorized) { live_intent(confirmed: false) }
      assert_raises(Errors::Unauthorized) { live_intent(actor: @customer) }
      observed = AiWorkspace::DialogueEvidenceObservation.new.observe_next_live_request!(actor: @owner, room: @room)
      assert_equal hold.id, observed[:reservation_id]
      assert_match(/\A[0-9a-f]{64}\z/, observed[:request_hmac])
      assert_match(/\A[0-9a-f]{64}\z/, observed[:evidence_fingerprint])
      assert_equal observed, AiWorkspace::DialogueEvidenceObservation.new.observe_next_live_request!(actor: @owner, room: @room)
      observer = AiWorkspace::DialogueEvidenceObservation.new
      wire = observer.prepare_next_live_request!(actor: @owner, room: @room)
      assert_equal observed, wire.metadata
      refute_includes wire.inspect, source.body
      assert_raises(Errors::BudgetExceeded) { live_intent(expected_request_hmac: "0" * 64) }
      assert_nil hold.reload.live_dispatch_intent_at
      assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count", "Message.count",
        "AiDialogueOwnerTransportEvent.count", "AiDialogueOwnerReceipt.count"] do
        receipt = live_intent
        assert_equal :live_intent_recorded, receipt[:status]
        refute receipt[:provider_called]
        refute receipt[:paid_authorized]
        refute receipt[:send_authorized]
        refute receipt[:retry_authorized]
        assert_raises(Errors::BudgetExceeded) { live_intent }
        assert_equal :blocked, live_claim[:status]
      end
      hold.reload
      assert_equal "uncertain", hold.state
      assert_equal hold.uncertain_at, hold.live_dispatch_intent_at
      assert_equal observed[:request_hmac], hold.live_dispatch_request_hmac
      assert_equal observed[:evidence_fingerprint], hold.live_dispatch_evidence_fingerprint
      assert_nil hold.product_test_dispatch_intent_at
      assert_nil hold.actual_ticks
      assert_equal hold.reserved_ticks, hold.allocated_ticks
      assert_equal "generation_planned", states(AiDialogueSimulation.find_by!(source_message_id: source.id)).last
      refute hold.update(live_dispatch_request_hmac: "a" * 64)
      assert_equal observed[:request_hmac], hold.reload.live_dispatch_request_hmac
      intended = observer.prepare_next_live_request!(actor: @owner, room: @room, intent: true)
      assert_equal wire.body, intended.body
      assert_equal wire.metadata, intended.metadata
      assert_nil observer.prepare_next_live_request!(actor: @owner, room: @room)
    end
    assert_raises(Errors::Unauthorized) { live_intent }
  end

  test "live intent refuses changed source and revoked authorization without releasing hold" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    ENV[AiWorkspace::PostgresUsageLedger::LIVE_INTENT_ENV] = "1"
    production do
      hold, source, grant = prepared_live_hold
      travel 1.second
      source.update_columns(body: "Correction: the staging response is not verified.", updated_at: Time.current)
      assert_raises(Errors::BudgetExceeded) { live_intent }
      AiWorkspace::DialogueLivePaidGrant.new.revoke!(actor: @owner, room: @room,
        expected_event_id: grant[:event_id], confirmed: true)
      assert_raises(Errors::BudgetExceeded) { live_intent }
      assert_equal "reserved", hold.reload.state
      assert_nil hold.live_dispatch_intent_at
      assert_equal hold.reserved_ticks, hold.allocated_ticks
    end
  end

  test "live intent outer rollback preserves exact reserved hold and no marker" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    ENV[AiWorkspace::PostgresUsageLedger::LIVE_INTENT_ENV] = "1"
    production do
      hold, _source, _grant, live, peer, armed = prepared_live_hold
      ActiveRecord::Base.transaction(requires_new: true) do
        assert_equal :live_intent_recorded, live_intent[:status]
        assert_equal "uncertain", hold.reload.state
        raise ActiveRecord::Rollback
      end
      assert_equal "reserved", hold.reload.state
      assert_nil hold.live_dispatch_intent_at
      assert_nil hold.live_dispatch_request_hmac
      assert_nil hold.live_dispatch_evidence_fingerprint
      activation(live.revision, peer, previous: armed, enabled: false)
      assert_raises(Errors::BudgetExceeded) { live_intent }
      assert_equal hold.reserved_ticks, hold.reload.allocated_ticks
    end
  end

  test "intended wire reconstruction refuses stale authorization and cannot be resumed" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    ENV[AiWorkspace::PostgresUsageLedger::LIVE_INTENT_ENV] = "1"
    production do
      hold, _source, grant = prepared_live_hold
      observer = AiWorkspace::DialogueEvidenceObservation.new
      wire = observer.prepare_next_live_request!(actor: @owner, room: @room)
      assert_equal :live_intent_recorded, live_intent(expected_request_hmac: wire.metadata.fetch(:request_hmac))[:status]
      assert_equal wire.metadata, observer.prepare_next_live_request!(actor: @owner, room: @room, intent: true).metadata
      args = {actor: @owner, room: @room, confirmed: true, expected_request_hmac: wire.metadata.fetch(:request_hmac)}
      assert_raises(Errors::Unauthorized) { AiWorkspace::DialogueLiveDispatch.new.run!(**args) }
      ENV[AiWorkspace::DialogueLiveDispatch::ENV_KEY] = "1"
      ActiveRecord::Base.transaction(requires_new: true) do
        # A savepoint cannot be mistaken for a durable marker / network permission.
        assert_raises(Errors::InvalidSelection) { AiWorkspace::DialogueLiveDispatch.new.run!(**args) }
      end
      AiWorkspace::DialogueLivePaidGrant.new.revoke!(actor: @owner, room: @room,
        expected_event_id: grant[:event_id], confirmed: true)
      assert_nil observer.prepare_next_live_request!(actor: @owner, room: @room, intent: true)
      assert_equal "uncertain", hold.reload.state
      assert_equal hold.reserved_ticks, hold.allocated_ticks
      assert_equal wire.metadata.fetch(:request_hmac), hold.live_dispatch_request_hmac
    end
  end

  def states(run)
    run.ai_dialogue_simulation_events.order(:sequence).pluck(:state)
  end

  test "live FIFO claim persists exact grant and journal atomically without providing a dispatch handle" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    profile = pilot_profile
    production do
      live = publish_live
      peer = consent(live.revision)
      armed = activation(live.revision, peer)
      grant = AiWorkspace::DialogueLivePaidGrant.new.grant!(**live_grant_args(live, armed, profile))
      travel 2.seconds
      first = inbound
      travel 1.second
      second = @room.messages.create!(user: @customer,
        body: "For clarity, the staging validator should reject zero quantity. Is the documented rule available?")
      a = AiDialogueSimulation.find_by!(source_message_id: first.id)
      b = AiDialogueSimulation.find_by!(source_message_id: second.id)
      assert_equal :waiting, live_claim[:status]
      travel 3.seconds
      receipt = nil
      assert_difference({"AiUsageReservation.count" => 1, "AiDialogueSimulationEvent.count" => 3}) do
        assert_no_difference ["Message.count", "AiDialoguePaidGrantEvent.count",
          "AiDialogueOwnerTransportEvent.count", "AiDialogueOwnerReceipt.count"] do
          receipt = live_claim
        end
      end
      assert_equal :claimed, receipt[:status]
      assert_equal a.id, receipt[:run_id]
      refute receipt[:paid_authorized]
      refute receipt[:send_authorized]
      hold = AiUsageReservation.find(receipt[:reservation_id])
      assert_equal [a.id, grant[:event_id], @owner.id, @room.id, "reserved", 1_000_000_000],
        [hold.dialogue_simulation_id, hold.live_paid_grant_event_id, hold.user_id, hold.room_id, hold.state, hold.allocated_ticks]
      assert_nil hold.product_evidence_fingerprint
      assert_nil hold.product_test_dispatch_intent_at
      assert_equal %w[eligible queue_planned context_planned policy_checked generation_planned], states(a)
      assert_equal %w[eligible queue_planned], states(b)
      assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count", "Message.count"] do
        assert_equal :already_claimed, live_claim[:status]
        assert_equal :event_observed, @store.observe_pilot_claimed_inbound(
          actor: @owner, room: @room, run_id: a.id).status
        assert_raises(Errors::Unauthorized) do
          AiWorkspace::PostgresUsageLedger.new.claim_next_pilot_attempt!(actor: @customer, room: @room)
        end
        # An attributed claim cannot be settled or refunded via the generic
        # gateway handle, even if its metadata is known.
        handle = AiWorkspace::PostgresUsageLedger::Reservation.new(id: hold.id,
          request_key_hash: hold.request_key_hash, reserved_ticks: hold.reserved_ticks, state: "reserved")
        assert_raises(Errors::BudgetExceeded) do
          AiWorkspace::PostgresUsageLedger.new.settle!(reservation: handle, cost_ticks: 0)
        end
        assert_raises(Errors::BudgetExceeded) do
          AiWorkspace::PostgresUsageLedger.new.mark_uncertain!(reservation: handle)
        end
      end
      assert_equal "reserved", hold.reload.state
      AiWorkspace::DialogueLivePaidGrant.new.revoke!(actor: @owner, room: @room,
        expected_event_id: grant[:event_id], confirmed: true)
      assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count", "Message.count"] do
        assert_equal :blocked, live_claim[:status]
        assert_equal :blocked, @store.observe_pilot_claimed_inbound(actor: @owner, room: @room, run_id: a.id).status
      end
      assert_equal 1_000_000_000, hold.reload.allocated_ticks
      # A fresh policy and grant do not erase the unresolved prior allocation.
      replacement = publish_live(revision: live.revision)
      replacement_peer = consent(replacement.revision)
      replacement_armed = activation(replacement.revision, replacement_peer)
      AiWorkspace::DialogueLivePaidGrant.new.grant!(**live_grant_args(replacement, replacement_armed, profile))
      travel 2.seconds
      assert_no_difference ["AiDialogueSimulation.count", "AiUsageReservation.count"] do
        inbound
        assert_equal :blocked, live_claim[:status]
      end
      assert_equal 1_000_000_000, hold.reload.allocated_ticks
    end
  end

  test "paid period requires independently confirmed payment, exact owner and one unreplayable finite entitlement" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    profile = pilot_profile
    production do
      live = publish_live
      peer = consent(live.revision)
      armed = activation(live.revision, peer)
      args = live_grant_args(live, armed, profile, with_period: false)
      assert_no_difference ["AiDialoguePaidPeriod.count", "AiDialoguePaidGrantEvent.count", "AiUsageReservation.count"] do
        assert_raises(Errors::ConsentRequired) { AiWorkspace::DialogueLivePaidGrant.new.grant!(**args) }
        assert_raises(Errors::InvalidSelection) { activate_paid_period(confirmation: "pending") }
        assert_raises(Errors::InvalidSelection) { activate_paid_period(evidence_sha256: "not-evidence") }
        assert_raises(Errors::InvalidSelection) { activate_paid_period(paid_at: Time.current + 1.minute) }
        assert_raises(Errors::InvalidSelection) { activate_paid_period(expires_at: Time.current + 32.days) }
        assert_raises(Errors::InvalidSelection) { activate_paid_period(max_turns: 2) }
        assert_raises(Errors::Unauthorized) { activate_paid_period(actor: @customer) }
      end
      receipt = activate_paid_period
      refute receipt[:paid_authorized]
      refute receipt[:send_authorized]
      assert_raises(Store::Conflict) { activate_paid_period }
      # The same external reference cannot activate a second owner, even
      # if an internal writer bypasses the service. Neither raw document nor
      # payment identity is duplicated.
      recorded = AiDialoguePaidPeriod.find(receipt[:period_id])
      assert_raises(ActiveRecord::RecordNotUnique) do
        AiDialoguePaidPeriod.transaction(requires_new: true) do
          AiDialoguePaidPeriod.insert_all!([recorded.attributes.except("id").merge(
            "owner_id" => @customer.id, "customer_id" => @owner.id, "evidence_sha256" => "c" * 64)])
        end
      end
      grant = AiWorkspace::DialogueLivePaidGrant.new.grant!(**args)
      assert_equal receipt[:period_id], grant[:paid_period_id]
      travel 2.seconds
      source = inbound
      travel 3.seconds
      assert_equal :claimed, live_claim[:status]
      hold = AiUsageReservation.find_by!(dialogue_simulation_id: AiDialogueSimulation.find_by!(source_message_id: source.id).id)
      assert_equal receipt[:period_id], hold.paid_period_id
      cancel = AiWorkspace::DialoguePaidPeriod.new
      assert_raises(Errors::Unauthorized) do
        cancel.cancel!(actor: @customer, room: @room, expected_period_id: receipt[:period_id], confirmed: true)
      end
      ENV.delete(Scope::ENV_KEY)
      assert_equal :cancelled, cancel.cancel!(actor: @owner, room: @room,
        expected_period_id: receipt[:period_id], confirmed: true)[:status]
      scope
      assert_equal :period_unavailable, AiWorkspace::DialogueLivePaidGrant.new.observe(actor: @owner, room: @room)[:status]
      assert_equal :blocked, live_claim[:status]
      assert_equal 1_000_000_000, hold.reload.allocated_ticks
      assert_equal "reserved", hold.state
      assert_raises(Store::Conflict) { activate_paid_period(payment_reference_sha256: "c" * 64, evidence_sha256: "d" * 64) }
      assert_raises(ActiveRecord::RecordInvalid) { AiDialoguePaidPeriod.find(receipt[:period_id]).update!(cancelled_at: nil) }
    end
  end

  test "paid period quota survives revision and zero-cost attempt" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    production do
      hold, _source, grant, live, _peer, _armed = prepared_live_hold
      # Historical synthetic zero-cost accounting row; no provider receipt.
      # Count, not actual cost alone, must prevent a new revision resetting quota.
      hold.update!(state: "settled", actual_ticks: 0, allocated_ticks: 0, settled_at: Time.current)
      replacement = publish_live(revision: live.revision)
      peer = consent(replacement.revision)
      armed = activation(replacement.revision, peer)
      next_grant = AiWorkspace::DialogueLivePaidGrant.new.grant!(**live_grant_args(replacement, armed, pilot_profile))
      assert_equal grant[:paid_period_id], next_grant[:paid_period_id]
      assert AiWorkspace::PostgresUsageLedger.new.send(:live_grant_exhausted?, next_grant,
        additional_turns: 1, additional_ticks: 1_000_000_000)
    end
  end

  test "period expiry cannot be exceeded by a grant and never reactivates" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    profile = pilot_profile
    production do
      live = publish_live
      peer = consent(live.revision)
      armed = activation(live.revision, peer)
      args = live_grant_args(live, armed, profile, with_period: false)
      activate_paid_period(expires_at: Time.current + 30.seconds)
      assert_raises(Errors::ConsentRequired) { AiWorkspace::DialogueLivePaidGrant.new.grant!(**args) }
      grant = AiWorkspace::DialogueLivePaidGrant.new.grant!(**args.merge(expires_at: Time.current + 30.seconds))
      assert_equal :current, AiWorkspace::DialogueLivePaidGrant.new.observe(actor: @owner, room: @room)[:status]
      travel 30.seconds
      assert_equal :expired, AiWorkspace::DialogueLivePaidGrant.new.observe(actor: @owner, room: @room)[:status]
      assert_raises(Store::Conflict) { activate_paid_period }
    end
  end

  test "live claim rollback after hold insertion or outer rollback leaves the same FIFO head retryable" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    profile = pilot_profile
    production do
      live = publish_live
      peer = consent(live.revision)
      armed = activation(live.revision, peer)
      AiWorkspace::DialogueLivePaidGrant.new.grant!(**live_grant_args(live, armed, profile))
      travel 2.seconds
      source = inbound
      run = AiDialogueSimulation.find_by!(source_message_id: source.id)
      travel 3.seconds
      journal = AiWorkspace::DialogueSimulationJournal.new
      assert_no_difference ["AiUsageReservation.count", "AiDialogueSimulationEvent.count", "Message.count"] do
        # Simulate a failure after the ledger has inserted its hold, before
        # the journal can publish a planned generation.
        journal.stub(:complete_next_pilot_claim!, ->(**) { raise Errors::InvalidSelection }) do
          AiWorkspace::DialogueSimulationJournal.stub(:new, journal) do
            assert_raises(Errors::InvalidSelection) { live_claim }
          end
        end
        ActiveRecord::Base.transaction(requires_new: true) do
          assert_equal :claimed, live_claim[:status]
          raise ActiveRecord::Rollback
        end
      end
      assert_equal %w[eligible queue_planned], states(run)
      assert_difference("AiUsageReservation.count", 1) do
        assert_equal :claimed, live_claim[:status]
      end
      assert_equal "generation_planned", states(run).last
    end
  end

  test "live claim does not spend on pre-grant input, edited source or changed scope" do
    scope
    travel_to Time.utc(2026, 12, 24, 12)
    profile = pilot_profile
    production do
      live = publish_live
      peer = consent(live.revision)
      armed = activation(live.revision, peer)
      travel 2.seconds
      old = inbound
      travel 3.seconds
      assert_no_difference "AiUsageReservation.count" do
        assert_equal :blocked, live_claim[:status]
      end
      AiWorkspace::DialogueLivePaidGrant.new.grant!(**live_grant_args(live, armed, profile))
      travel 2.seconds
      edited = inbound
      travel 3.seconds
      edited.update_columns(body: "Correction: the staging response is still unverified.", updated_at: Time.current)
      assert_no_difference ["AiUsageReservation.count", "Message.count"] do
        ENV.delete(Scope::ENV_KEY)
        assert_raises(Errors::Unauthorized) { live_claim }
        scope
        assert_equal :retired, live_claim[:status]
        assert_equal "failed", states(AiDialogueSimulation.find_by!(source_message_id: old.id)).last
        assert_equal :retired, live_claim[:status]
        assert_equal "failed", states(AiDialogueSimulation.find_by!(source_message_id: edited.id)).last
      end
      travel 1.second
      next_source = inbound
      travel 3.seconds
      assert_equal :claimed, live_claim[:status]
      assert_equal "generation_planned", states(AiDialogueSimulation.find_by!(source_message_id: next_source.id)).last
    end
    assert_raises(Errors::Unauthorized) { live_claim }
  end
end
