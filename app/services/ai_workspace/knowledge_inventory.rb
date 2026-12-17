# frozen_string_literal: true

module AiWorkspace
  # Read-only management inventory, not an AI input or a spend receipt.
  # SQL excludes private/withheld/departed peer assets before loading bodies.
  class KnowledgeInventory
    PAGE_SIZE = 20

    def list!(room:, actor:, after_id: nil)
      unless after_id.nil? || (after_id.instance_of?(Integer) && after_id.positive?)
        raise Errors::InvalidSelection
      end
      ActiveRecord::Base.uncached do
        before = authority!(room, actor)
        scope = visible_scope(room, actor, before)
        scope = scope.where("ai_knowledge_assets.id < ?", after_id) if after_id
        rows = scope.order(id: :desc).limit(PAGE_SIZE + 1).to_a
        more = rows.size > PAGE_SIZE
        rows = rows.first(PAGE_SIZE)
        items = rows.map { |row| project!(row, actor, before) }
        recheck!(room, actor, before, rows)
        { items: items, next_cursor: more ? rows.last.id : nil,
          page_size: PAGE_SIZE, max_chars: AiKnowledgeAsset::MAX_CHARS,
          provider_called: false, budget_reserved: false, automatic_inclusion: false }
      end
    end

    def show!(room:, actor:, id:)
      ActiveRecord::Base.uncached do
        before = authority!(room, actor)
        row = visible_scope(room, actor, before).find_by(id: id)
        raise Errors::Unauthorized unless row
        item = project!(row, actor, before)
        recheck!(room, actor, before, [row])
        item
      end
    end

    private

    def authority!(room, actor)
      room.reload
      policy = ContextAuthorPolicy.new
      selection = policy.resolve(room: room, actor: actor)
      personal = PersonalEnablement.read(actor: actor)
      members = room.participants.order(:id).pluck(:id, :user_id, :created_at)
      raise Errors::Unauthorized unless members.any? { |_, owner, _| owner == actor.id }
      { members: members, allowed: selection.allowed_author_ids,
        grants: policy.fingerprint(room: room, actor: actor), personal: personal }
    end

    def visible_scope(room, actor, authority)
      base = AiKnowledgeAsset.where(room_id: room.id)
      own = base.where(owner_id: actor.id)
      return own unless authority.fetch(:personal).enabled
      # Correlate the exact share membership to both room and owner.
      shared = base.where(owner_id: authority.fetch(:allowed)).where(
        "EXISTS (SELECT 1 FROM participants WHERE participants.id = ai_knowledge_assets.shared_membership_id " \
        "AND participants.room_id = ai_knowledge_assets.room_id AND participants.user_id = ai_knowledge_assets.owner_id)")
      own.or(shared)
    end

    def project!(row, actor, authority)
      text = AiKnowledgeAsset.normalize!(row.body)
      raise Errors::InvalidSelection unless text == row.body &&
        Digest::SHA256.hexdigest(text) == row.body_sha256
      own = row.owner_id == actor.id
      member = authority.fetch(:members).any? { |id, owner, _| id == row.shared_membership_id && owner == row.owner_id }
      shared = member && authority.fetch(:allowed).include?(row.owner_id)
      raise Errors::Unauthorized unless own || (shared && authority.fetch(:personal).enabled)
      { id: row.id, ref: "K#{row.id}", revision: row.lock_version, text: text,
        own: own, shared: shared, share_configured: member,
        selectable: shared && authority.fetch(:personal).enabled,
        can_share: own && authority.fetch(:allowed).include?(actor.id),
        updated_at: row.updated_at.utc.iso8601(6) }
    end

    def recheck!(room, actor, before, rows)
      after = authority!(room, actor)
      raise Errors::InvalidSelection unless after == before
      fresh = visible_scope(room, actor, after).where(id: rows.map(&:id)).index_by(&:id)
      unless rows.all? { |row| fresh[row.id]&.attributes == row.attributes }
        raise Errors::InvalidSelection, "Knowledge changed."
      end
    end
  end
end
