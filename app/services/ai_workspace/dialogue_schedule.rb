# frozen_string_literal: true

module AiWorkspace
  # DIA1c1: validated immutable weekly schedule. A window uses ISO weekday
  # (Monday=1) and half-open local minutes [start, end). Overnight windows
  # must be split explicitly across two days. No implicit always-on fallback.
  # This value object grants no automation, provider or Send permission.
  class DialogueSchedule
    MAX_WINDOWS = 28
    MINUTES_PER_DAY = 1440
    attr_reader :timezone, :windows

    def initialize(timezone:, windows:)
      unless timezone.instance_of?(String) && timezone.bytesize.between?(1, 100) &&
          windows.instance_of?(Array) && windows.size.between?(1, MAX_WINDOWS)
        raise Errors::InvalidSelection, "Invalid dialogue schedule."
      end
      @zone = TZInfo::Timezone.get(timezone)
      @timezone = @zone.identifier.dup.freeze
      @windows = windows.map do |window|
        unless window.instance_of?(Array) && window.size == 3 &&
            window.all? { |value| value.instance_of?(Integer) }
          raise Errors::InvalidSelection, "Invalid dialogue window."
        end
        weekday, start_minute, end_minute = window
        unless weekday.between?(1, 7) && start_minute.between?(0, MINUTES_PER_DAY - 1) &&
            end_minute.between?(1, MINUTES_PER_DAY) && start_minute < end_minute
          raise Errors::InvalidSelection, "Invalid dialogue window."
        end
        window.dup.freeze
      end.sort.freeze
      @windows.each_cons(2) do |left, right|
        if left.first == right.first && left.last > right[1]
          raise Errors::InvalidSelection, "Overlapping dialogue windows."
        end
      end
      freeze
    rescue TZInfo::InvalidTimezoneIdentifier
      raise Errors::InvalidSelection, "Invalid dialogue timezone."
    end

    # Convert an absolute instant into the configured IANA zone. Repeated
    # local minutes at autumn DST are both evaluated by the same rule;
    # missing spring minutes are never synthesized. No scheduling/retry.
    def open_at?(instant)
      return false unless instant.is_a?(Time) || instant.is_a?(ActiveSupport::TimeWithZone)
      local = @zone.utc_to_local(instant.to_time.getutc)
      minute = local.hour * 60 + local.min
      @windows.any? do |weekday, start_minute, end_minute|
        weekday == local.to_date.cwday && start_minute <= minute && minute < end_minute
      end
    end
  end
end
