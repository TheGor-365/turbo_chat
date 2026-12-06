# frozen_string_literal: true

require "json"
require "openssl"

module AiWorkspace
  # Minimal S5 room-text lifecycle. No provider, budget reservation,
  # automatic inclusion, persistent excerpts or Send.
  class KnowledgeAssets
    MAX_SELECTED = 16
    Snapshot = Struct.new(:rows, :receipt, keyword_init: true)
    Row = Struct.new(:ref, :id, :revision, :text, keyword_init: true)

    def self.valid_ids?(ids)
      ids.is_a?(Array) && ids.size.between?(1, MAX_SELECTED) &&
        ids.all? { |id| id.instance_of?(Integer) && id.positive? } && ids.uniq.size == ids.size
    end

    def create!(room:, actor:, text:)
      room.with_lock do
        membership!(room, actor)
        AiKnowledgeAsset.create!(room: room, owner: actor, body: text)
      end
    end

    def edit!(room:, actor:, id:, expected_revision:, text:)
      change!(room, actor, id, expected_revision) do |asset, _member|
        asset.body = AiKnowledgeAsset.normalize!(text)
        # Even a same-text explicit edit withdraws the earlier share.
        asset.shared_membership_id = nil
      end
    end

    def share!(room:, actor:, id:, expected_revision:, confirmed:)
      raise Errors::InvalidSelection unless confirmed == true
      change!(room, actor, id, expected_revision) do |asset, member|
        # A history grant alone never shares an asset. This separate action
        # also requires the existing author's AI consent as a conservative gate.
        raise Errors::ConsentRequired unless AiRoomContextConsent.enabled_for?(room: room, user: actor)
        asset.shared_membership = member
      end
    end

    def revoke!(room:, actor:, id:, expected_revision:)
      change!(room, actor, id, expected_revision) { |asset, _member| asset.shared_membership_id = nil }
    end

    def delete!(room:, actor:, id:, expected_revision:)
      room.with_lock do
        membership!(room, actor)
        asset = owned!(room, actor, id)
        asset.with_lock do
          check_revision!(asset, expected_revision)
          asset.destroy!
        end
      end
    end

    # Explicit selection only; no default retrieval. Whole text is checked
    # before exposure, with no silent truncation or expansion of the cap.
    # This is NOT a prepared spend review or a provider payload.
    def prepare!(room:, actor:, ids:)
      raise Errors::InvalidSelection unless valid_ids?(ids)
      ActiveRecord::Base.uncached do
        first = snapshot!(room, actor, ids)
        second = snapshot!(room, actor, ids)
        raise Errors::InvalidSelection, "Knowledge changed." unless first == second
        # Only classify the overflow after both authorized snapshots agree.
        raise Errors::ContextCapacityExceeded, "Knowledge selection exceeds local text capacity." if
          second.rows.sum { |row| row.text.length } > AiKnowledgeAsset::MAX_CHARS
        second
      end
    end

    def revalidate!(room:, actor:, receipt:)
      unless receipt.is_a?(Hash) && receipt.keys.sort == %w[fingerprint ids] &&
          valid_ids?(receipt["ids"]) && receipt["fingerprint"].is_a?(String) &&
          receipt["fingerprint"].match?(/\A[0-9a-f]{64}\z/)
        raise Errors::InvalidSelection
      end
      fresh = prepare!(room: room, actor: actor, ids: receipt.fetch("ids"))
      unless ActiveSupport::SecurityUtils.secure_compare(
          fresh.receipt.fetch("fingerprint"), receipt.fetch("fingerprint"))
        raise Errors::InvalidSelection, "Knowledge changed."
      end
      fresh
    end

    private

    def membership!(room, actor)
      raise Errors::Unauthorized unless actor&.persisted? && room.reload.is_private?
      room.participants.find_by(user_id: actor.id) || raise(Errors::Unauthorized)
    end

    def owned!(room, actor, id)
      AiKnowledgeAsset.find_by(id: id, room_id: room.id, owner_id: actor.id) ||
        raise(Errors::Unauthorized)
    end

    def check_revision!(asset, expected)
      raise Errors::InvalidSelection unless expected.instance_of?(Integer) && expected == asset.lock_version
    end

    def change!(room, actor, id, expected)
      room.with_lock do
        member = membership!(room, actor)
        asset = owned!(room, actor, id)
        asset.with_lock do
          check_revision!(asset, expected)
          yield asset, member
          asset.save!
          asset
        end
      end
    rescue ActiveRecord::StaleObjectError
      raise Errors::InvalidSelection, "Knowledge changed."
    end

    def valid_ids?(ids)
      self.class.valid_ids?(ids)
    end

    def snapshot!(room, actor, ids)
      revision = PersonalEnablement.authorize!(actor: actor).revision
      membership!(room, actor)
      policy = ContextAuthorPolicy.new
      grants = policy.fingerprint(room: room, actor: actor)
      allowed = policy.resolve(room: room, actor: actor).allowed_author_ids
      members = room.participants.order(:id).pluck(:id, :user_id, :created_at)
      member_owners = members.to_h { |id, owner, _created| [id, owner] }
      assets = AiKnowledgeAsset.where(room_id: room.id, id: ids, owner_id: allowed)
        .where.not(shared_membership_id: nil).index_by(&:id)
      raise Errors::InvalidSelection, "Knowledge unavailable." unless assets.size == ids.size
      versions = []
      rows = ids.map do |id|
        asset = assets.fetch(id)
        unless member_owners[asset.shared_membership_id] == asset.owner_id
          raise Errors::InvalidSelection, "Knowledge unavailable."
        end
        text = AiKnowledgeAsset.normalize!(asset.body)
        unless text == asset.body && Digest::SHA256.hexdigest(text) == asset.body_sha256
          raise Errors::InvalidSelection, "Knowledge integrity changed."
        end
        versions << [asset.id, asset.owner_id, asset.shared_membership_id,
          asset.lock_version, asset.updated_at.utc.iso8601(6), text]
        Row.new(ref: "K#{asset.id}".freeze, id: asset.id,
          revision: asset.lock_version, text: text.freeze).freeze
      end.freeze
      fingerprint = OpenSSL::HMAC.hexdigest("SHA256",
        Rails.application.key_generator.generate_key("ai-knowledge-receipt-v1", 32),
        JSON.generate([room.id, actor.id, revision, grants,
          members.map { |id, owner, created| [id, owner, created.utc.iso8601(6)] }, versions]))
      Snapshot.new(rows: rows, receipt: {
        "ids" => ids.dup.freeze, "fingerprint" => fingerprint.freeze
      }.freeze).freeze
    end
  end
end
