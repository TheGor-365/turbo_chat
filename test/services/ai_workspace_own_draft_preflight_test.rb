require "test_helper"

class AiWorkspaceOwnDraftPreflightTest < ActiveSupport::TestCase
  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @preflight = AiWorkspace::OwnDraftPreflight.new
  end

  test "manual preflight prepares only an authorized author's own draft" do
    prepared = @preflight.prepare(actor: @alice, room: @room,
      draft_text: "Please review this draft.", preset_id: "polish_clarity",
      approved_preview: true)
    assert_equal "own_draft", prepared.source
    assert_equal 1, prepared.rows.size
    assert_nil prepared.rows.first.source_id
    assert_equal "Please review this draft.", prepared.rows.first.text
    assert_not AiWorkspace::Gateway.configured?
    assert_raises(AiWorkspace::Gateway::ProviderUnavailable) do
      AiWorkspace::Gateway.generate!(prepared)
    end
  end

  test "preflight refuses absent or untrusted approval" do
    [false, nil, "true", 1].each do |approved|
      assert_raises(AiWorkspace::Errors::ConsentRequired) do
        @preflight.prepare(actor: @alice, room: @room,
          draft_text: "Own draft", preset_id: "polish_clarity",
          approved_preview: approved)
      end
    end
  end

  test "each bundled preset prepares only the own draft with its exact operation" do
    AiWorkspace::PresetRegistry.bundled.all.each do |preset|
      target = preset.operation == "translate" ? "ru" : nil
      prepared = @preflight.prepare(actor: @alice, room: @room,
        draft_text: "Synthetic own draft.", preset_id: preset.id,
        target_locale: target, approved_preview: true)
      assert_equal "own_draft", prepared.source
      assert_equal preset.operation, prepared.operation
      assert_equal preset.snapshot, prepared.preset_snapshot
      assert_equal target, prepared.target_locale
      assert_nil prepared.rows.first.source_id
      assert_equal "Synthetic own draft.", prepared.rows.first.text
    end
  end

  test "Spanish translation prepares only the unsent draft and explicit target" do
    prepared = @preflight.prepare(actor: @alice, room: @room,
      draft_text: "Review the order before estimating.", preset_id: "translate_preserving_tone",
      target_locale: "es", approved_preview: true)
    assert_equal "own_draft", prepared.source
    assert_equal "translate", prepared.operation
    assert_equal "es", prepared.target_locale
    assert_nil prepared.writing_language
    assert_nil prepared.writing_tone
    assert_nil prepared.rows.first.source_id
    assert_equal "Review the order before estimating.", prepared.rows.first.text
  end

  test "translation target must be explicit and other styles reject locale injection" do
    [nil, "", "fr", "EN", 7, ["ru"]].each do |invalid|
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        @preflight.prepare(actor: @alice, room: @room,
          draft_text: "Own draft", preset_id: "translate_preserving_tone",
          target_locale: invalid, approved_preview: true)
      end
    end
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      @preflight.prepare(actor: @alice, room: @room,
        draft_text: "Own draft", preset_id: "friendly",
        target_locale: "ru", approved_preview: true)
    end
  end

  test "translation rejects conflicting generation options before any paid preflight" do
    [{writing_language: "auto"}, {writing_language: "en"},
      {writing_tone: "neutral"}, {writing_tone: "warm"}].each do |options|
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        @preflight.prepare(actor: @alice, room: @room,
          draft_text: "Translate my own text.", preset_id: "translate_preserving_tone",
          target_locale: "ru", approved_preview: true, **options)
      end
    end
  end

  test "preflight denies revoked membership even when author confirmed" do
    @room.participants.where(user: @alice).delete_all
    assert_raises(AiWorkspace::Errors::Unauthorized) do
      @preflight.prepare(actor: @alice, room: @room,
        draft_text: "Own draft", preset_id: "polish_clarity",
        approved_preview: true)
    end
  end

  test "preflight rejects empty oversized and secret-like texts without outbound calls" do
    ["", "x" * 5001].each do |draft|
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        @preflight.prepare(actor: @alice, room: @room,
          draft_text: draft, preset_id: "polish_clarity", approved_preview: true)
      end
    end
    prepared = @preflight.prepare(actor: @alice, room: @room,
      draft_text: "Contact me at demo@example.test", preset_id: "polish_clarity",
      approved_preview: true)
    assert_includes prepared.rows.first.warnings, :possible_email
    assert_not AiWorkspace::Gateway.configured?
  end
end
