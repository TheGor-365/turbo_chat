# frozen_string_literal: true

require "test_helper"
require "minitest/mock"

class DialogueLivePilotIntakeTest < ActiveSupport::TestCase
  Scope = AiWorkspace::DialoguePilotScope
  Store = AiWorkspace::DialoguePolicyStore
  Errors = AiWorkspace::Errors

  setup do
    @old_scope = ENV.delete(Scope::ENV_KEY)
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
end
