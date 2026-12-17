# frozen_string_literal: true

module AiWorkspace
  # No effective-preference, grant, provider or message side effects.
  # A later HTTP integration must couple active and Custom writes atomically.
  class RoomCustomWritingPreferences
    class Conflict < StandardError; end

    def self.read(room:, actor:)
      with_access(room, actor) do
        snapshot(AiRoomCustomWritingPreference.find_by(room: room, user: actor))
      end
    end

    def self.write(room:, actor:, attributes:, expected_revision:)
      with_access(room, actor) do
        unless expected_revision.instance_of?(Integer) && expected_revision >= 0 &&
            attributes.instance_of?(Hash) &&
            attributes.keys.to_set == WritingPreferenceLayers::FIELDS.to_set &&
            attributes[:profile_id].nil? &&
            AiRoomWritingPreference::WRITING_STYLE_IDS.include?(attributes[:writing_style])
          raise Errors::InvalidPreset, "Invalid Custom preference request."
        end
        WritingPreferenceLayers.resolve(personal: attributes)
        record = AiRoomCustomWritingPreference.find_or_initialize_by(room: room, user: actor)
        raise Conflict unless record.revision == expected_revision

        record.assign_attributes(attributes.except(:profile_id))
        record.save!
        snapshot(record)
      end
    rescue ActiveRecord::StaleObjectError, ActiveRecord::RecordNotUnique
      raise Conflict
    end

    def self.with_access(room, actor)
      raise Errors::Unauthorized unless room&.persisted? && actor&.persisted?

      Room.uncached do
        room.with_lock do
          raise Errors::Unauthorized unless room.accessible_to?(actor)
          yield
        end
      end
    rescue ActiveRecord::RecordNotFound
      raise Errors::Unauthorized
    end
    private_class_method :with_access

    def self.snapshot(record)
      { configured: record.present?, preference: record&.public_snapshot,
        revision: record&.revision || 0 }
    end
    private_class_method :snapshot
  end
end
