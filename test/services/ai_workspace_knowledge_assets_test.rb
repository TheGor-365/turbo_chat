# frozen_string_literal: true

require "test_helper"

class AiWorkspaceKnowledgeAssetsTest < ActiveSupport::TestCase
  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob], "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @grant = AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob)
    @grant.grant!
    @service = AiWorkspace::KnowledgeAssets.new
    @text = "Checkout support: validate order quantities against the approved catalogue. No delivery date or price has been agreed."
    @asset = @service.create!(room: @room, actor: @bob, text: @text)
  end

  def share
    @asset = @service.share!(room: @room, actor: @bob, id: @asset.id,
      expected_revision: @asset.reload.lock_version, confirmed: true)
  end

  def prepare(ids = [@asset.id], actor: @alice, room: @room)
    @service.prepare!(room: room, actor: actor, ids: ids)
  end

  def verify(receipt, actor: @alice)
    @service.revalidate!(room: @room, actor: actor, receipt: receipt)
  end

  test "product setup discovers only explicitly shared current room assets without client IDs or writes" do
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: @alice).grant!
    discover = -> { @service.discover_product_setup!(room: @room, actor: @alice) }
    empty = discover.call
    assert_equal 0, empty[:knowledge_count]
    assert_nil empty[:receipt]
    share
    own = @service.create!(room: @room, actor: @alice, text: "Request staging reproduction steps before discussing implementation.")
    own = @service.share!(room: @room, actor: @alice, id: own.id,
      expected_revision: own.lock_version, confirmed: true)
    @service.create!(room: @room, actor: @bob, text: "Private working notes; not approved for sharing.")
    assert_no_difference ["AiKnowledgeAsset.count", "AiDialoguePolicyRevision.count",
      "AiDialogueConsentEvent.count", "AiUsageReservation.count", "Message.count", "Notification.count"] do
      observed = discover.call
      assert_equal 2, observed[:knowledge_count]
      assert_equal [@asset.id, own.id].sort, observed[:receipt].fetch("ids")
      assert_equal prepare([@asset.id, own.id].sort).receipt, observed[:receipt]
      assert_equal [false, false, false], observed.values_at(:provider_called, :budget_reserved, :send_authorized)
      assert_not_includes observed.to_json, @text
      assert observed.frozen?
    end
    receipt = discover.call[:receipt]
    @service.revoke!(room: @room, actor: @bob, id: @asset.id, expected_revision: @asset.lock_version)
    assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(receipt) }
    assert_equal [own.id], discover.call[:receipt].fetch("ids")
    @grant.revoke!
    assert_raises(AiWorkspace::Errors::ConsentRequired) { discover.call }
  end

  test "product setup discovery refuses oversized eligible set and unauthorized rooms without silent omission" do
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: @alice).grant!
    share
    large = @service.create!(room: @room, actor: @bob, text: "a" * 2400)
    large = @service.share!(room: @room, actor: @bob, id: large.id,
      expected_revision: large.lock_version, confirmed: true)
    discover = -> { @service.discover_product_setup!(room: @room, actor: @alice) }
    assert_raises(AiWorkspace::Errors::ContextCapacityExceeded) { discover.call }
    @service.revoke!(room: @room, actor: @bob, id: large.id, expected_revision: large.lock_version)
    AiWorkspace::KnowledgeAssets::MAX_SELECTED.times do |index|
      item = @service.create!(room: @room, actor: @bob, text: "Staging check #{index + 1}: record reproduction result.")
      @service.share!(room: @room, actor: @bob, id: item.id, expected_revision: item.lock_version, confirmed: true)
    end
    assert_raises(AiWorkspace::Errors::ContextCapacityExceeded) { discover.call }
    assert_raises(AiWorkspace::Errors::Unauthorized) do
      @service.discover_product_setup!(room: rooms(:one), actor: @alice)
    end
    @room.participants.find_by!(user: @alice).destroy!
    assert_raises(AiWorkspace::Errors::Unauthorized) { discover.call }
  end

  test "explicit author share is distinct from history grant and receipt contains metadata only" do
    assert_raises(AiWorkspace::Errors::InvalidSelection) { prepare }
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      @service.share!(room: @room, actor: @bob, id: @asset.id,
        expected_revision: @asset.lock_version, confirmed: false)
    end
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      share
      snapshot = prepare
      assert_equal ["K#{@asset.id}"], snapshot.rows.map(&:ref)
      assert_equal [@text], snapshot.rows.map(&:text)
      assert_equal %w[fingerprint ids], snapshot.receipt.keys.sort
      assert_not_includes snapshot.receipt.to_json, @text
      assert_equal snapshot, verify(snapshot.receipt)
      assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(snapshot.receipt, actor: @bob) }
    end
  end

  test "edits revoke share and stale revisions or re-sharing cannot restore prior receipt" do
    share
    first = prepare.receipt
    revision = @asset.lock_version
    @asset = @service.edit!(room: @room, actor: @bob, id: @asset.id,
      expected_revision: revision, text: @text + " Confirm scope before quoting.")
    assert_nil @asset.shared_membership_id
    assert_operator @asset.lock_version, :>, revision
    assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(first) }
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      @service.share!(room: @room, actor: @bob, id: @asset.id, expected_revision: revision, confirmed: true)
    end
    share
    assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(first) }
    second = prepare.receipt
    @asset = @service.revoke!(room: @room, actor: @bob, id: @asset.id, expected_revision: @asset.lock_version)
    share
    assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(second) }
    third = prepare.receipt
    @service.delete!(room: @room, actor: @bob, id: @asset.id, expected_revision: @asset.lock_version)
    assert_not AiKnowledgeAsset.exists?(@asset.id)
    assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(third) }
  end

  test "cross-room IDs and non-owner mutations fail closed without replacement" do
    share
    other = Room.create!(name: "Separate knowledge room", kind: "private_group", is_private: true, owner: @alice)
    other.participants.create!(user: @alice, group_role: "owner")
    assert_raises(AiWorkspace::Errors::InvalidSelection) { prepare(room: other) }
    assert_raises(AiWorkspace::Errors::Unauthorized) do
      @service.revoke!(room: @room, actor: @alice, id: @asset.id, expected_revision: @asset.lock_version)
    end
    assert_raises(AiWorkspace::Errors::Unauthorized) do
      @service.edit!(room: @room, actor: @alice, id: @asset.id, expected_revision: @asset.lock_version, text: "Unapproved replacement.")
    end
    assert_raises(AiWorkspace::Errors::InvalidSelection) { prepare([@asset.id, @asset.id]) }
    assert_raises(AiWorkspace::Errors::InvalidSelection) { prepare([@asset.id.to_s]) }
    assert_raises(AiWorkspace::Errors::InvalidSelection) { prepare([@asset.id, @asset.id + 100_000]) }
    assert_equal @text, prepare.rows.first.text
  end

  test "author grant and personal switch are rechecked and regrant invalidates receipt" do
    share
    first = prepare.receipt
    @grant.revoke!
    assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(first) }
    @grant.grant!
    assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(first) }
    second = prepare.receipt
    personal = AiWorkspace::PersonalEnablement.read(actor: @alice)
    disabled = AiWorkspace::PersonalEnablement.write(actor: @alice, enabled: false, expected_revision: personal.revision)
    assert_raises(AiWorkspace::Errors::ConsentRequired) { verify(second) }
    AiWorkspace::PersonalEnablement.write(actor: @alice, enabled: true, expected_revision: disabled.revision)
    assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(second) }
  end

  test "departure clears share and rejoining never resurrects the old membership receipt" do
    share
    first = prepare.receipt
    @room.participants.find_by!(user: @alice).destroy!
    assert_raises(AiWorkspace::Errors::Unauthorized) { prepare }
    @room.participants.create!(user: @alice)
    assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(first) }
    second = prepare.receipt
    @room.participants.find_by!(user: @bob).destroy!
    assert_nil @asset.reload.shared_membership_id
    assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(second) }
    @room.participants.create!(user: @bob)
    assert_raises(AiWorkspace::Errors::InvalidSelection) { prepare }
    share
    assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(second) }
  end

  test "whole text safety and aggregate capacity never silently omit selected knowledge" do
    assert_raises(ActiveRecord::RecordInvalid) do
      @service.create!(room: @room, actor: @bob, text: "Contact billing at secret@example.test.")
    end
    assert_raises(ActiveRecord::RecordInvalid) do
      @service.create!(room: @room, actor: @bob, text: "a" * 2401)
    end
    share
    second = @service.create!(room: @room, actor: @bob, text: "a" * 2400)
    second = @service.share!(room: @room, actor: @bob, id: second.id,
      expected_revision: second.lock_version, confirmed: true)
    assert_raises(AiWorkspace::Errors::InvalidSelection) { prepare([@asset.id, second.id]) }
    first = prepare.receipt
    @asset.update_columns(body: "Changed without normal validation.")
    assert_raises(AiWorkspace::Errors::InvalidSelection) { verify(first) }
  end
end
