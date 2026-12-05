# frozen_string_literal: true

# Inactive or active Custom snapshot, independent of effective preference layers.
# Access is enforced by AiWorkspace::RoomCustomWritingPreferences.
class AiRoomCustomWritingPreference < ApplicationRecord
  belongs_to :room
  belongs_to :user

  validates :user_id, uniqueness: { scope: :room_id }
  validates :writing_style, inclusion: { in: AiRoomWritingPreference::WRITING_STYLE_IDS }
  validates :language, inclusion: { in: AiRoomWritingPreference::LANGUAGES }
  validates :tone, inclusion: { in: AiRoomWritingPreference::TONES }

  def public_snapshot
    { profile_id: nil, writing_style: writing_style, language: language, tone: tone }
  end

  def revision
    persisted? ? lock_version + 1 : 0
  end
end
