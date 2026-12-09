# frozen_string_literal: true

require "test_helper"

class AiWorkspaceDialogueScheduleTest < ActiveSupport::TestCase
  test "weekday windows use the configured timezone and half-open boundaries" do
    schedule = AiWorkspace::DialogueSchedule.new(timezone: "Asia/Yerevan",
      windows: [[1, 540, 720], [1, 780, 1080]])
    assert_not schedule.open_at?(Time.utc(2026, 12, 7, 4, 59))
    assert schedule.open_at?(Time.utc(2026, 12, 7, 5))
    assert schedule.open_at?(Time.utc(2026, 12, 7, 7, 59, 59))
    assert_not schedule.open_at?(Time.utc(2026, 12, 7, 8))
    assert schedule.open_at?(Time.utc(2026, 12, 7, 9))
    assert_not schedule.open_at?(Time.utc(2026, 12, 7, 14))
    assert_not schedule.open_at?(Time.utc(2026, 12, 8, 5))
    assert_not schedule.open_at?("2026-12-07T05:00:00Z")
  end

  test "daylight saving conversion uses absolute instants without invented local minutes" do
    schedule = AiWorkspace::DialogueSchedule.new(timezone: "Europe/Zurich",
      windows: [[7, 120, 180]])
    # Spring: 02:00–02:59 local does not occur.
    assert_not schedule.open_at?(Time.utc(2026, 3, 29, 0, 59))
    assert_not schedule.open_at?(Time.utc(2026, 3, 29, 1))
    # Autumn: both occurrences of 02:30 local obey the same rule.
    assert schedule.open_at?(Time.utc(2026, 10, 25, 0, 30))
    assert schedule.open_at?(Time.utc(2026, 10, 25, 1, 30))
    assert_not schedule.open_at?(Time.utc(2026, 10, 25, 2))
  end

  test "overnight schedules are explicit and snapshots cannot be mutated" do
    input = [[2, 0, 120], [1, 1320, 1440]]
    schedule = AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC", windows: input)
    input[0][2] = 1
    assert_equal [[1, 1320, 1440], [2, 0, 120]], schedule.windows
    assert schedule.frozen?
    assert schedule.windows.frozen?
    assert schedule.windows.all?(&:frozen?)
    assert schedule.timezone.frozen?
    assert schedule.open_at?(Time.utc(2026, 12, 7, 23))
    assert schedule.open_at?(Time.utc(2026, 12, 8, 1))
    assert_not schedule.open_at?(Time.utc(2026, 12, 8, 2))
  end

  test "invalid ambiguous or unbounded schedules fail closed" do
    [[], [[1, 600, 500]], [[0, 0, 60]], [[8, 0, 60]],
      [[1, -1, 60]], [[1, 0, 1441]], [[1, 0, 0]], [[1, "0", 60]],
      [[1, 0, 60], [1, 59, 120]], [[1, 0, 60], [1, 0, 60]],
      Array.new(29) { [1, 0, 60] }].each do |windows|
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC", windows: windows)
      end
    end
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      AiWorkspace::DialogueSchedule.new(timezone: "Not/A_Timezone", windows: [[1, 0, 60]])
    end
    assert AiWorkspace::DialogueSchedule.new(timezone: "Etc/UTC",
      windows: [[1, 0, 60], [1, 60, 120]]).open_at?(Time.utc(2026, 12, 7, 1))
  end
end
