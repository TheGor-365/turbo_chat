# frozen_string_literal: true

module AiWorkspace
  # Context-to-deliverable tasks are manual, ephemeral and development-only.
  # All current participants must consent; output is not published or saved.
  class ContextTaskGeneration
    Result = Struct.new(:text, :model, :kind, :cost_ticks,
      :source_ids, :omitted, :room_instruction_revision, :evidence_review, :structured_review, keyword_init: true)

    def self.enabled?
      ContextReplyGeneration.enabled? && ENV["XAI_CONTEXT_TASKS_ENABLED"] == "1"
    end

    def initialize(builder: nil, access: RoomContextAccess.new, ledger: PostgresUsageLedger.new,
      provider_factory: ->(key) { Providers::XaiResponses.new(api_key: key) })
      @access = access
      @builder = builder || ReplyContextBuilder.new(access: access)
      @ledger = ledger
      @provider_factory = provider_factory
    end

    def call(actor:, room:, kind:, request_id:, confirmed:, hint: nil,
      source_token: nil, selected_ids: nil, include_room_instructions: nil,
      prepared_review_token: nil)
      ActiveRecord::Base.uncached do
        call_uncached(actor: actor, room: room, kind: kind, request_id: request_id,
          confirmed: confirmed, hint: hint, source_token: source_token,
          selected_ids: selected_ids, include_room_instructions: include_room_instructions,
          prepared_review_token: prepared_review_token)
      end
    end

    private

    def call_uncached(actor:, room:, kind:, request_id:, confirmed:, hint: nil,
      source_token: nil, selected_ids: nil, include_room_instructions: nil,
      prepared_review_token: nil)
      raise Errors::ProviderUnavailable, "Context tasks unavailable." unless self.class.enabled?
      raise Errors::Unauthorized if GuestVisit.guest_room?(room)
      # Legacy paid actions remain development-only, unlike Draft/Answer pilot.
      raise Errors::ProviderUnavailable unless Rails.env.development? || Rails.env.test?
      durable = @ledger.is_a?(PostgresUsageLedger)
      raise Errors::BudgetExceeded, "Durable budget required." unless durable || Rails.env.test?
      raise Errors::ConsentRequired, "Confirm this one external request." unless confirmed == "1"
      personal_revision = PersonalEnablement.authorize!(actor: actor).revision
      ConversationTaskV1.fetch!(kind)
      note = ContextReplyPromptV1.validate_hint!(hint)
      include_instruction = RoomInstructionContextV1.opted_in!(include_room_instructions)
      policy = ContextAuthorPolicy.new
      initial_revision = policy.fingerprint(room: room, actor: actor)
      instruction = include_instruction ? RoomInstructionContextV1.load!(
        room: room, actor: actor) : nil
      preflight = @builder.build(room: room, actor: actor, hint: note)
      selected_preflight = SourceSelection.apply!(room: room, actor: actor, bundle: preflight,
        hint: note, source_token: source_token, selected_ids: selected_ids,
        room_instruction: instruction, access: @access)
      PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
      # Require the exact signed transport, not just a source-selection proof.
      # This also covers non-HTTP callers. Production remains disabled.
      verify_review = lambda do
        PreparedSpendReview.verify_legacy_context!(token: prepared_review_token,
          actor: actor, room: room, request_id: request_id, personal_revision: personal_revision,
          kind: kind, hint: note, source_token: source_token, selected_ids: selected_ids,
          include_room_instructions: include_room_instructions, access: @access)
      end
      reviewed = verify_review.call
      unless reviewed.bundle == selected_preflight && reviewed.room_instruction == instruction &&
          reviewed.grant_fingerprint == initial_revision
        raise Errors::InvalidSelection, "Prepared context changed."
      end
      reservation = if durable
        @ledger.reserve!(actor: actor, room: room, request_id: request_id,
          purpose: "conversation_outcome")
      else
        # Historical file-ledger fixtures remain available only in tests.
        @ledger.reserve!(actor_id: actor.id, request_id: request_id)
      end
      provider_started = false
      begin
        room.reload
        fresh = @builder.build(room: room, actor: actor, hint: note)
        fresh_instruction = include_instruction ? RoomInstructionContextV1.load!(
          room: room, actor: actor) : nil
        bundle = SourceSelection.apply!(room: room, actor: actor, bundle: fresh,
          hint: note, source_token: source_token, selected_ids: selected_ids,
          room_instruction: fresh_instruction, access: @access)
        grant_revision = policy.fingerprint(room: room, actor: actor)
        unless grant_revision == initial_revision && bundle == selected_preflight &&
            fresh_instruction == instruction
          raise Errors::InvalidSelection, "Room context changed before generation."
        end
        SourceSelection.apply!(room: room, actor: actor, bundle: bundle, hint: note, access: @access)
        options = { kind: kind, hint: note }
        options[:room_instruction] = fresh_instruction if fresh_instruction
        PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
        unless verify_review.call == reviewed && reviewed.bundle == bundle &&
            reviewed.room_instruction == fresh_instruction
          raise Errors::InvalidSelection, "Prepared context changed before generation."
        end
      rescue Errors::ConsentRequired, Errors::InvalidSelection, Errors::Unauthorized
        @ledger.settle!(reservation: reservation, cost_ticks: 0)
        raise
      end
      provider = @provider_factory.call(ENV.fetch("XAI_API_KEY"))
      provider_started = true
      output = provider.generate_context_task!(bundle, **options)
      # Account for completed inference even when access changes mid-flight.
      @ledger.settle!(reservation: reservation, cost_ticks: output.cost_in_usd_ticks)
      room.reload
      unless policy.fingerprint(room: room, actor: actor) == grant_revision
        raise Errors::ConsentRequired, "Context permissions changed during generation."
      end
      checked = @builder.build(room: room, actor: actor, hint: note)
      checked_instruction = include_instruction ? RoomInstructionContextV1.load!(
        room: room, actor: actor) : nil
      checked_bundle = SourceSelection.apply!(room: room, actor: actor, bundle: checked,
        hint: note, source_token: source_token, selected_ids: selected_ids,
        room_instruction: checked_instruction, access: @access)
      unless policy.fingerprint(room: room, actor: actor) == grant_revision &&
          checked_bundle == bundle &&
          checked_instruction&.revision_number == fresh_instruction&.revision_number &&
          checked_instruction&.sha256 == fresh_instruction&.sha256
        raise Errors::InvalidSelection, "Room context changed during generation."
      end
      # The measured charge is already settled; never expose a stale result
      # (including edits outside the bounded excerpt or expired review).
      unless verify_review.call == reviewed
        raise Errors::InvalidSelection, "Prepared context changed during generation."
      end
      ReplyOutputGuard.validate!(text: output.text, bundle: bundle, hint: note)
      evidence_review = EvidenceReviewV1.inspect!(text: output.text, bundle: bundle)
      # This is advisory. A model may produce malformed Markdown even after
      # a paid request: preserve the billable output and settle the ledger,
      # never silently mark a model claim approved or drop payment accounting.
      structured_review = nil
      if SemanticDeliverableGateV1::REQUIRED_SECTIONS.key?(kind)
        begin
          checked = SemanticDeliverableGateV1.inspect!(
            text: output.text, kind: kind, bundle: bundle
          )
          structured_review = {
            version: 1, complete: checked.complete,
            warnings: checked.warnings, review_state: checked.document.review_state
          }.freeze
        rescue Errors::InvalidSelection
          structured_review = {
            version: 1, complete: false,
            warnings: ["Output is not a valid structured document; manual review required."].freeze,
            review_state: "unavailable"
          }.freeze
        end
      end
      PersonalEnablement.authorize!(actor: actor, expected_revision: personal_revision)
      Result.new(text: output.text, model: output.model, kind: kind,
        cost_ticks: output.cost_in_usd_ticks,
        source_ids: bundle.source_ids, omitted: bundle.omitted,
        room_instruction_revision: fresh_instruction&.revision_number,
        evidence_review: evidence_review, structured_review: structured_review).freeze
    rescue Providers::XaiResponses::ProviderUnavailable => error
      # Only explicit transport proof that no request was sent permits zero.
      if durable && reservation && error.request_not_sent? &&
          AiUsageReservation.where(id: reservation.id).pick(:state) == "reserved"
        @ledger.settle!(reservation: reservation, cost_ticks: 0)
      end
      raise Errors::ProviderUnavailable, "AI generation unavailable."
    ensure
      if durable && reservation && AiUsageReservation.where(id: reservation.id).pick(:state) == "reserved"
        if provider_started
          @ledger.mark_uncertain!(reservation: reservation)
        else
          @ledger.settle!(reservation: reservation, cost_ticks: 0)
        end
      end
    end
  end
end
