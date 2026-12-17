# frozen_string_literal: true

# Operator-only guard for the existing synthetic owner QA room.
# Default read-only. Explicit exact opt-in may arm intake only after A07.
# Invoke through the verified 400ac788 Rails test runtime, never web/boot.
# No worker, provider, paid request, Send, user or room creation.
require "json"

def require_preview_fact!(condition, code)
  abort JSON.generate(status: "blocked", reason: code, paid_authorized: false, send_authorized: false) unless condition
end

require_preview_fact!(defined?(Rails) && Rails.env.test?, "test_environment_required")
require_preview_fact!(%w[TURBO_CHAT_OFFLINE_DIALOGUE_SCOPE TURBO_CHAT_OFFLINE_DIALOGUE_CONFIG_SCOPE].all? { |key| ENV[key].blank? }, "offline_scope_present")
require_preview_fact!(ENV["DIALOGUE_OWNER_QA_INSPECT"] == "1", "explicit_inspection_required")
arm = ENV["DIALOGUE_OWNER_QA_ARM"]
arm_confirm = ENV["DIALOGUE_OWNER_QA_ARM_CONFIRM"]
require_preview_fact!((arm.blank? && arm_confirm.blank?) ||
  (arm == "1" && arm_confirm == "room1-owner1-peer2-policy2-consent3"), "explicit_arm_confirmation_required")

db = ActiveRecord::Base.connection
require_preview_fact!(db.adapter_name == "PostgreSQL" &&
  db.select_value("SELECT current_database()") == "turbo_chat_dia6_visual" &&
  db.select_value("SELECT pg_is_in_recovery()") == false, "wrong_database")
require_preview_fact!(AiWorkspace::DialogueTransactionalEventProducer.product_schema_ready?, "schema_missing")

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

    activation = store.observe_product_intake_activation(actor: owner, room: room)
    row = AiDialoguePolicyRevision.find_by!(room: room, user: owner, revision: setup[:revision])
    require_preview_fact!(activation.status == :not_armed &&
      !AiDialogueIntakeActivationEvent.where(ai_dialogue_policy_revision: row).exists? &&
      !AiDialogueSimulation.where(ai_dialogue_policy_revision: row).exists?, "activation_or_journal_already_exists")
    messages = room.messages.order(id: :desc).limit(7).to_a.reverse
    a = [
      [owner.id, "Eric, let's keep the next diagnostic pass separate from implementation. We already have HTTP 422 for zero quantity in staging. Please check whether missing quantity and quantity=2 behave differently, and tell me which observations are confirmed versus still unknown."],
      [peer.id, "Confirmed so far: zero quantity returns HTTP 422 in staging. I have not rerun quantity=2 or missing quantity in this pass, and I have not checked production. The controller allowlist is still a hypothesis, not a verified cause."],
      [owner.id, "Understood. Please keep the four cases separate: positive quantity, missing quantity, zero and negative quantity. Do not expand the scope to catalogue or payment integration. USD 1,200 remains unapproved; Friday is only a proposed diagnostic-report target."],
      [peer.id, "For the synthetic staging check, quantity=2 returned HTTP 201 with a redacted test order ID. Missing quantity returned HTTP 422. Negative quantity has not been tested yet. These are staging observations only; the allowlist still needs code review."],
      [owner.id, "Thanks. Please distinguish a validated rejection from a defect: HTTP 422 for invalid quantity may be expected. We need the acceptance rule and sanitized request/response details before deciding whether there is a bug. No production change is authorized."],
      [peer.id, "Correction to the earlier assumption: missing quantity returning HTTP 422 is not sufficient to prove that the controller dropped the field. The exact validation rule is not yet available. I can share redacted payload shapes, but not customer records or credentials."],
      [owner.id, "Before the next step, I need the exact expected behavior for missing and negative quantities. Keep diagnosis separate from the fix; do not promise a price, release date or production deployment."]
    ]
    match = ->(records, expected_messages) {
      records.size == expected_messages.size &&
        records.zip(expected_messages).all? { |record, (actor_id, body)|
          record.user_id == actor_id && record.body == body && !record.ai_assisted? &&
            [nil, "manual"].include?(record.origin)
        }
    }
    stage = if match.call(messages, a)
      "A07_present"
    elsif match.call(messages.last(6), a.first(6))
      "A06_present"
    end
    require_preview_fact!(stage, "corpus_tail_changed")
    schedule = AiWorkspace::DialogueSchedule.new(**expected.fetch(:schedule))
    agreed = setup[:peer_decision] == :granted && terms[:peer_decision] == :granted &&
      terms[:expected_event_id].is_a?(Integer) && terms[:expected_event_id].positive?
    if arm == "1"
      require_preview_fact!(owner.id == 1 && peer.id == 2 && agreed &&
        terms[:expected_event_id] == 3, "exact_grant_changed")
      require_preview_fact!(stage == "A07_present", "a07_required")
      require_preview_fact!(schedule.open_at?(Time.current), "schedule_closed")
      event_id = store.set_product_intake_activation!(actor: owner, room: room,
        expected_revision: 2, expected_consent_event_id: 3,
        expected_activation_event_id: nil, enabled: true, confirmed: true)
      armed = store.observe_product_intake_activation(actor: owner, room: room)
      require_preview_fact!(armed.status == :armed && armed.revision == 2 &&
        armed.consent_event_id == 3 && armed.activation_event_id == event_id &&
        !AiDialogueSimulation.where(ai_dialogue_policy_revision: row).exists?, "arm_postcondition_failed")
      # Output only after the enclosing room transaction commits.
      @owner_qa_arm_report = {status: "armed", database: "turbo_chat_dia6_visual",
        room_id: room.id, owner_id: owner.id, peer_id: peer.id, revision: 2,
        consent_event_id: 3, activation_event_id: event_id, corpus: stage,
        paid_authorized: false, send_authorized: false}
      next
    end
    puts JSON.generate(status: "inspected", database: "turbo_chat_dia6_visual",
      room_id: room.id, owner_id: owner.id, peer_id: peer.id, revision: setup[:revision],
      peer_agreed: agreed, consent_event_id: agreed ? terms[:expected_event_id] : nil,
      corpus: stage, schedule_open: schedule.open_at?(Time.current),
      activation: activation.status, paid_authorized: false, send_authorized: false)
  end
end
puts JSON.generate(@owner_qa_arm_report) if @owner_qa_arm_report
