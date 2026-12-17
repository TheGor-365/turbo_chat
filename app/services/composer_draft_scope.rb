# frozen_string_literal: true

require "securerandom"
require "digest"

# A non-authenticating namespace for a browser-local composer draft.
# It is neither a session credential nor an authorization assertion.
# Only the server's current membership may produce a room binding.
class ComposerDraftScope
  SESSION_KEY = "composer_draft_scope_v1"
  NONCE = /\A[0-9a-f]{32}\z/

  def self.clear(session)
    session.delete(SESSION_KEY)
  end

  def self.for_room(session:, actor:, room:, allocate: true)
    return nil unless actor&.id && room&.id

    membership = if room.is_private?
      room.participants.find_by(user_id: actor.id)
    else
      room.joinables.find_by(user_id: actor.id)
    end
    return nil unless membership

    actor_id = actor.id.to_s
    stored = session[SESSION_KEY]
    unless stored.is_a?(Hash) && stored["actor_id"] == actor_id &&
        stored["nonce"].is_a?(String) && NONCE.match?(stored["nonce"])
      return nil unless allocate
      stored = { "actor_id" => actor_id, "nonce" => SecureRandom.hex(16) }
      session[SESSION_KEY] = stored
    end

    # A leave/rejoin creates a different membership, even with the same room ID.
    # Never use this digest to authorize any HTTP operation.
    kind = room.is_private? ? "participant" : "joinable"
    binding = Digest::SHA256.hexdigest([stored.fetch("nonce"), actor_id,
      room.id, kind, membership.id].join(":"))
    { scope: stored.fetch("nonce"), actor_id: actor.id,
      room_id: room.id, room_binding: binding }.freeze
  end
end
