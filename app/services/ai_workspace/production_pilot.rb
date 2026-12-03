# frozen_string_literal: true

module AiWorkspace
  # Explicit fail-closed pilot policy. No provider calls or budget mutations.
  class ProductionPilot
    def self.enabled?
      Rails.env.production? && ENV["XAI_PRODUCTION_ENABLED"] == "1" &&
        user_ids.any? && AiUsageReservation.table_exists? &&
        AiUsageReservation.column_names.include?("operation_fingerprint") &&
        RoomContextAccess.available?
    rescue ActiveRecord::ActiveRecordError
      false
    end

    def self.allowed?(actor:)
      enabled? && actor&.persisted? && user_ids.include?(actor.id)
    end

    def self.authorize!(actor:)
      return true unless Rails.env.production?
      raise Errors::Unauthorized, "AI pilot unavailable." unless allowed?(actor: actor)
      true
    end

    def self.user_ids
      raw = ENV["XAI_PRODUCTION_USER_IDS"].to_s
      return [] unless raw.bytesize.between?(1, 2048) && raw.match?(/\A[1-9][0-9]*(?:,[1-9][0-9]*)*\z/)
      raw.split(",").map(&:to_i).uniq
    end
  end
end
