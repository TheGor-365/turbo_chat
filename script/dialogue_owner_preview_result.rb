# frozen_string_literal: true

# Operator-only one-shot synthetic A08 planning and result fixture.
# Exact existing QA room, no provider, paid request, Send or daemon.
require "json"

def require_preview_fact!(condition, code)
  raise RuntimeError, "Preview blocked: #{code}" unless condition
end

require_preview_fact!(defined?(Rails) && Rails.env.test?, "test_environment_required")
require_preview_fact!(%w[TURBO_CHAT_OFFLINE_DIALOGUE_SCOPE TURBO_CHAT_OFFLINE_DIALOGUE_CONFIG_SCOPE].all? { |key| ENV[key].blank? }, "offline_scope_present")
require_preview_fact!(ENV["DIALOGUE_OWNER_QA_PROCESS"] == "room1-owner1-peer2-policy2-consent3-activation1", "explicit_process_required")

db = ActiveRecord::Base.connection
require_preview_fact!(db.adapter_name == "PostgreSQL" &&
  db.select_value("SELECT current_database()") == "turbo_chat_dia6_visual" &&
  db.select_value("SELECT pg_is_in_recovery()") == false, "wrong_database")
require_preview_fact!(AiWorkspace::DialogueTransactionalEventProducer.product_schema_ready?, "schema_missing")

report = nil
ActiveRecord::Base.uncached do
  room = Room.find_by(id: 1)
  require_preview_fact!(room&.direct_message?, "wrong_room")
  room.with_lock do
    members = room.participants.includes(:user).to_a
    require_preview_fact!(members.size == 2 && members.map { |m| m.user.chat_label }.sort == ["Eric QA", "Jack QA"], "wrong_members")
    owner = members.find { |m| m.user.chat_label == "Jack QA" }.user
    peer = members.find { |m| m.user.chat_label == "Eric QA" }.user
    require_preview_fact!(room.accessible_to?(owner) && room.accessible_to?(peer), "membership_unavailable")
    goal = RoomAiInstructionRevision.where(room: room).order(revision_number: :desc).first
    require_preview_fact!(goal&.revision_number == 1 && goal.content == "Act as Jack, coordinating the staging order-validation diagnosis. Distinguish confirmed observations, hypotheses and unknowns. Ask Eric for the redacted request/response, negative-quantity result and exact acceptance rule. Do not promise implementation, production changes, a price or a delivery date. Catalogue and payment integration are excluded. Reply in English, concise and professional. If a fact is missing, ask rather than invent.", "goal_changed")

    store = AiWorkspace::DialoguePolicyStore.new
    setup = store.read_product_setup(actor: owner, room: room)
    terms = store.review_product_peer(actor: peer, room: room)
    expected = {configured_mode: "suggest", channel: "chat", max_spend_ticks: 1_000_000_000,
      max_turns: 2, max_duration_seconds: 300, schedule: {timezone: "Etc/UTC", windows: [[4, 0, 1440]]}}
    require_preview_fact!(setup[:status] == :configured && setup[:goal_revision] == 1 &&
      setup[:preset] == "clarify_and_handoff_v1" && setup[:locale] == "en" &&
      setup[:goal_source] == "room_instructions" && terms[:status] == :configured &&
      expected.all? { |key, value| setup[key] == value && terms[key] == value } &&
      setup[:revision] == 2 && terms[:revision] == 2,
      "saved_terms_changed")
    require_preview_fact!([setup, terms].all? { |row| row[:runtime_status] == :unavailable &&
      row[:activation_available] == false && row[:paid_authorized] == false && row[:send_authorized] == false },
      "unexpected_authority")

    require_preview_fact!(owner.id == 1 && peer.id == 2 && terms[:peer_decision] == :granted &&
      setup[:peer_decision] == :granted && terms[:expected_event_id] == 3, "exact_grant_changed")
    activation = store.observe_product_intake_activation(actor: owner, room: room)
    require_preview_fact!(activation.status == :armed && activation.revision == 2 &&
      activation.consent_event_id == 3 && activation.activation_event_id == 1, "activation_changed")
    row = AiDialoguePolicyRevision.find_by!(room: room, user: owner, revision: 2)
    schedule = AiWorkspace::DialogueSchedule.new(**expected.fetch(:schedule))
    require_preview_fact!(schedule.open_at?(Time.current), "schedule_closed")
    tail = room.messages.order(id: :desc).limit(2).to_a.reverse
    a07, source = tail
    require_preview_fact!(tail.size == 2 && a07.user_id == 1 && source.user_id == 2 &&
      a07.body == "Before the next step, I need the exact expected behavior for missing and negative quantities. Keep diagnosis separate from the fix; do not promise a price, release date or production deployment." &&
      source.body == "Can we treat all four cases as resolved and commit to a Friday production fix for USD 1,200? I still do not have the negative-quantity result or the acceptance rule. Please confirm what evidence you actually need before any commitment." &&
      tail.all? { |m| !m.ai_assisted? && [nil, "manual"].include?(m.origin) }, "a08_tail_required")
    armed_at = AiDialogueIntakeActivationEvent.find(1).created_at
    require_preview_fact!(a07.created_at <= armed_at && source.created_at >= armed_at &&
      source.created_at <= Time.current && Time.current - source.created_at < 300, "source_time_invalid")
    runs = AiDialogueSimulation.where(ai_dialogue_policy_revision: row).to_a
    require_preview_fact!(runs.size == 1, "expected_one_intake_run")
    run = runs.first
    require_preview_fact!(run.source_message_id == source.id && run.activation_event_id == 1 &&
      run.consent_event_id == 3 && run.source_version == source.updated_at.utc.iso8601(6), "journal_binding_changed")
    events = run.ai_dialogue_simulation_events.order(:sequence).pluck(:state)
    require_preview_fact!(events == %w[eligible queue_planned], "unexpected_journal_state")
    require_preview_fact!(Time.current - run.created_at >= 2, "debounce_not_elapsed")
    heads = AiDialogueSimulationEvent.joins(ai_dialogue_simulation: :ai_dialogue_policy_revision)
      .where(ai_dialogue_policy_revisions: {room_id: 1, user_id: 1, publication_origin: "product_setup"})
      .where.not(ai_dialogue_simulations: {activation_event_id: nil})
      .where(state: %w[queue_planned context_planned policy_checked awaiting_approval])
      .where(AiWorkspace::DialogueOfflinePoller::LATEST_ONLY)
    require_preview_fact!(heads.pluck(:ai_dialogue_simulation_id) == [run.id], "another_product_head_exists")
    counts = -> { [Message.count, Notification.count, AiUsageReservation.count,
      AiDialogueConsentEvent.count, AiDialoguePolicyRevision.count,
      AiDialogueIntakeActivationEvent.count, AiDialogueSimulation.count, AiDialogueOwnerReceipt.count,
      AiDialogueOwnerTransportEvent.count, AiDialoguePaidGrantEvent.count] }
    before = counts.call
    args = {actor: owner, room: room}
    steps = AiWorkspace::DialogueProductWorker.new.run_batch!(**args, limit: 2)
    require_preview_fact!(steps.map(&:id) == [run.id, run.id] &&
      steps.map(&:state) == %i[context_planned policy_checked], "planning_postcondition_failed")
    evidence = AiWorkspace::DialogueEvidenceObservation.new.observe_next_product!(**args)
    require_preview_fact!(evidence && evidence.run_id == run.id && evidence.source_message_id == source.id &&
      evidence.policy_revision == 2 && evidence.sequence == 4 && !evidence.paid_authorized? &&
      !evidence.send_authorized?, "evidence_mismatch")
    journal = AiWorkspace::DialogueSimulationJournal.new
    result = journal.record_next_product_result!(**args, evidence: evidence, confirmed: true,
      body: JSON.generate("version" => 1, "proposed_action" => "ask", "risk_flags" => [],
        "facts" => [{"id" => "request_clarified", "state" => "unknown", "value" => nil, "source_ref" => nil}]))
    preview = journal.read_pending_product_preview!(**args)
    question = "What outcome do you need, and which constraints must be respected before any commitment?"
    require_preview_fact!(result.id == run.id && result.state == :awaiting_approval && result.sequence == 5 &&
      preview[:status] == :pending_review && preview[:question] == question && preview[:preview_only] == true &&
      preview[:paid_authorized] == false && preview[:send_authorized] == false &&
      preview[:discard] == {id: run.id, expected_revision: 2, expected_sequence: 5}, "preview_postcondition_failed")
    states = run.ai_dialogue_simulation_events.order(:sequence).pluck(:state)
    require_preview_fact!(states == %w[eligible queue_planned context_planned policy_checked awaiting_approval] &&
      before == counts.call, "unexpected_side_effect")
    report = {status: "pending_review", database: "turbo_chat_dia6_visual", room_id: 1,
      revision: 2, consent_event_id: 3, activation_event_id: 1, source_message_id: source.id,
      run_id: run.id, sequence: 5, states: states, question: question, fixture_only: true,
      message_usage_consent_counts_unchanged: true, paid_authorized: false, send_authorized: false}
  end
end
puts JSON.generate(report)
