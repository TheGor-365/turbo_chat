require "test_helper"

class AiWorkspaceContextualDraftReceiptTest < ActiveSupport::TestCase
  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @grant = AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob)
    @grant.grant!
    @source = @room.messages.create!(user: @bob,
      body: "Orders quantity investigation; Friday remains unapproved.")
    @candidate = "I will investigate the orders quantity issue."
  end

  def receipt
    AiWorkspace::ContextualDraftReceipt.capture!(actor: @alice, room: @room,
      source_ids: [@source.id])
  end

  def proof
    AiWorkspace::DraftProvenance.issue(actor: @alice, room: @room,
      source_text: @candidate, workflow: "contextual_draft_edit", draft_context: receipt)
  end

  def origin(token, actor: @alice, room: @room, text: @candidate)
    AiWorkspace::MessageOrigin.verified_ai(token: token, actor: actor,
      room: room, source_text: text)
  end

  test "contextual proof is metadata only and classifies a valid edit without spending or sending" do
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      captured = receipt
      assert_equal %w[fingerprint source_ids], captured.keys.sort
      assert_not_includes captured.to_json, @source.body
      token = proof
      assert_equal "ai_edited", origin(token)
      assert_nil origin(token, actor: @bob)
      assert_nil origin(token, text: "Tampered result.")
      snapshot = AiWorkspace::PersonalEnablement.read(actor: @alice)
      AiWorkspace::PersonalEnablement.write(actor: @alice, enabled: false,
        expected_revision: snapshot.revision)
      assert_equal "ai_edited", origin(token)
    end
  end

  test "edited or deleted source invalidates prior contextual proof" do
    token = proof
    @source.update!(body: "Orders quantity investigation; Monday remains unapproved.")
    assert_nil origin(token)
    newer = proof
    @source.destroy!
    assert_nil origin(newer)
  end

  test "revocation and regrant never restore a previously issued proof" do
    token = proof
    @grant.revoke!
    assert_nil origin(token)
    @grant.grant!
    assert_nil origin(token)
    assert_equal "ai_edited", origin(proof)
  end
end
