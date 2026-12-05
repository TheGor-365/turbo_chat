require "test_helper"
require "minitest/mock"
require_relative "../support/prepared_draft_review_fixture"
require "tmpdir"

class AiManualDraftGenerationTest < ActiveSupport::TestCase
  include PreparedDraftReviewFixture
  class FakeXai
    attr_reader :seen
    def generate!(prepared)
      @seen = prepared
      AiWorkspace::Providers::XaiResponses::Result.new(
        text: "A polished test sentence.", model: "grok-4.3",
        input_tokens: 35, output_tokens: 10, cost_in_usd_ticks: 500_000)
    end
  end

  def setup
    @alice, @bob = users(:one), users(:two)
    @room = Room.create_private_room([@alice, @bob],
      "private_#{[@alice.id, @bob.id].sort.join('_')}")
  end

  test "manual one-draft call rechecks membership and persists metered cost without writing messages" do
    Dir.mktmpdir("h3c_service") do |dir|
      fake = FakeXai.new
      ledger = AiWorkspace::LocalBudgetLedger.new(path: File.join(dir, "ledger.json"))
      service = AiWorkspace::ManualDraftGeneration.new(
        ledger: ledger, provider_factory: ->(_key) { fake })
      original_count = Message.count

      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        ENV.stub(:fetch, "xai-test-only-no-real-key") do
          result = service.call(**signed_draft_args(actor: @alice, room: @room,
            draft_text: "A safe dummy text.", preset_id: "polish_clarity",
            request_id: SecureRandom.uuid, confirmed: "1"))
          assert_equal "A polished test sentence.", result.text
          assert_equal "own_draft", fake.seen.source
          assert_equal 500_000, result.cost_ticks
          details = result.generation_details
          assert_equal "own_draft", details.fetch(:mode)
          assert_equal "polish_clarity", details.fetch(:preset_id)
          assert_equal 0, details.fetch(:source_count)
          assert_equal 35, details.fetch(:input_tokens)
          assert_equal 10, details.fetch(:output_tokens)
          assert_equal 500_000, details.fetch(:cost_ticks)
          assert details.frozen?
          assert_not_includes details.to_json, "A safe dummy text."
          assert_not_includes details.to_json, "A polished test sentence."
        end
      end
      assert_equal original_count, Message.count
      values = JSON.parse(File.read(File.join(dir, "ledger.json"))).fetch("entries").values
      assert_equal [500_000], values.map { |v| v.fetch("charged_ticks") }
    end
  end

  test "missing consent denies before a budget reservation or provider call" do
    Dir.mktmpdir("h3c_consent") do |dir|
      ledger = AiWorkspace::LocalBudgetLedger.new(path: File.join(dir, "ledger.json"))
      service = AiWorkspace::ManualDraftGeneration.new(ledger: ledger)
      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        [nil, "true", "0", true].each do |bad|
          assert_raises(AiWorkspace::Errors::ConsentRequired) do
            service.call(actor: @alice, room: @room,
              draft_text: "Safe dummy.", preset_id: "polish_clarity",
              request_id: SecureRandom.uuid, confirmed: bad)
          end
        end
      end
      assert_not File.exist?(File.join(dir, "ledger.json"))
    end
  end

  test "Spanish translation carries explicit target to trusted provider and never writes messages" do
    Dir.mktmpdir("h3f3_service") do |dir|
      fake = FakeXai.new
      ledger = AiWorkspace::LocalBudgetLedger.new(path: File.join(dir, "ledger.json"))
      service = AiWorkspace::ManualDraftGeneration.new(
        ledger: ledger, provider_factory: ->(_key) { fake })
      count = Message.count
      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        ENV.stub(:fetch, "xai-test-only-no-real-key") do
          service.call(**signed_draft_args(actor: @alice, room: @room,
            draft_text: "Safe synthetic translation.", preset_id: "translate_preserving_tone",
            target_locale: "es", request_id: SecureRandom.uuid, confirmed: "1"))
        end
      end
      assert_equal "translate", fake.seen.operation
      assert_equal "es", fake.seen.target_locale
      assert_equal count, Message.count
      assert File.exist?(File.join(dir, "ledger.json"))
    end
  end

  test "invalid target language is denied before budget reservation" do
    Dir.mktmpdir("h3f3_invalid") do |dir|
      ledger_path = File.join(dir, "ledger.json")
      service = AiWorkspace::ManualDraftGeneration.new(
        ledger: AiWorkspace::LocalBudgetLedger.new(path: ledger_path))
      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          service.call(actor: @alice, room: @room, draft_text: "Safe dummy.",
            preset_id: "translate_preserving_tone", request_id: SecureRandom.uuid,
            confirmed: "1", target_locale: "fr")
        end
      end
      assert_not File.exist?(ledger_path)
    end
  end

  test "conflicting translation parameters refuse before budget reservation or provider call" do
    Dir.mktmpdir("h3c_translation_options") do |dir|
      ledger_path = File.join(dir, "ledger.json")
      service = AiWorkspace::ManualDraftGeneration.new(
        ledger: AiWorkspace::LocalBudgetLedger.new(path: ledger_path),
        provider_factory: ->(_key) { raise "Provider must not be called" })
      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        assert_raises(AiWorkspace::Errors::InvalidSelection) do
          service.call(actor: @alice, room: @room,
            draft_text: "Please translate.", preset_id: "translate_preserving_tone",
            target_locale: "ru", writing_tone: "warm",
            request_id: SecureRandom.uuid, confirmed: "1")
        end
      end
      assert_not File.exist?(ledger_path)
    end
  end

  test "personal OFF blocks only that actor before budget and dispatch" do
    AiWorkspace::PersonalEnablement.write(actor: @alice, enabled: false, expected_revision: 0)
    Dir.mktmpdir("personal_ai") do |dir|
      path = File.join(dir, "ledger.json")
      fake = FakeXai.new
      service = AiWorkspace::ManualDraftGeneration.new(
        ledger: AiWorkspace::LocalBudgetLedger.new(path: path),
        provider_factory: ->(_key) { fake })
      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        ENV.stub(:fetch, "xai-test-only-no-real-key") do
          args = {room: @room, draft_text: "Safe dummy.", preset_id: "polish_clarity", confirmed: "1"}
          assert_raises(AiWorkspace::Errors::ConsentRequired) do
            service.call(**args, actor: @alice, request_id: SecureRandom.uuid)
          end
          assert_not File.exist?(path)
          assert_nil fake.seen
          assert_equal "A polished test sentence.", service.call(**signed_draft_args(
            args.merge(actor: @bob, request_id: SecureRandom.uuid))).text
        end
      end
    end
  end

  test "identical operations with fresh request IDs cannot cause repeat spending in the cooldown" do
    Dir.mktmpdir("draft_duplicate") do |dir|
      path = File.join(dir, "ledger.json")
      now = Time.utc(2026, 11, 29, 12, 0, 0)
      ledger = AiWorkspace::LocalBudgetLedger.new(path: path, clock: -> { now })
      calls = 0
      fake = FakeXai.new
      service = AiWorkspace::ManualDraftGeneration.new(ledger: ledger,
        provider_factory: ->(_key) { calls += 1; fake })
      args = {actor: @alice, room: @room, draft_text: "Safe synthetic draft.",
        preset_id: "polish_clarity", confirmed: "1"}
      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        ENV.stub(:fetch, "xai-test-only-no-real-key") do
          service.call(**signed_draft_args(args.merge(request_id: SecureRandom.uuid)))
          assert_raises(AiWorkspace::Errors::BudgetExceeded) do
            service.call(**signed_draft_args(args.merge(request_id: SecureRandom.uuid)))
          end
          assert_equal 1, calls
          assert_equal 1, JSON.parse(File.read(path)).fetch("entries").size
          service.call(**signed_draft_args(args.merge(writing_tone: "professional", request_id: SecureRandom.uuid)))
          assert_equal 2, calls
          now += 61
          service.call(**signed_draft_args(args.merge(request_id: SecureRandom.uuid)))
          assert_equal 3, calls
          assert_not_includes File.read(path), args.fetch(:draft_text)
        end
      end
    end
  end

  test "contextual dispatch requires enabled flag and fresh approved sources and settles measured cost" do
    grant = AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob)
    grant.grant!
    source = @room.messages.create!(user: @bob, body: "Orders quantity filtering needs investigation.")
    draft = "orders quantity filtering review."
    prepared = AiWorkspace::OwnDraftPreflight.new.prepare(actor: @alice, room: @room,
      draft_text: draft, preset_id: "polish_clarity", approved_preview: true)
    snapshot = AiWorkspace::ContextualDraftPreflight.new.prepare(actor: @alice, room: @room, prepared: prepared)
    Dir.mktmpdir("contextual_dispatch") do |dir|
      path = File.join(dir, "ledger.json")
      ledger = AiWorkspace::LocalBudgetLedger.new(path: path)
      calls = []
      fake = Object.new
      fake.define_singleton_method(:generate_contextual_draft!) do |input, bundle:, room_id:, actor_id:|
        calls << [input.rows.first.text, bundle.source_ids, room_id, actor_id]
        AiWorkspace::Providers::XaiResponses::Result.new(
          text: "Review the orders quantity filtering.", model: "grok-4.3",
          cost_in_usd_ticks: 500_000)
      end
      service = AiWorkspace::ManualDraftGeneration.new(ledger: ledger, provider_factory: ->(_key) { fake })
      args = {actor: @alice, room: @room, draft_text: draft, preset_id: "polish_clarity",
        confirmed: "1", context_snapshot: snapshot}
      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, false) do
          assert_raises(AiWorkspace::Errors::ProviderUnavailable) do
            service.call(**args, request_id: SecureRandom.uuid)
          end
        end
        assert_not File.exist?(path)
        AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
          ENV.stub(:fetch, "xai-test-only-no-real-key") do
            assert_no_difference "Message.count" do
              reviewed = signed_draft_args(args.merge(request_id: SecureRandom.uuid))
              result = service.call(**reviewed)
              assert_equal [source.id], result.source_ids
              assert_equal 500_000, result.cost_ticks
              grant.revoke!
              assert_raises(AiWorkspace::Errors::InvalidSelection) do
                service.call(**reviewed)
              end
            end
          end
        end
      end
      assert_equal [[draft, [source.id], @room.id, @alice.id]], calls
      entries = JSON.parse(File.read(path)).fetch("entries").values
      assert_equal [500_000], entries.map { |entry| entry.fetch("charged_ticks") }
      assert_not_includes File.read(path), draft
    end
  end

  test "contextual edit rejects new commercial amounts even when mentioned in history and records actual cost" do
    AiRoomContextConsent.find_or_initialize_by(room: @room, user: @bob).grant!
    @room.messages.create!(user: @bob, body: "Orders quantity investigation proposed at $1200.")
    draft = "orders quantity investigation. budget not approved."
    prepared = AiWorkspace::OwnDraftPreflight.new.prepare(actor: @alice, room: @room,
      draft_text: draft, preset_id: "polish_clarity", approved_preview: true)
    snapshot = AiWorkspace::ContextualDraftPreflight.new.prepare(actor: @alice, room: @room, prepared: prepared)
    Dir.mktmpdir("contextual_output_guard") do |dir|
      path = File.join(dir, "ledger.json")
      fake = Object.new
      fake.define_singleton_method(:generate_contextual_draft!) do |*args, **kwargs|
        AiWorkspace::Providers::XaiResponses::Result.new(
          text: "The orders quantity investigation is approved at $1200.",
          model: "grok-4.3", cost_in_usd_ticks: 500_000)
      end
      service = AiWorkspace::ManualDraftGeneration.new(
        ledger: AiWorkspace::LocalBudgetLedger.new(path: path), provider_factory: ->(_key) { fake })
      AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
        AiWorkspace::ManualDraftGeneration.stub(:contextual_enabled?, true) do
          ENV.stub(:fetch, "xai-test-only-no-real-key") do
            assert_no_difference "Message.count" do
              assert_raises(AiWorkspace::Errors::ProviderUnavailable) do
                service.call(**signed_draft_args(actor: @alice, room: @room, draft_text: draft,
                  preset_id: "polish_clarity", request_id: SecureRandom.uuid,
                  confirmed: "1", context_snapshot: snapshot))
              end
            end
          end
        end
      end
      entries = JSON.parse(File.read(path)).fetch("entries").values
      assert_equal [500_000], entries.map { |entry| entry.fetch("charged_ticks") }
      assert_equal ["settled"], entries.map { |entry| entry.fetch("state") }
    end
  end

  test "durable draft ledger settles only proven native pre-dispatch timeout at zero" do
    provider = AiWorkspace::Providers::XaiResponses
    service = AiWorkspace::ManualDraftGeneration.new(
      provider_factory: ->(_key) { provider.new(api_key: "xai-test-key-never-real") })
    args = {actor: @alice, room: @room, draft_text: "Safe synthetic draft.",
      preset_id: "professional_client_reply", confirmed: "1"}
    connection = Struct.new(:max_retries).new
    connection.define_singleton_method(:request) { |_request| raise Net::ReadTimeout }
    AiWorkspace::ManualDraftGeneration.stub(:enabled?, true) do
      ENV.stub(:fetch, "xai-test-key-never-real") do
        assert_no_difference "Message.count" do
          Net::HTTP.stub(:start, ->(*_args, **_options, &_block) { raise Net::OpenTimeout }) do
            assert_raises(AiWorkspace::Errors::ProviderUnavailable) do
              service.call(**signed_draft_args(args.merge(request_id: SecureRandom.uuid)))
            end
          end
          first = AiUsageReservation.order(:id).last
          assert_equal "settled", first.state
          assert_equal 0, first.actual_ticks
          assert_equal 0, first.allocated_ticks

          Net::HTTP.stub(:start, ->(*_args, **_options, &block) { block.call(connection) }) do
            assert_raises(AiWorkspace::Errors::ProviderUnavailable) do
              service.call(**signed_draft_args(args.merge(draft_text: "Different safe synthetic draft.",
                request_id: SecureRandom.uuid)))
            end
          end
          second = AiUsageReservation.order(:id).last
          assert_equal "uncertain", second.state
          assert_nil second.actual_ticks
          assert_equal AiWorkspace::PostgresUsageLedger::REQUEST_TICKS, second.allocated_ticks
          assert_equal 0, first.reload.actual_ticks
        end
      end
    end
  end

  test "provider stays blocked in test and production even with a secret present" do
    assert_not AiWorkspace::ManualDraftGeneration.enabled?
  end
end
