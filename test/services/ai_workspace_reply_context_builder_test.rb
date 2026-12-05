require "test_helper"

class AiWorkspaceReplyContextBuilderTest < ActiveSupport::TestCase
  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @access = AiWorkspace::RoomContextAccess.new
    @builder = AiWorkspace::ReplyContextBuilder.new
  end

  def grant(user)
    entry = AiRoomContextConsent.find_or_initialize_by(room: @room, user: user)
    entry.grant!
    entry
  end

  test "fail closed without every current private member grant" do
    @room.messages.create!(user: @bob, body: "Can you review this tomorrow?")
    assert_raises(AiWorkspace::Errors::ConsentRequired) do
      @builder.build(room: @room, actor: @alice)
    end
    grant(@alice)
    status = @access.status(room: @room, actor: @alice)
    assert status.enabled
    assert_not status.ready
    assert_equal 1, status.granted
    assert_equal 2, status.members
    assert_raises(AiWorkspace::Errors::ConsentRequired) do
      @builder.build(room: @room, actor: @alice)
    end
    grant(@bob)
    assert @access.status(room: @room, actor: @alice).ready
  end

  test "context includes bounded room-local chronology and never includes attachments or cross-room texts" do
    grant(@alice)
    grant(@bob)
    unrelated = Room.create!(name: "Unrelated public source")
    unrelated.joinables.create!(user: @bob)
    unrelated.messages.create!(user: @bob, body: "No access to this isolated context")
    m1 = @room.messages.create!(user: @bob, body: "The client asked about status.")
    m2 = @room.messages.create!(user: @alice, body: "I am checking the status.")
    m3 = @room.messages.create!(user: @bob, body: "Is there an ETA?")
    reply = @builder.build(room: @room, actor: @alice)
    assert_equal [m1.id, m2.id, m3.id], reply.source_ids
    other_tag = "participant_#{[@alice.id, @bob.id].sort.index(@bob.id) + 1}"
    assert_equal [other_tag, "you", other_tag], reply.rows.map(&:speaker)
    assert_equal reply.rows.sum { |row| row.text.length }, reply.characters
    assert_operator reply.characters, :<=, AiWorkspace::ReplyContextBuilder::MAX_CONTEXT_CHARS
    assert_not_includes reply.rows.map(&:text).join, "isolated context"
    assert reply.rows.all?(&:frozen?)
    assert reply.frozen?
  end

  test "PII and secrets are excluded without logging their values" do
    grant(@alice)
    grant(@bob)
    @room.messages.create!(user: @bob, body: "Email me: unsafe@example.test")
    @room.messages.create!(user: @bob, body: "Can you review the proposal?")
    @room.messages.create!(user: @bob, body: "ghp_abcdefghijklmnopqrstuvwxyz123456789")
    bundle = @builder.build(room: @room, actor: @alice)
    assert_equal ["Can you review the proposal?"], bundle.rows.map(&:text)
    assert_equal 2, bundle.omitted
  end

  test "revoke, leave and public room block all contextual retrieval" do
    grant(@alice)
    other = grant(@bob)
    @room.messages.create!(user: @bob, body: "A project update is required.")
    assert @builder.build(room: @room, actor: @alice)
    other.revoke!
    assert_raises(AiWorkspace::Errors::ConsentRequired) do
      @builder.build(room: @room, actor: @alice)
    end
    other.grant!
    @room.participants.where(user: @alice).delete_all
    assert_raises(AiWorkspace::Errors::Unauthorized) do
      @builder.build(room: @room, actor: @alice)
    end
    public_room = Room.create!(name: "Public consent test")
    public_room.joinables.create!(user: @alice)
    assert_raises(AiWorkspace::Errors::ConsentRequired) do
      @builder.build(room: public_room, actor: @alice)
    end
  end

  test "bounded retrieval will not guess a reply with no incoming text" do
    grant(@alice)
    grant(@bob)
    @room.messages.create!(user: @alice, body: "A note to myself")
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      @builder.build(room: @room, actor: @alice)
    end
  end

  test "retrieves an older matching decision beyond the former 24-message horizon" do
    grant(@alice)
    grant(@bob)
    old = @room.messages.create!(user: @bob,
      body: "Proposal alpha requires a PostgreSQL audit before delivery.")
    33.times do |i|
      @room.messages.create!(user: i.even? ? @alice : @bob,
        body: "Unrelated weather check #{i} with generic filler.")
    end
    latest = @room.messages.create!(user: @bob,
      body: "What is the status of the proposal alpha PostgreSQL audit?")
    bundle = @builder.build(room: @room, actor: @alice)
    assert_includes bundle.source_ids, latest.id
    assert_includes bundle.source_ids, old.id
    assert_equal 7, bundle.retrieval_version
    assert_equal "latest_incoming", bundle.selection_reasons.fetch(latest.id)
    assert_equal "keyword_match", bundle.selection_reasons.fetch(old.id)
    assert_operator bundle.scanned_messages, :>, 24
    assert_operator bundle.characters, :<=, 2_400
    assert_equal bundle.source_ids.sort, bundle.source_ids
    assert bundle.frozen?
    assert bundle.selection_reasons.frozen?
    assert_equal bundle.source_ids.sort, bundle.selection_reasons.keys.sort
  end

  test "author hint changes relevant historical selections without creating any new messages" do
    grant(@alice)
    grant(@bob)
    first = @room.messages.create!(user: @bob,
      body: "Billing reconciliation requires an itemized invoice breakdown.")
    second = @room.messages.create!(user: @bob,
      body: "The release contract has an explicit warranty exclusion.")
    26.times do |i|
      @room.messages.create!(user: @alice,
        body: "Unrelated checkpoint #{i} for discussion.")
    end
    @room.messages.create!(user: @bob, body: "What should we do next?")
    before = Message.count
    with_hint = @builder.build(room: @room, actor: @alice,
      hint: "Focus on billing reconciliation and itemized invoice.")
    assert_includes with_hint.source_ids, first.id
    assert_not_includes with_hint.source_ids, second.id
    assert_equal before, Message.count
    assert_operator with_hint.rows.size, :<=, 9
  end

  test "private identifiers at the tail of an older message cannot enter the request" do
    grant(@alice)
    grant(@bob)
    flagged = @room.messages.create!(user: @bob,
      body: "Invoice reconciliation " + ("safe text " * 70) +
        "unsafe@example.test")
    valid = @room.messages.create!(user: @bob,
      body: "Invoice reconciliation needs line item clarification.")
    25.times do |i|
      @room.messages.create!(user: @alice, body: "Generic step #{i} for review.")
    end
    @room.messages.create!(user: @bob,
      body: "Please clarify invoice reconciliation.")
    bundle = @builder.build(room: @room, actor: @alice)
    assert_includes bundle.source_ids, valid.id
    assert_not_includes bundle.source_ids, flagged.id
    assert bundle.rows.all? { |row| row.text.length <= 420 }
    assert_operator bundle.characters, :<=, 2_400
  end

  test "older departed member content and unrelated rooms remain excluded" do
    grant(@alice)
    grant(@bob)
    outsider = User.create!(email: "context-departed@example.test",
      password: "secure-password-123")
    # A former member's historical message remains in the room, but is not
    # licensed by the two remaining members' consent.
    @room.participants.create!(user: outsider)
    departed = @room.messages.create!(user: outsider,
      body: "Proposal alpha private scope and a confidential schedule.")
    @room.participants.where(user: outsider).delete_all
    27.times do |i|
      @room.messages.create!(user: @alice, body: "Unrelated note #{i}.")
    end
    @room.messages.create!(user: @bob,
      body: "Please check the proposal alpha scope.")
    bundle = @builder.build(room: @room, actor: @alice)
    assert_not_includes bundle.source_ids, departed.id
    assert_not_includes bundle.rows.map(&:text).join(" "), "confidential schedule"
  end

  test "draft retrieval selects only relevant permitted history and never unrelated fallback" do
    grant(@bob)
    withheld = @room.messages.create!(user: @alice,
      body: "Orders quantity internal confidential estimate.")
    relevant = @room.messages.create!(user: @bob,
      body: "Orders quantity omitted by controller filtering; production cause unknown.")
    flagged = @room.messages.create!(user: @bob,
      body: "Orders quantity contact unsafe@example.test")
    unrelated = @room.messages.create!(user: @bob,
      body: "Landing page typography and navigation.")
    builder = AiWorkspace::ReplyContextBuilder.new(access: AiWorkspace::RoomContextAccess::Independent.new)
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      bundle = builder.build(room: @room, actor: @alice,
        draft_text: "orders quantity controller filtering needs investigation.")
      assert_equal [relevant.id], bundle.source_ids
      assert_equal "draft_keyword_match", bundle.selection_reasons.fetch(relevant.id)
      assert_not_includes bundle.source_ids, withheld.id
      assert_not_includes bundle.source_ids, flagged.id
      assert_not_includes bundle.source_ids, unrelated.id
      empty = builder.build(room: @room, actor: @alice, draft_text: "Astronomy telescope.")
      assert_empty empty.rows
      AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
      revoked = builder.build(room: @room, actor: @alice, draft_text: "orders quantity")
      assert_empty revoked.rows
    end
  end

  test "paged history retrieves older relevant facts beyond 240 and remains deterministic" do
    grant(@alice)
    grant(@bob)
    outside = @room.messages.create!(user: @bob,
      body: "Release detail: staging validation is required; production deployment is not approved.")
    246.times do |i|
      @room.messages.create!(user: @alice,
        body: "Daily review checkpoint #{i} for unrelated activity.")
    end
    newest = @room.messages.create!(user: @bob,
      body: "Which release detail is currently confirmed?")
    first = @builder.build(room: @room, actor: @alice)
    second = @builder.build(room: @room, actor: @alice)
    assert_equal first.source_ids, second.source_ids
    assert_includes first.source_ids, newest.id
    assert_includes first.source_ids, outside.id
    assert_equal 248, first.scanned_messages
    assert_equal first, second
    assert_equal "keyword_match", first.selection_reasons.fetch(outside.id)
    assert_operator first.rows.size, :<=, 9
    assert_operator first.characters, :<=, 2_400
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      draft = @builder.build(room: @room, actor: @alice,
        draft_text: "Confirm staging validation before production deployment.")
      assert_includes draft.source_ids, outside.id
      assert_equal "draft_keyword_match", draft.selection_reasons.fetch(outside.id)
      assert_equal 248, draft.scanned_messages
    end
    newest.destroy!
    latest = @builder.build(room: @room, actor: @alice)
    assert_includes latest.source_ids, outside.id
    assert_equal "latest_incoming", latest.selection_reasons.fetch(outside.id)
    assert_equal 247, latest.scanned_messages
  end

  test "pagination with identical timestamps preserves source ordering and excludes unsafe historical bodies" do
    grant(@alice)
    grant(@bob)
    time = Time.current.change(usec: 0)
    old = @room.messages.create!(user: @bob, created_at: time,
      body: "Checkout validation: quantity must be positive, migration not approved.")
    flagged = @room.messages.create!(user: @bob, created_at: time,
      body: "Checkout validation " + ("unrelated text " * 40) + "unsafe@example.test")
    241.times do |i|
      @room.messages.create!(user: @alice, created_at: time,
        body: "Independent layout inspection checkpoint #{i}.")
    end
    incoming = @room.messages.create!(user: @bob, created_at: time,
      body: "Can you confirm checkout validation and quantity requirements?")
    result = @builder.build(room: @room, actor: @alice)
    assert_equal 244, result.scanned_messages
    assert_includes result.source_ids, old.id
    assert_includes result.source_ids, incoming.id
    assert_not_includes result.source_ids, flagged.id
    assert_equal result.source_ids.sort, result.source_ids
    assert_equal result, @builder.build(room: @room, actor: @alice)
  end
  test "short eligible conversation preserves complete long source and trailing negation within existing total cap" do
    grant(@alice)
    grant(@bob)
    detail = "Checkout quantity validation: " + ("inspect permitted parameters and reproduce the HTTP 422; " * 12) +
      "Production deployment is NOT approved. Budget remains unconfirmed."
    old = @room.messages.create!(user: @bob, body: detail)
    incoming = @room.messages.create!(user: @bob, body: "Can you confirm the checkout quantity validation plan?")
    assert_operator detail.length, :>, 420
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      answer = @builder.build(room: @room, actor: @alice)
      assert_equal [old.id, incoming.id], answer.source_ids
      assert_equal detail, answer.rows.first.text
      assert_not answer.rows.first.truncated
      assert_equal 0, answer.omitted
      assert_operator answer.characters, :<=, 2_400
      draft = @builder.build(room: @room, actor: @alice, draft_text: "Checkout quantity validation plan.")
      assert_equal detail, draft.rows.find { |row| row.message_id == old.id }.text
      assert_not draft.rows.any?(&:truncated)
    end
  end

  test "oversized source uses remaining budget and preserves both ends with exact omission provenance" do
    grant(@alice)
    grant(@bob)
    long = "Checkout quantity validation: " + ("repeat the reproduction steps; " * 100) +
      "Production deployment is NOT approved. Price remains unconfirmed."
    source = @room.messages.create!(user: @bob, body: long)
    bundle = @builder.build(room: @room, actor: @alice)
    assert_equal [source.id], bundle.source_ids
    row = bundle.rows.first
    assert row.truncated
    assert_equal 2_400, bundle.characters
    assert_equal long.length, row.source_characters
    assert_equal 2, row.source_spans.size
    assert_equal long[0...row.source_spans.first.last] + AiWorkspace::ContextTextPacking::GAP +
      long[row.source_spans.last.first...row.source_spans.last.last], row.text
    assert_includes row.text, "Production deployment is NOT approved."
    assert row.source_spans.frozen?
    assert row.source_spans.all?(&:frozen?)
    assert_match(/\A[0-9a-f]{64}\z/, row.source_version)
  end
  test "complete short eligible history includes more than nine sources without increasing text budget" do
    grant(@alice)
    grant(@bob)
    sources = 12.times.map do |i|
      @room.messages.create!(user: i.even? ? @bob : @alice,
        body: "Checkout validation check #{i}: evidence pending; production change not approved.")
    end
    secret = @room.messages.create!(user: @bob, body: "Checkout validation unsafe@example.test")
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      answer = @builder.build(room: @room, actor: @alice)
      assert_equal sources.map(&:id), answer.source_ids
      assert_equal sources.map(&:body), answer.rows.map(&:text)
      assert_equal 13, answer.scanned_messages
      assert_equal 1, answer.omitted
      assert_not answer.rows.any?(&:truncated)
      assert_operator answer.characters, :<=, 2_400
      assert_not_includes answer.source_ids, secret.id
      draft = @builder.build(room: @room, actor: @alice, draft_text: "Checkout validation evidence pending.")
      assert_equal answer.source_ids, draft.source_ids
      assert_equal answer.rows, draft.rows
    end
  end

  test "overflow keeps the earlier nine-source fallback and the same text ceiling" do
    grant(@alice)
    grant(@bob)
    17.times do |i|
      @room.messages.create!(user: @bob, body: "Checkout validation checkpoint #{i}; scope unconfirmed.")
    end
    bundle = @builder.build(room: @room, actor: @alice)
    assert_equal 17, bundle.scanned_messages
    assert_equal 9, bundle.rows.size
    assert_equal 8, bundle.omitted
    assert_operator bundle.characters, :<=, 2_400
  end
  test "answer note and own draft retrieve an exact middle fact under unchanged budget without admitting DLP sources" do
    grant(@alice)
    grant(@bob)
    fact = "PostgreSQL migration is NOT approved."
    long = "Checkout investigation. " + ("Record test evidence; " * 90) +
      fact + (" Record test evidence;" * 90) + " Production is NOT authorized."
    source = @room.messages.create!(user: @bob, body: long)
    blocked = @room.messages.create!(user: @bob,
      body: long + " Contact unsafe@example.test.")
    @room.messages.create!(user: @bob, body: "Please clarify the checkout investigation.")
    query = "PostgreSQL migration"
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      result = @builder.build(room: @room, actor: @alice, hint: query)
      row = result.rows.find { |candidate| candidate.message_id == source.id }
      assert_includes row.text, fact
      assert_includes row.text, "Production is NOT authorized."
      assert_equal 3, row.source_spans.size
      assert_not_includes result.source_ids, blocked.id
      assert_operator result.characters, :<=, 2_400
      draft = @builder.build(room: @room, actor: @alice, draft_text: query)
      assert_equal [source.id], draft.source_ids
      assert_includes draft.rows.sole.text, fact
      assert_equal 3, draft.rows.sole.source_spans.size
      assert_equal result, @builder.build(room: @room, actor: @alice, hint: query)
    end
  end
  test "explicit historical selection keeps old unranked sources and all selected rows inside existing cap" do
    grant(@alice)
    grant(@bob)
    oldest = @room.messages.create!(user: @bob,
      body: "PostgreSQL migration is NOT approved; price remains unconfirmed.")
    18.times do |i|
      @room.messages.create!(user: @bob, body: "Weather forecast discussion checkpoint #{i}.")
    end
    own = @room.messages.create!(user: @alice, body: "Record only confirmed engineering evidence.")
    assert_not_includes @builder.build(room: @room, actor: @alice).source_ids, oldest.id
    assert_no_difference ["Message.count", "AiUsageReservation.count"] do
      picked = @builder.build_selected(room: @room, actor: @alice, selected_ids: [own.id, oldest.id])
      assert_equal [oldest.id, own.id], picked.source_ids
      assert_equal [oldest.body, own.body], picked.rows.map(&:text)
      assert_equal 2, picked.scanned_messages
      assert_equal 0, picked.omitted
      assert_equal ["explicit_history_selection"], picked.selection_reasons.values.uniq
      assert_equal picked, @builder.build_selected(room: @room, actor: @alice,
        selected_ids: [oldest.id, own.id])
    end
    long = 16.times.map do |i|
      @room.messages.create!(user: @bob, body: "Check #{i}: " + ("review evidence; " * 24) + " Not approved.")
    end
    bounded = @builder.build_selected(room: @room, actor: @alice, selected_ids: long.map(&:id))
    assert_equal long.map(&:id), bounded.source_ids
    assert_equal 2_400, bounded.characters
    assert bounded.rows.all?(&:truncated)
    assert bounded.rows.all? { |row| row.source_spans.present? && row.source_version.present? }
  end

  test "explicit historical selection denies invalid IDs DLP withheld and cross room without substitution" do
    grant(@bob)
    incoming = @room.messages.create!(user: @bob, body: "Checkout scope requires validation.")
    withheld = @room.messages.create!(user: @alice, body: "Internal estimate not shared.")
    flagged = @room.messages.create!(user: @bob, body: "Contact unsafe@example.test")
    other = Room.create!(name: "Isolated source")
    other.joinables.create!(user: @bob)
    foreign = other.messages.create!(user: @bob, body: "Unrelated authorized-looking evidence.")
    builder = AiWorkspace::ReplyContextBuilder.new(access: AiWorkspace::RoomContextAccess::Independent.new)
    assert_equal [incoming.id], builder.build_selected(room: @room, actor: @alice,
      selected_ids: [incoming.id]).source_ids
    [[], [incoming.id, incoming.id], [incoming.id.to_s], [incoming.id, withheld.id],
      [incoming.id, flagged.id], [incoming.id, foreign.id], [incoming.id, 99_999_999]].each do |ids|
      assert_raises(AiWorkspace::Errors::InvalidSelection) do
        builder.build_selected(room: @room, actor: @alice, selected_ids: ids)
      end
    end
    grant(@alice)
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      builder.build_selected(room: @room, actor: @alice, selected_ids: [withheld.id])
    end
    AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
    assert_raises(AiWorkspace::Errors::InvalidSelection) do
      builder.build_selected(room: @room, actor: @alice, selected_ids: [incoming.id])
    end
  end

end
