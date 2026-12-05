# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # Read-only snapshot for contextual editing. No provider, ledger or Send.
  # An empty bundle is explicitly different from an authorized contextual edit.
  class ContextualDraftPreflight
    Snapshot = Struct.new(:bundle, :input, :grant_fingerprint, :personal_revision, :knowledge, :selected_ids, :member_versions,
      keyword_init: true)

    def initialize(policy: ContextAuthorPolicy.new, builder: nil)
      @policy = policy
      @builder = builder || ReplyContextBuilder.new(access: RoomContextAccess::Independent.new,
        author_policy: policy)
    end

    def prepare(actor:, room:, prepared:, knowledge_ids: nil, selected_ids: nil)
      ActiveRecord::Base.uncached do
        revision = PersonalEnablement.authorize!(actor: actor).revision
        room.reload
        fingerprint = @policy.fingerprint(room: room, actor: actor)
        unless prepared.is_a?(ContentPipeline::Prepared) && prepared.source == "own_draft" &&
            prepared.rows.size == 1 && prepared.rows.first.source_id.nil? &&
            prepared.rows.first.warnings.empty? &&
            %w[beautify suggest_reply].include?(prepared.operation)
          raise Errors::InvalidSelection, "Invalid contextual draft."
        end
        members = membership_versions(room)
        bundle = if selected_ids.nil?
          @builder.build(room: room, actor: actor, draft_text: prepared.rows.first.text)
        else
          @builder.build_selected_for_draft(room: room, actor: actor,
            selected_ids: selected_ids, draft_text: prepared.rows.first.text)
        end
        knowledge = KnowledgeAssets.new.prepare!(room: room, actor: actor, ids: knowledge_ids) unless knowledge_ids.nil?
        input = if bundle.rows.any? || knowledge
          DraftPromptV1.contextual_input(prepared: prepared, bundle: bundle,
            room_id: room.id, actor_id: actor.id, knowledge: knowledge)
        end
        PersonalEnablement.authorize!(actor: actor, expected_revision: revision)
        unless @policy.fingerprint(room: room.reload, actor: actor) == fingerprint &&
            membership_versions(room) == members
          raise Errors::InvalidSelection, "Context permissions changed."
        end
        Snapshot.new(bundle: bundle, input: input, grant_fingerprint: fingerprint,
          personal_revision: revision, knowledge: knowledge,
          selected_ids: (bundle.source_ids if selected_ids), member_versions: members).freeze
      end
    end

    # Opaque, short-lived preview proof. No source text or draft in token.
    def issue_token(snapshot:, actor:, room:)
      raise Errors::InvalidSelection unless snapshot.input
      verifier.generate({ "actor" => actor.id, "room" => room.id,
        "digest" => digest(snapshot) }, purpose: "contextual-draft-preview", expires_in: 5.minutes)
    end

    def verify_token!(token:, actor:, room:, prepared:, knowledge_ids: nil, selected_ids: nil)
      raise Errors::InvalidSelection unless token.is_a?(String) && token.bytesize.between?(20, 4000)
      proof = verifier.verified(token, purpose: "contextual-draft-preview")
      snapshot = prepare(actor: actor, room: room, prepared: prepared,
        knowledge_ids: knowledge_ids, selected_ids: selected_ids)
      unless snapshot.input && proof == { "actor" => actor.id, "room" => room.id,
          "digest" => digest(snapshot) }
        raise Errors::InvalidSelection, "Context preview changed or expired."
      end
      snapshot
    end

    def revalidate!(snapshot:, actor:, room:, prepared:)
      raise Errors::InvalidSelection unless snapshot.is_a?(Snapshot)
      fresh = prepare(actor: actor, room: room, prepared: prepared,
        knowledge_ids: snapshot.knowledge&.receipt&.fetch("ids"), selected_ids: snapshot.selected_ids)
      unless fresh == snapshot
        raise Errors::InvalidSelection, "Draft context changed."
      end
      fresh
    end

    private

    def membership_versions(room)
      room.participants.order(:id).pluck(:id, :user_id, :created_at)
        .map { |id, user_id, time| [id, user_id, time.utc.iso8601(6)].freeze }.freeze
    end

    def digest(snapshot)
      OpenSSL::HMAC.hexdigest("SHA256", Rails.application.key_generator.generate_key("contextual-draft-preview-digest", 32),
        JSON.generate([snapshot.input, snapshot.grant_fingerprint, snapshot.personal_revision,
          snapshot.selected_ids, snapshot.member_versions,
          snapshot.bundle.rows.map { |row| [row.message_id, row.source_version] }] +
          (snapshot.knowledge ? [snapshot.knowledge.receipt] : [])))
    end

    def verifier
      ActiveSupport::MessageVerifier.new(Rails.application.key_generator.generate_key("contextual-draft-preview-token", 32),
        digest: "SHA256", serializer: JSON)
    end
  end
end
