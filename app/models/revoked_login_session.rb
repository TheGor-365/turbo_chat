# frozen_string_literal: true

require "digest"

# A logout revokes the exact Rails CookieStore session, not every session of
# the actor. Never store the cookie, session ID, composer text or credentials.
# No TTL: existing session cookies have no enforced absolute expiry.
class RevokedLoginSession < ApplicationRecord
  belongs_to :user

  def self.revoke!(session:, user:)
    digest = digest_for(session)
    raise ArgumentError, "Authenticated logout requires a session ID" unless digest

    create_or_find_by!(session_digest: digest, user_id: user.id)
  end

  def self.revoked?(session:)
    digest = digest_for(session)
    digest.present? && exists?(session_digest: digest)
  end

  def self.digest_for(session)
    return unless session.respond_to?(:id)

    id = session.id
    public_id = id.respond_to?(:public_id) ? id.public_id : id
    return unless public_id.is_a?(String) && public_id.present?

    Digest::SHA256.hexdigest("turbo-chat:revoked-login-session:v1:#{public_id}")
  end
  private_class_method :digest_for
end
