# frozen_string_literal: true

require "json"
require "net/http"
require "openssl"

module AiWorkspace
  module Providers
    # H3b: isolated, testable xAI Responses transport. This is NOT called by
    # Gateway or any HTTP controller until a separate consent/budget gate exists.
    # Do not turn this into a general endpoint or accept a caller-supplied URL.
    class XaiResponses
      ENDPOINT = URI("https://api.x.ai/v1/responses")
      MODEL = "grok-4.3"
      OUTPUT_TOKENS = 800
      OPEN_TIMEOUT = 15
      MAX_RESPONSE_BYTES = 64_000
      RETENTION_STATES = %w[enabled disabled missing invalid].freeze
      SystemInstruction = DraftPromptV1::POLISH
      Result = Struct.new(:text, :model, :input_tokens, :output_tokens,
        :cost_in_usd_ticks, :request_metadata, keyword_init: true)

      class ProviderUnavailable < StandardError
        attr_reader :reason, :http_status

        def initialize(message = "Provider unavailable.", reason: "unknown", http_status: nil,
          request_not_sent: false)
          super(message)
          @reason = reason
          @http_status = http_status
          @request_not_sent = request_not_sent == true
        end

        def request_not_sent?
          @request_not_sent
        end
      end

      def initialize(api_key:, transport: nil)
        raise ProviderUnavailable, "Provider unavailable." unless api_key.is_a?(String) &&
          api_key.start_with?("xai-") && api_key.bytesize.between?(12, 512)

        @api_key = api_key
        @transport = transport
      end

      # Pure compiler shared by authorized preview and paid dispatch.
      # Contains no credential, authorization header, network or ledger action.
      # Callers must independently authorize the prepared input.
      def self.compile_own_draft(prepared)
        draft, prompt = validate_prepared!(prepared)
        # B02.5 bounded evaluation: change only professional own-draft effort.
        # This feature-branch experiment is not production acceptance.
        effort = %w[polish_clarity professional_client_reply].include?(prepared.preset_snapshot.fetch("id")) ? "low" : "none"
        body = JSON.generate(
          model: MODEL,
          input: [
            { role: "system", content: prompt },
            { role: "user", content: draft }
          ],
          store: false, tools: [], max_output_tokens: OUTPUT_TOKENS,
          reasoning: { effort: effort }
        ).freeze
        {
          body: body, draft: draft.freeze, model: MODEL,
          request_envelope: request_envelope!(body),
          request_metadata: draft_request_metadata(prepared, effort, system_instruction: prompt)
        }.freeze
      end

      def generate!(prepared)
        compiled = self.class.compile_own_draft(prepared)
        draft = compiled.fetch(:draft)
        metadata = compiled.fetch(:request_metadata)
        effort = metadata.fetch(:reasoning_effort)
        request = Net::HTTP::Post.new(ENDPOINT.request_uri)
        request["Authorization"] = "Bearer #{@api_key}"
        request["Content-Type"] = "application/json"
        request["Accept"] = "application/json"
        request.body = compiled.fetch(:body)

        response = @transport ? @transport.call(request) : send_request(request)
        validate_http_response!(response)
        body = response.body
        fail_provider!("response_size") unless body.is_a?(String) &&
          body.bytesize.between?(1, MAX_RESPONSE_BYTES)
        result = parse_response(JSON.parse(body), request_metadata: metadata)
        if Rails.env.development?
          Rails.logger.info({ event: "ai_own_draft_result", model: MODEL,
            preset: prepared.preset_snapshot.fetch("id"), reasoning_effort: effort,
            unchanged: result.text == draft, input_characters: draft.length,
            output_characters: result.text.length, input_tokens: result.input_tokens,
            output_tokens: result.output_tokens, cost_ticks: result.cost_in_usd_ticks,
            source_count: 0 }.to_json)
        end
        result
      rescue JSON::ParserError
        fail_provider!("invalid_json")
      rescue Net::OpenTimeout
        fail_provider!("connect_timeout")
      rescue Net::ReadTimeout
        fail_provider!("read_timeout")
      rescue OpenSSL::SSL::SSLError
        fail_provider!("tls_error")
      rescue SocketError
        fail_provider!("dns_error")
      rescue Timeout::Error, IOError, SystemCallError
        fail_provider!("transport_error")
      end

      # Pure contextual transport compiler, shared by review and dispatch.
      def self.compile_contextual_draft(prepared, bundle:, room_id:, actor_id:, knowledge: nil, room_instruction: nil)
        input = DraftPromptV1.contextual_input(prepared: prepared, bundle: bundle,
          room_id: room_id, actor_id: actor_id, knowledge: knowledge, room_instruction: room_instruction)
        body = JSON.generate(model: MODEL,
          input: [
            { role: "system", content: input.fetch(:system_instruction) },
            { role: "user", content: input.fetch(:user_content) }
          ],
          store: false, tools: [], max_output_tokens: OUTPUT_TOKENS,
          reasoning: { effort: "none" }).freeze
        { body: body, model: MODEL,
          request_envelope: request_envelope!(body),
          request_metadata: draft_request_metadata(prepared, "none",
            contextual: true, knowledge: !knowledge.nil?, room_instruction: !room_instruction.nil?,
            system_instruction: input.fetch(:system_instruction)) }.freeze
      end

      # Internal adapter only. Caller must enforce current author grants,
      # budget, explicit request consent and post-response revalidation.
      def generate_contextual_draft!(prepared, bundle:, room_id:, actor_id:, knowledge: nil, room_instruction: nil)
        transport = self.class.compile_contextual_draft(prepared, bundle: bundle,
          room_id: room_id, actor_id: actor_id, knowledge: knowledge, room_instruction: room_instruction)
        request = Net::HTTP::Post.new(ENDPOINT.request_uri)
        request["Authorization"] = "Bearer #{@api_key}"
        request["Content-Type"] = "application/json"
        request["Accept"] = "application/json"
        request.body = transport.fetch(:body)
        response = @transport ? @transport.call(request) : send_request(request)
        raise ProviderUnavailable, "Provider unavailable." unless response.code.to_s == "200"
        body = response.body
        raise ProviderUnavailable, "Provider unavailable." unless body.is_a?(String) &&
          body.bytesize.between?(1, MAX_RESPONSE_BYTES)
        parse_response(JSON.parse(body), request_metadata: transport.fetch(:request_metadata))
      rescue JSON::ParserError, Timeout::Error, IOError, SystemCallError, SocketError,
        OpenSSL::SSL::SSLError
        raise ProviderUnavailable, "Provider unavailable."
      end

      # Context is supplied only by server-side, membership-scoped retrieval.
      # The model sees bounded excerpts as untrusted user data, not tools or
      # independent authority over the conversation.
      # Pure legacy transport compiler: the eventual spend review and the
      # actual dispatch must consume the identical code-owned request body.
      def self.compile_reply(bundle, hint: nil, room_instruction: nil)
        validate_context_bundle!(bundle)
        user_content = AiWorkspace::ContextReplyPromptV1.user_input(bundle: bundle, hint: hint,
          room_instruction: room_instruction)
        body = JSON.generate(
          model: MODEL,
          input: [
            { role: "system", content: AiWorkspace::ContextReplyPromptV1::SYSTEM },
            { role: "user", content: user_content }
          ],
          store: false, tools: [], max_output_tokens: 384,
          reasoning: { effort: "none" }
        ).freeze
        { body: body, model: MODEL, request_envelope: request_envelope!(body) }.freeze
      rescue AiWorkspace::Errors::InvalidSelection
        raise ProviderUnavailable, "Provider unavailable."
      end

      def generate_reply!(bundle, hint: nil, room_instruction: nil)
        transport = self.class.compile_reply(bundle, hint: hint, room_instruction: room_instruction)
        request = Net::HTTP::Post.new(ENDPOINT.request_uri)
        request["Authorization"] = "Bearer #{@api_key}"
        request["Content-Type"] = "application/json"
        request["Accept"] = "application/json"
        request.body = transport.fetch(:body)
        response = @transport ? @transport.call(request) : send_request(request)
        raise ProviderUnavailable, "Provider unavailable." unless response.code.to_s == "200"
        body = response.body
        raise ProviderUnavailable, "Provider unavailable." unless body.is_a?(String) &&
          body.bytesize.between?(1, MAX_RESPONSE_BYTES)
        parse_response(JSON.parse(body))
      rescue JSON::ParserError, Timeout::Error, IOError, SystemCallError, SocketError,
        OpenSSL::SSL::SSLError, AiWorkspace::Errors::InvalidSelection
        raise ProviderUnavailable, "Provider unavailable."
      end

      # Only a tiny set of code-owned, versioned business tasks may use
      # the same approved context. No user-provided prompt, arbitrary URLs,
      # model selection, external tools, or automatic publishing.
      def self.compile_context_task(bundle, kind:, hint: nil, room_instruction: nil)
        validate_context_bundle!(bundle)
        spec = AiWorkspace::ConversationTaskV1.fetch!(kind)
        user_content = AiWorkspace::ConversationTaskV1.user_input(
          bundle: bundle, kind: kind, hint: hint, room_instruction: room_instruction
        )
        body = JSON.generate(
          model: MODEL,
          input: [
            { role: "system", content: spec.fetch(:system) },
            { role: "user", content: user_content }
          ],
          store: false, tools: [], max_output_tokens: spec.fetch(:max_output_tokens),
          reasoning: { effort: "none" }
        ).freeze
        { body: body, model: MODEL, request_envelope: request_envelope!(body) }.freeze
      rescue AiWorkspace::Errors::InvalidSelection
        raise ProviderUnavailable, "Provider unavailable."
      end

      def generate_context_task!(bundle, kind:, hint: nil, room_instruction: nil)
        transport = self.class.compile_context_task(bundle, kind: kind, hint: hint, room_instruction: room_instruction)
        request = Net::HTTP::Post.new(ENDPOINT.request_uri)
        request["Authorization"] = "Bearer #{@api_key}"
        request["Content-Type"] = "application/json"
        request["Accept"] = "application/json"
        request.body = transport.fetch(:body)
        response = @transport ? @transport.call(request) : send_request(request)
        raise ProviderUnavailable, "Provider unavailable." unless response.code.to_s == "200"
        body = response.body
        raise ProviderUnavailable, "Provider unavailable." unless body.is_a?(String) &&
          body.bytesize.between?(1, MAX_RESPONSE_BYTES)
        parse_response(JSON.parse(body))
      rescue JSON::ParserError, Timeout::Error, IOError, SystemCallError, SocketError,
        OpenSSL::SSL::SSLError, AiWorkspace::Errors::InvalidSelection
        raise ProviderUnavailable, "Provider unavailable."
      end

      # The S3 contract supplies code-owned instructions and approved excerpts.
      # Never accept raw browser model prompts. No server tools or auto-send.
      # Pure Answer transport compiler shared by preview review and dispatch.
      def self.compile_answer(compiled)
        unless compiled.is_a?(AiWorkspace::GenerationInputContract::Compiled) &&
            compiled.mode == "answer" && compiled.provider_called == false &&
            compiled.message_sent == false &&
            compiled.source_ids.is_a?(Array) && compiled.source_ids.any?
          raise ProviderUnavailable, "Invalid compiled generation request."
        end
        body = JSON.generate(model: MODEL,
          input: [
            { role: "system", content: compiled.system_instruction },
            { role: "user", content: compiled.user_content }
          ],
          store: false, tools: [], max_output_tokens: 384,
          reasoning: { effort: "none" }).freeze
        { body: body, model: MODEL, request_envelope: request_envelope!(body), request_metadata: {
          reasoning_effort: "none", max_output_tokens: 384,
          prompt_version: compiled.version, provider_storage: false,
          external_tools: false, room_instructions_included: true
        }.freeze }.freeze
      end

      def generate_compiled!(compiled)
        transport = self.class.compile_answer(compiled)
        request = Net::HTTP::Post.new(ENDPOINT.request_uri)
        request["Authorization"] = "Bearer #{@api_key}"
        request["Content-Type"] = "application/json"
        request["Accept"] = "application/json"
        request.body = transport.fetch(:body)
        response = @transport ? @transport.call(request) : send_request(request)
        raise ProviderUnavailable, "Provider unavailable." unless response.code.to_s == "200"
        body = response.body
        raise ProviderUnavailable, "Provider unavailable." unless body.is_a?(String) &&
          body.bytesize.between?(1, MAX_RESPONSE_BYTES)
        parse_response(JSON.parse(body), request_metadata: transport.fetch(:request_metadata))
      rescue JSON::ParserError, Timeout::Error, IOError, SystemCallError, SocketError,
        OpenSSL::SSL::SSLError
        raise ProviderUnavailable, "Provider unavailable."
      end

      # Internal one-wire transport used only after the orchestrator owns a
      # newly committed intent. Recheck the strict envelope and HMAC without
      # recompiling/altering bytes. As for other adapter methods, this is not
      # an authorization, settlement or retry API.
      def generate_live_dialogue_wire!(prepared)
        unless prepared.instance_of?(DialogueLiveRequestBinding::Prepared) &&
            DialoguePaidRequestBinding.build!(body: prepared.body, **prepared.scope) == prepared.binding
          raise ProviderUnavailable.new(reason: "invalid_dialogue_binding", request_not_sent: true)
        end
        transport = @transport
        api_key = @api_key.dup.freeze
        unless transport || XaiResponses.send(:current_profile?, prepared, api_key)
          raise ProviderUnavailable.new(reason: "profile_not_current", request_not_sent: true)
        end
        request = Net::HTTP::Post.new(ENDPOINT.request_uri, transport ? {} : { "Accept-Encoding" => "identity" })
        request["Authorization"] = "Bearer #{api_key}"
        request["Content-Type"] = "application/json"
        request["Accept"] = "application/json"
        request.body = prepared.body
        body = if transport
          response = transport.call(request)
          validate_http_response!(response)
          response.body
        else
          raw, peer, retention = live_response_body(request)
          raw
        end
        data = parse_live_body(body)
        # No raw provider ID or body is retained. A transport label is
        # diagnostic, not proof of account billing or provider provenance.
        provider_id = data["id"] if data.is_a?(Hash)
        id_hmac = if provider_id.is_a?(String) && /\A[\x21-\x7e]{1,200}\z/.match?(provider_id)
          key = Rails.application.key_generator.generate_key("ai-dialogue-provider-response-id-v1", 32)
          OpenSSL::HMAC.hexdigest("SHA256", key, provider_id).freeze
        end
        result = parse_response(data, request_metadata: {
          live_response_origin: transport ? "fixture_transport" : "http_observed",
          provider_response_id_hmac: id_hmac
        }.freeze)
        return result if transport
        fail_provider!("missing_response_identity") unless id_hmac
        fail_provider!("profile_not_current") unless XaiResponses.send(:current_profile?, prepared, api_key)
        key = Rails.application.key_generator.generate_key("ai-dialogue-tls-body-v1", 32)
        evidence = {peer_sha256: peer, retention: retention, body_hmac: OpenSSL::HMAC.hexdigest("SHA256", key, body).freeze}
        evidence[:mac] = XaiResponses.send(:exchange_mac, prepared, result, evidence, api_key)
        sealed = result.dup
        sealed.text = result.text.dup.freeze
        sealed.request_metadata = result.request_metadata.merge(tls_evidence: evidence.freeze).freeze
        sealed.freeze
      rescue Errors::InvalidSelection
        raise ProviderUnavailable.new(reason: "invalid_dialogue_binding")
      rescue JSON::ParserError, Timeout::Error, IOError, SystemCallError, SocketError,
        OpenSSL::SSL::SSLError, Net::HTTPBadResponse, Net::ProtocolError
        raise ProviderUnavailable.new(reason: "dialogue_response_unavailable")
      end

      # Server evidence only. Never confers settlement or delivery authority.
      def self.live_evidence_valid?(prepared:, result:)
        return false unless prepared.instance_of?(DialogueLiveRequestBinding::Prepared) &&
          result.instance_of?(Result) && result.request_metadata.instance_of?(Hash) &&
          result.request_metadata[:live_response_origin] == "http_observed"
        proof = result.request_metadata[:tls_evidence]
        return false unless proof.instance_of?(Hash) && proof.size == 4 && RETENTION_STATES.include?(proof[:retention]) &&
          [proof[:peer_sha256], proof[:body_hmac], proof[:mac],
            result.request_metadata[:provider_response_id_hmac]].all? { |v| v.instance_of?(String) && /\A[0-9a-f]{64}\z/.match?(v) }
        api_key = ENV["XAI_API_KEY"].to_s.freeze
        return false unless current_profile?(prepared, api_key) &&
          DialoguePaidRequestBinding.build!(body: prepared.body, **prepared.scope) == prepared.binding &&
          prepared.metadata[:request_hmac] == prepared.binding[:request_hmac]
        exchange_matches?(prepared, result, proof, api_key)
      rescue Errors::InvalidSelection, JSON::GeneratorError, KeyError, XaiAccountProfileVerifier::VerificationFailed
        false
      end

      def self.current_profile?(prepared, api_key)
        return false if api_key.empty? || ENV["XAI_API_KEY"] != api_key
        profile = DialogueProviderProfileStore.new.observe_current
        profile[:status] == :verified && profile[:zdr_status] == "zdr" && profile[:provider_identity_verified] &&
          profile[:model_access_verified] && profile[:profile_fingerprint] == prepared.scope.fetch(:provider_profile_fingerprint) &&
          ENV["XAI_API_KEY"] == api_key
      end

      def self.exchange_matches?(prepared, result, proof, api_key)
        ActiveSupport::SecurityUtils.secure_compare(exchange_mac(prepared, result, proof, api_key), proof[:mac])
      end

      def self.exchange_mac(prepared, result, proof, api_key)
        identity = [2, ENDPOINT.to_s, proof.fetch(:retention), prepared.binding.fetch(:request_hmac),
          prepared.metadata.fetch(:reservation_id), prepared.scope.fetch(:provider_profile_fingerprint),
          XaiAccountProfileVerifier.credential_fingerprint(api_key), proof.fetch(:peer_sha256),
          proof.fetch(:body_hmac), result.request_metadata.fetch(:provider_response_id_hmac),
          result.model, result.text, result.input_tokens, result.output_tokens, result.cost_in_usd_ticks]
        key = Rails.application.key_generator.generate_key("ai-dialogue-tls-evidence-v1", 32)
        OpenSSL::HMAC.hexdigest("SHA256", key, JSON.generate(identity)).freeze
      end
      private_class_method :exchange_matches?, :exchange_mac, :current_profile?

      private

      def self.request_envelope!(body)
        ProviderRequestEnvelope.inspect!(body: body, expected_model: MODEL)
      rescue Errors::InvalidSelection
        # Compilation is local; this specific failure proves no transport.
        raise ProviderUnavailable.new("Request envelope unavailable.",
          reason: "invalid_request_envelope", request_not_sent: true)
      end
      private_class_method :request_envelope!

      def self.validate_context_bundle!(bundle)
        raise ProviderUnavailable, "Provider unavailable." unless
          bundle.is_a?(AiWorkspace::ReplyContextBuilder::Bundle) &&
          bundle.version == AiWorkspace::ReplyContextBuilder::VERSION &&
          bundle.rows.size.between?(1, AiWorkspace::ReplyContextBuilder::MAX_MESSAGES) &&
          bundle.rows.any? { |row| row.speaker != "you" }

        bundle.rows.each do |row|
          unless row.message_id.is_a?(Integer) && row.message_id.positive? &&
              row.speaker.is_a?(String) && row.speaker.match?(/\A(?:you|participant_[1-9]\d*)\z/) &&
              row.text.is_a?(String) &&
              row.text.length.between?(1, AiWorkspace::ReplyContextBuilder::MAX_MESSAGE_CHARS)
            raise ProviderUnavailable, "Provider unavailable."
          end
          inspected = AiWorkspace::Preprocessors::Text.call(row.text)
          raise ProviderUnavailable, "Provider unavailable." unless inspected.warnings.empty?
        end

      end

      private_class_method :validate_context_bundle!

      def self.validate_prepared!(prepared)
        unless prepared.is_a?(AiWorkspace::ContentPipeline::Prepared) &&
            prepared.source == "own_draft" &&
            prepared.rows.size == 1 && prepared.rows.first.source_id.nil?
          raise ProviderUnavailable, "Provider unavailable."
        end

        selected_id = prepared.preset_snapshot["id"]
        preset = AiWorkspace::PresetRegistry.bundled.fetch(selected_id)
        unless preset.operation == prepared.operation && preset.snapshot == prepared.preset_snapshot
          raise ProviderUnavailable, "Provider unavailable."
        end

        validated = AiWorkspace::Preprocessors::Text.call(prepared.rows.first.text)
        # Potential private addresses/tokens must be reviewed before any future
        # outbound invocation; not a guarantee of perfect DLP coverage.
        raise ProviderUnavailable, "Provider unavailable." unless validated.warnings.empty?
        prompt = DraftPromptV1.for(preset: preset, target_locale: prepared.target_locale,
          writing_language: prepared.writing_language, writing_tone: prepared.writing_tone)
        [validated.text, prompt]
      rescue AiWorkspace::Errors::InvalidPreset, AiWorkspace::Errors::InvalidSelection
        raise ProviderUnavailable, "Provider unavailable."
      end

      class UniqueResponseObject < Hash
        def []=(key, value)
          raise JSON::ParserError, "Duplicate response field" if key?(key)
          super
        end
      end
      private_constant :UniqueResponseObject

      def parse_live_body(body)
        fail_provider!("invalid_response_body") unless body.is_a?(String) &&
          body.bytesize.between?(1, MAX_RESPONSE_BYTES)
        JSON.parse(body, max_nesting: 16, allow_nan: false, object_class: UniqueResponseObject)
      end

      def live_connection
        http = Net::HTTP.new(ENDPOINT.host, ENDPOINT.port, nil)
        http.use_ssl = true
        http.verify_mode = OpenSSL::SSL::VERIFY_PEER
        http.verify_hostname = true
        http.open_timeout = OPEN_TIMEOUT
        http.read_timeout = 30
        http.write_timeout = 5
        http.max_retries = 0
        http
      end

      def live_response_body(request)
        live_connection.start do |connection|
          certificate = connection.peer_cert
          fail_provider!("missing_peer_certificate") unless certificate
          peer = OpenSSL::Digest::SHA256.hexdigest(certificate.to_der).freeze
          body = String.new(encoding: Encoding::BINARY)
          retention = nil
          connection.request(request) do |response|
            retention = response_retention(response)
            read_live_body(response, body)
          end
          [body, peer, retention]
        end
      end

      # Net::HTTP#[] combines duplicate fields. Inspect the original field list
      # so a duplicate or comma-joined value can never establish ZDR.
      def response_retention(response)
        case response.get_fields("x-zero-data-retention")
        when nil then "missing"
        when ["true"] then "enabled"
        when ["false"] then "disabled"
        else "invalid"
        end
      end

      def read_live_body(response, body)
        validate_http_response!(response)
        encoding = response["Content-Encoding"]
        fail_provider!("invalid_response_body") unless encoding.nil? || encoding.casecmp?("identity")
        size = response.content_length
        fail_provider!("invalid_response_body") if size && size > MAX_RESPONSE_BYTES
        response.read_body do |chunk|
          fail_provider!("invalid_response_body") if chunk.bytesize > MAX_RESPONSE_BYTES - body.bytesize
          body << chunk
        end
        fail_provider!("invalid_response_body") if size && body.bytesize != size
      end

      def send_request(request)
        dispatch_entered = false
        Net::HTTP.start(ENDPOINT.host, ENDPOINT.port, use_ssl: true,
          open_timeout: OPEN_TIMEOUT, read_timeout: 30, write_timeout: 5) do |connection|
          # Never permit a transport-level automatic replay of a paid request.
          connection.max_retries = 0
          dispatch_entered = true
          connection.request(request)
        end
      rescue Net::OpenTimeout
        # The native start block runs only after connection establishment.
        # Once request() is entered, even an OpenTimeout is not proof of
        # non-dispatch. Injected transports never get this classification.
        raise ProviderUnavailable.new(reason: "connect_timeout",
          request_not_sent: !dispatch_entered)
      end

      def self.draft_request_metadata(prepared, effort, contextual: false, knowledge: false, room_instruction: false, system_instruction:)
        preset = PresetRegistry.bundled.fetch(prepared.preset_snapshot.fetch("id"))
        sections = DraftPromptV1.sections(preset: preset, target_locale: prepared.target_locale,
          writing_language: prepared.writing_language, writing_tone: prepared.writing_tone,
          contextual: contextual, knowledge: knowledge, room_instruction: room_instruction)
        # A receipt may never describe rules different from the actual wire prompt.
        raise ProviderUnavailable, "Provider unavailable." unless
          sections.map { |section| section.fetch(:text) }.join(" ") == system_instruction
        {
          reasoning_effort: effort, max_output_tokens: OUTPUT_TOKENS,
          prompt_version: DraftPromptV1.prompt_revision(preset.id), provider_storage: false,
          external_tools: false, room_instructions_included: room_instruction,
          editorial_instruction: DraftPromptV1::RULES.fetch(prepared.preset_snapshot.fetch("id")).fetch(1),
          context_instruction: contextual ? DraftPromptV1::CONTEXT_RULE : nil,
          system_instruction: system_instruction.dup.freeze,
          prompt_sections: sections
        }.freeze
      end

      private_class_method :validate_prepared!

      # Only a numeric status and fixed reason codes cross the diagnostic boundary.
      # Never log the provider response body, request headers or exception message.
      def fail_provider!(reason, http_status: nil)
        raise ProviderUnavailable.new(reason: reason, http_status: http_status)
      end

      def validate_http_response!(response)
        status = response.code.to_s
        return if status == "200"
        safe_status = status.match?(/\A[1-5]\d{2}\z/) ? status.to_i : nil
        fail_provider!("http_error", http_status: safe_status)
      end

      def parse_response(data, request_metadata: nil)
        fail_provider!("invalid_envelope") unless data.is_a?(Hash)
        fail_provider!("response_not_completed") unless data["status"] == "completed"
        fail_provider!("model_mismatch") unless data["model"] == MODEL
        messages = data["output"]
        fail_provider!("invalid_output") unless messages.is_a?(Array)
        text_segments = messages.filter_map do |item|
          next unless item.is_a?(Hash) && item["type"] == "message" && item["role"] == "assistant"
          next unless item["content"].is_a?(Array)
          item["content"].filter_map do |segment|
            segment["text"] if segment.is_a?(Hash) && segment["type"] == "output_text"
          end
        end.flatten
        fail_provider!("invalid_output") unless text_segments.size == 1
        result = AiWorkspace::Preprocessors::Text.call(text_segments.first)
        usage = data["usage"]
        fail_provider!("invalid_usage") unless usage.is_a?(Hash)
        input_tokens = usage["input_tokens"]
        output_tokens = usage["output_tokens"]
        cost_ticks = usage["cost_in_usd_ticks"]
        unless [input_tokens, output_tokens, cost_ticks].all? { |v| v.is_a?(Integer) && v >= 0 }
          fail_provider!("invalid_usage")
        end

        Result.new(text: result.text, model: MODEL, input_tokens: input_tokens,
          output_tokens: output_tokens, cost_in_usd_ticks: cost_ticks,
          request_metadata: request_metadata).freeze
      rescue AiWorkspace::Errors::InvalidSelection
        fail_provider!("invalid_output")
      end
    end
  end
end
