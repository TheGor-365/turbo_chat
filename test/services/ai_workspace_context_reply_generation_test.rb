require "test_helper"
require "minitest/mock"
require "tmpdir"

class AiWorkspaceContextReplyGenerationTest < ActiveSupport::TestCase
  class FakeProvider
    attr_reader :bundle, :hint, :calls

    def initialize
      @calls = 0
    end

    def generate_reply!(bundle, hint:)
      @calls += 1
      @bundle, @hint = bundle, hint
      AiWorkspace::Providers::XaiResponses::Result.new(
        text: "Could you clarify the agreed deadline?", model: "grok-4.3",
        input_tokens: 190, output_tokens: 28, cost_in_usd_ticks: 500_000
      )
    end
  end

  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
    @question = @room.messages.create!(user: @bob,
      body: "Can we agree on a project deadline?")
  end

  def grant(user)
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
  end

  def signed_call(service, access: AiWorkspace::RoomContextAccess.new, **args)
    review = AiWorkspace::PreparedSpendReview.issue_legacy_context!(
      **args.except(:confirmed), access: access,
      personal_revision: AiWorkspace::PersonalEnablement.read(actor: args.fetch(:actor)).revision)
    service.call(**args, prepared_review_token: review.token)
  end

  test "one click explicit consent charges once and returns cited source IDs but posts no message" do
    grant(@alice)
    grant(@bob)
    Dir.mktmpdir("h3g_context") do |dir|
      provider = FakeProvider.new
      ledger = AiWorkspace::LocalBudgetLedger.new(path: File.join(dir, "ledger.json"))
      service = AiWorkspace::ContextReplyGeneration.new(ledger: ledger,
        provider_factory: ->(_key) { provider })
      baseline = Message.count
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        ENV.stub(:fetch, "xai-fake-key-for-test") do
          response = signed_call(service, actor: @alice, room: @room,
            request_id: SecureRandom.uuid, confirmed: "1", hint: "Keep the reply brief.")
          assert_equal "Could you clarify the agreed deadline?", response.text
          assert_equal [@question.id], response.source_ids
          assert_equal "Keep the reply brief.", provider.hint
          assert_equal 1, provider.calls
          assert_equal 500_000, response.cost_ticks
          assert_equal "structural_only_not_fact_checked", response.evidence_review[:assessment]
          assert_equal 0, response.evidence_review[:linked_lines]
        end
      end
      assert_equal baseline, Message.count
      charges = JSON.parse(File.read(File.join(dir, "ledger.json"))).fetch("entries").values
      assert_equal [500_000], charges.map { |value| value.fetch("charged_ticks") }
    end
  end

  test "no consent or revoked peer denies before reservation and provider" do
    grant(@alice)
    Dir.mktmpdir("h3g_closed") do |dir|
      path = File.join(dir, "ledger.json")
      service = AiWorkspace::ContextReplyGeneration.new(
        ledger: AiWorkspace::LocalBudgetLedger.new(path: path))
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        assert_raises(AiWorkspace::Errors::ConsentRequired) do
          service.call(actor: @alice, room: @room,
            request_id: SecureRandom.uuid, confirmed: "1")
        end
        assert_raises(AiWorkspace::Errors::ConsentRequired) do
          service.call(actor: @alice, room: @room,
            request_id: SecureRandom.uuid, confirmed: "0")
        end
      end
      assert_not File.exist?(path)
    end
  end

  test "revocation after reservation but before dispatch releases the full reserve" do
    grant(@alice)
    grant(@bob)
    Dir.mktmpdir("context_pre_dispatch") do |dir|
      path = File.join(dir, "ledger.json")
      ledger = AiWorkspace::LocalBudgetLedger.new(path: path)
      revoke = AiRoomContextConsent.find_by!(room: @room, user: @bob)
      original_reserve = ledger.method(:reserve!)
      ledger.define_singleton_method(:reserve!) do |**args|
        reservation = original_reserve.call(**args)
        revoke.revoke!
        reservation
      end
      [
        [AiWorkspace::ContextReplyGeneration, {}],
        [AiWorkspace::ContextTaskGeneration, { kind: "conversation_summary" }]
      ].each do |service_class, options|
        revoke.grant!
        service = service_class.new(ledger: ledger,
          provider_factory: ->(_key) { flunk "Provider must never be called" })
        service_class.stub(:enabled?, true) do
          assert_no_difference "Message.count" do
            assert_raises(AiWorkspace::Errors::ConsentRequired) do
              signed_call(service, actor: @alice, room: @room, request_id: SecureRandom.uuid,
                confirmed: "1", **options)
            end
          end
        end
      end
      entries = JSON.parse(File.read(path)).fetch("entries").values
      assert_equal 2, entries.size
      assert_equal [0, 0], entries.map { |entry| entry.fetch("charged_ticks") }
      assert entries.all? { |entry| entry.fetch("state") == "settled" }
    end
  end

  test "long or sensitive user hints fail without spending" do
    grant(@alice)
    grant(@bob)
    Dir.mktmpdir("h3g_hint") do |dir|
      path = File.join(dir, "ledger.json")
      service = AiWorkspace::ContextReplyGeneration.new(
        ledger: AiWorkspace::LocalBudgetLedger.new(path: path))
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        ["x" * 701, "unsafe@example.test", "sk-proj-abcdefghijklmnopqrstuvwxyz"].each do |hint|
          assert_raises(AiWorkspace::Errors::InvalidSelection) do
            service.call(actor: @alice, room: @room,
              request_id: SecureRandom.uuid, confirmed: "1", hint: hint)
          end
        end
      end
      assert_not File.exist?(path)
    end
  end

  test "provider is fail closed by default in test and production" do
    assert_not AiWorkspace::ContextReplyGeneration.enabled?
  end
  test "selected evidence is the only provider context, while stale selection costs nothing" do
    grant(@alice)
    grant(@bob)
    @room.messages.create!(user: @bob, body: "Unrelated contract clause.")
    context = AiWorkspace::ReplyContextBuilder.new.build(room: @room, actor: @alice)
    token = AiWorkspace::SourceSelection.issue(
      room: @room, actor: @alice, bundle: context, hint: "")
    Dir.mktmpdir("h3g_selected_reply") do |dir|
      path = File.join(dir, "ledger.json")
      provider = FakeProvider.new
      service = AiWorkspace::ContextReplyGeneration.new(
        ledger: AiWorkspace::LocalBudgetLedger.new(path: path),
        provider_factory: ->(_key) { provider })
      before = Message.count
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          service.call(actor: @alice, room: @room, confirmed: "1", hint: "",
            request_id: SecureRandom.uuid, source_token: token,
            selected_ids: [99_999_999])
        end
        assert_not File.exist?(path)
        assert_equal 0, provider.calls
        ENV.stub(:fetch, "xai-fake-key-for-test") do
          result = signed_call(service, actor: @alice, room: @room, confirmed: "1",
            request_id: SecureRandom.uuid, source_token: token,
            selected_ids: [@question.id])
          assert_equal [@question.id], result.source_ids
          assert_equal [@question.id], provider.bundle.source_ids
          assert_equal 1, provider.calls
        end
      end
      assert_equal before, Message.count
    end
  end


  %w[revoke regrant edit delete].each do |change|
    test "rejects #{change} during inference but settles measured charge" do
      [@alice, @bob].each do |user|
        AiRoomContextConsent.find_or_initialize_by(room: @room, user: user).grant!
      end
      grant = AiRoomContextConsent.find_by!(room: @room, user: @bob)
      source = @question
      room = @room
      actor = @alice
      mutate = lambda do
        case change
        when "revoke"
          grant.revoke!
        when "regrant"
          grant.revoke!
          grant.grant!
        when "edit"
          source.update!(body: "The scope and deadline have changed.")
        when "delete"
          source.destroy!
        end
      end
      provider = FakeProvider.new
      original = provider.method(:generate_reply!)
      provider.define_singleton_method(:generate_reply!) do |bundle, **options|
        result = original.call(bundle, **options)
        mutate.call
        result
      end
      Dir.mktmpdir("pai_transport") do |dir|
        path = File.join(dir, "ledger.json")
        ledger = AiWorkspace::LocalBudgetLedger.new(path: path)
        service = AiWorkspace::ContextReplyGeneration.new(ledger: ledger,
          provider_factory: ->(_key) { provider })
        before = Message.count
        AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
          ENV.stub(:fetch, "xai-fake-key-for-test") do
            error = %w[revoke regrant].include?(change) ?
              AiWorkspace::Errors::ConsentRequired : AiWorkspace::Errors::InvalidSelection
            assert_raises(error) do
              signed_call(service, actor: actor, room: room, request_id: SecureRandom.uuid,
                confirmed: "1")
            end
          end
        end
        assert_equal 1, provider.calls
        assert_equal before - (change == "delete" ? 1 : 0), Message.count
        charges = JSON.parse(File.read(path)).fetch("entries").values
        assert_equal [500_000], charges.map { |entry| entry.fetch("charged_ticks") }
      end
    end
  end


  test "independent transport excludes ungranted own history and keeps manual request semantics" do
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob).grant!
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: @alice).revoke!
    own = @room.messages.create!(user: @alice, body: "Withheld internal project note")
    access = AiWorkspace::RoomContextAccess::Independent.new
    bundle = AiWorkspace::ReplyContextBuilder.new(access: access).build(room: @room, actor: @alice)
    token = AiWorkspace::SourceSelection.issue(room: @room, actor: @alice,
      bundle: bundle, hint: "", access: access)
    Dir.mktmpdir("pai_independent_reply") do |dir|
      path = File.join(dir, "ledger.json")
      provider = FakeProvider.new
      service = AiWorkspace::ContextReplyGeneration.new(access: access,
        ledger: AiWorkspace::LocalBudgetLedger.new(path: path),
        provider_factory: ->(_key) { provider })
      before = Message.count
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        ENV.stub(:fetch, "xai-test-no-network") do
          result = signed_call(service, access: access, actor: @alice, room: @room, confirmed: "1",
            request_id: SecureRandom.uuid, source_token: token, selected_ids: [@question.id])
          assert_equal [@question.id], result.source_ids
          assert_equal [@question.id], provider.bundle.source_ids
          assert_not_includes provider.bundle.rows.map(&:text), own.body
          assert_equal 1, provider.calls
          AiRoomContextConsent.find_by!(room: @room, user: @bob).revoke!
          assert_raises(AiWorkspace::Errors::InvalidSelection) do
            service.call(actor: @alice, room: @room, confirmed: "1",
              request_id: SecureRandom.uuid, source_token: token, selected_ids: [@question.id])
          end
          assert_equal 1, provider.calls
        end
      end
      assert_equal before, Message.count
      charges = JSON.parse(File.read(path)).fetch("entries").values
      assert_equal [500_000], charges.map { |entry| entry.fetch("charged_ticks") }
    end
  end

  test "personal OFF denies before reservation and OFF ON during transport withholds billed output" do
    grant(@alice)
    grant(@bob)
    policy = AiWorkspace::PersonalEnablement
    policy.write(actor: @alice, enabled: false, expected_revision: 0)
    Dir.mktmpdir("personal_context_gate") do |dir|
      path = File.join(dir, "ledger.json")
      provider = FakeProvider.new
      actor = @alice
      original = provider.method(:generate_reply!)
      provider.define_singleton_method(:generate_reply!) do |bundle, **options|
        result = original.call(bundle, **options)
        policy.write(actor: actor, enabled: false, expected_revision: 2)
        policy.write(actor: actor, enabled: true, expected_revision: 3)
        result
      end
      service = AiWorkspace::ContextReplyGeneration.new(
        ledger: AiWorkspace::LocalBudgetLedger.new(path: path),
        provider_factory: ->(_key) { provider })
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        ENV.stub(:fetch, "xai-fixture-no-network") do
          args = {actor: @alice, room: @room, confirmed: "1"}
          assert_raises(AiWorkspace::Errors::ConsentRequired) do
            service.call(**args, request_id: SecureRandom.uuid)
          end
          assert_not File.exist?(path)
          assert_equal 0, provider.calls
          policy.write(actor: @alice, enabled: true, expected_revision: 1)
          assert_raises(AiWorkspace::Errors::InvalidSelection) do
            signed_call(service, **args, request_id: SecureRandom.uuid)
          end
          assert_equal 1, provider.calls
        end
      end
      charges = JSON.parse(File.read(path)).fetch("entries").values
      assert_equal [500_000], charges.map { |entry| entry.fetch("charged_ticks") }
    end
  end
  test "missing malformed forged and cross-request spend reviews never reserve or call provider" do
    grant(@alice)
    grant(@bob)
    Dir.mktmpdir("legacy_receipt_denial") do |dir|
      path = File.join(dir, "ledger.json")
      service = AiWorkspace::ContextReplyGeneration.new(ledger: AiWorkspace::LocalBudgetLedger.new(path: path),
        provider_factory: ->(_key) { flunk "Provider must not be constructed" })
      args = { actor: @alice, room: @room, request_id: SecureRandom.uuid, confirmed: "1" }
      review = AiWorkspace::PreparedSpendReview.issue_legacy_context!(
        **args.except(:confirmed), personal_revision: AiWorkspace::PersonalEnablement.read(actor: @alice).revision)
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        [nil, "", "forged", "x" * 4097].each do |token|
          assert_raises(AiWorkspace::Errors::InvalidSelection) { service.call(**args, prepared_review_token: token) }
        end
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          service.call(**args.merge(request_id: SecureRandom.uuid), prepared_review_token: review.token)
        end
        assert_not File.exist?(path)
      end
    end
  end

  test "review expiry after reservation settles zero and never dispatches" do
    grant(@alice)
    grant(@bob)
    Dir.mktmpdir("legacy_receipt_expiry") do |dir|
      path = File.join(dir, "ledger.json")
      ledger = AiWorkspace::LocalBudgetLedger.new(path: path)
      service = AiWorkspace::ContextReplyGeneration.new(ledger: ledger,
        provider_factory: ->(_key) { flunk "Provider must not be constructed" })
      args = { actor: @alice, room: @room, request_id: SecureRandom.uuid, confirmed: "1" }
      review = AiWorkspace::PreparedSpendReview.issue_legacy_context!(
        **args.except(:confirmed), personal_revision: AiWorkspace::PersonalEnablement.read(actor: @alice).revision)
      test_case = self
      original = ledger.method(:reserve!)
      ledger.define_singleton_method(:reserve!) do |**options|
        reservation = original.call(**options)
        test_case.travel 11.minutes
        reservation
      end
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          service.call(**args, prepared_review_token: review.token)
        end
      end
      row = JSON.parse(File.read(path)).fetch("entries").values.sole
      assert_equal "settled", row.fetch("state")
      assert_equal 0, row.fetch("charged_ticks")
    ensure
      travel_back
    end
  end
  test "default durable ledger shares UUIDs across AI purposes and settles measured cost" do
    grant(@alice)
    grant(@bob)
    provider = FakeProvider.new
    service = AiWorkspace::ContextReplyGeneration.new(provider_factory: ->(_key) { provider })
    args = {actor: @alice, room: @room, confirmed: "1", request_id: SecureRandom.uuid}
    before = Message.count
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      ENV.stub(:fetch, "xai-test-no-network") do
        signed_call(service, **args)
        row = AiUsageReservation.where(user: @alice, room: @room).sole
        assert_equal "reply_proposal", row.purpose
        assert_equal "settled", row.state
        assert_equal 500_000, row.actual_ticks
        assert_equal 500_000, row.allocated_ticks
        assert_raises(AiWorkspace::Errors::BudgetExceeded) { signed_call(service, **args) }
        assert_raises(AiWorkspace::Errors::BudgetExceeded) do
          AiWorkspace::PostgresUsageLedger.new.reserve!(actor: @alice, room: @room,
            request_id: args.fetch(:request_id), purpose: "beautify")
        end
        assert_equal 1, provider.calls
      end
    end
    assert_equal 1, AiUsageReservation.count
    assert_equal before, Message.count
  end

  test "default durable ledger retains unknown cost and releases provably unsent transport" do
    grant(@alice)
    grant(@bob)
    before = Message.count
    [false, true].each do |not_sent|
      provider = Object.new
      provider.define_singleton_method(:generate_reply!) do |*_, **_options|
        raise AiWorkspace::Providers::XaiResponses::ProviderUnavailable.new(request_not_sent: not_sent)
      end
      service = AiWorkspace::ContextReplyGeneration.new(provider_factory: ->(_key) { provider })
      args = {actor: @alice, room: @room, confirmed: "1", request_id: SecureRandom.uuid}
      AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
        ENV.stub(:fetch, "xai-test-no-network") do
          assert_raises(AiWorkspace::Errors::ProviderUnavailable) { signed_call(service, **args) }
          row = AiUsageReservation.find_by!(request_key_hash:
            Digest::SHA256.hexdigest("#{@alice.id}:#{args.fetch(:request_id)}"))
          assert_equal "reply_proposal", row.purpose
          assert_equal(not_sent ? "settled" : "uncertain", row.state)
          assert_equal(not_sent ? 0 : 1_000_000_000, row.allocated_ticks)
          if not_sent
            assert_equal 0, row.actual_ticks
          else
            assert_nil row.actual_ticks
          end
          assert_raises(AiWorkspace::Errors::BudgetExceeded) { signed_call(service, **args) }
        end
      end
    end
    assert_equal before, Message.count
    assert_equal 2, AiUsageReservation.count
  end

  test "default durable ledger settles zero when signed review expires after reservation" do
    grant(@alice)
    grant(@bob)
    ledger = AiWorkspace::PostgresUsageLedger.new
    service = AiWorkspace::ContextReplyGeneration.new(ledger: ledger,
      provider_factory: ->(_key) { flunk "Provider must not be constructed" })
    args = { actor: @alice, room: @room, request_id: SecureRandom.uuid, confirmed: "1" }
    original = ledger.method(:reserve!)
    test_case = self
    ledger.define_singleton_method(:reserve!) do |**options|
      reservation = original.call(**options)
      test_case.travel 11.minutes
      reservation
    end
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      assert_raises(AiWorkspace::Errors::InvalidSelection) { signed_call(service, **args) }
    end
    row = AiUsageReservation.sole
    assert_equal "settled", row.state
    assert_equal 0, row.actual_ticks
    assert_equal 0, row.allocated_ticks
  ensure
    travel_back
  end

  test "legacy provider remains blocked in production even with enabled flag" do
    service = AiWorkspace::ContextReplyGeneration.new(provider_factory: ->(_key) { flunk "Provider must not be constructed" })
    AiWorkspace::ContextReplyGeneration.stub(:enabled?, true) do
      Rails.stub(:env, ActiveSupport::StringInquirer.new("production")) do
        assert_raises(AiWorkspace::Errors::ProviderUnavailable) do
          service.call(actor: @alice, room: @room, request_id: SecureRandom.uuid, confirmed: "1")
        end
      end
    end
    assert_equal 0, AiUsageReservation.count
  end
end
