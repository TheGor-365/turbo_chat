# frozen_string_literal: true

module AiWorkspace
  # Strict, optional request-local delta. No persistence or authority changes.
  # Nil is internal absence only; an explicit null/empty wire object is invalid.
  class AnswerRequestPreferences
    FIELDS = %w[writing_style language tone].freeze

    def self.parse!(value)
      unless value.is_a?(Hash) && value.any? && value.keys.all? { |key| FIELDS.include?(key) }
        raise Errors::InvalidSelection, "Invalid Answer writing overrides."
      end
      allowed = {
        "writing_style" => AiRoomWritingPreference::WRITING_STYLE_IDS,
        "language" => AiRoomWritingPreference::LANGUAGES,
        "tone" => AiRoomWritingPreference::TONES
      }
      FIELDS.each_with_object({}) do |key, result|
        next unless value.key?(key)
        item = value[key]
        unless item.instance_of?(String) && allowed.fetch(key).include?(item)
          raise Errors::InvalidSelection, "Invalid Answer writing override."
        end
        result[key] = item.dup.freeze
      end.freeze
    end

    def self.from_params!(value)
      raise Errors::InvalidSelection unless value.is_a?(ActionController::Parameters)
      parse!(value.to_unsafe_h)
    end

    # Base is a validated, normalized full snapshot with string keys.
    def self.merge(base:, delta:)
      effective = base.merge(parse!(delta))
      profile = base.fetch("profile_id")
      if profile
        defaults = ConversationExperienceV1.resolve(profile_id: profile).settings
        if (delta.key?("writing_style") && effective["writing_style"] != defaults.fetch(:writing_style)) ||
            (delta.key?("tone") && effective["tone"] != defaults.fetch(:tone))
          effective["profile_id"] = nil
        end
      end
      effective.transform_values { |value| value.is_a?(String) ? value.dup.freeze : value }.freeze
    end
  end
end
