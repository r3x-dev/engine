# frozen_string_literal: true

require "test_helper"
require "base64"

module R3x
  module Client
    class LlmTest < ActiveSupport::TestCase
      IMAGE_PNG_BASE64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a5d8AAAAASUVORK5CYII="

      def run
        with_env(
          "GEMINI_API_KEY_R3X_TEST"      => "gemini-key",
          "OPENAI_API_KEY_R3X_TEST"      => "openai-key",
          "OPENCODE_GO_API_KEY_R3X_TEST" => "opencode-key",
        ) { super }
      end

      test "judge sends ordered high detail images to OpenAI Decisions and returns a typed choice" do
        image_bytes = [
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a5d8AAAAASUVORK5CYII=",
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
        ].map { |image| Base64.strict_decode64(image) }
        request = stub_request(:post, "https://api.openai.com/v1/decisions").with do |http_request|
          payload = MultiJSON.parse(http_request.body)
          content = payload.fetch("input").sole.fetch("content")
          images = content.select { |part| part["type"] == "input_image" }
          question = payload.fetch("questions").sole

          payload.fetch("model") == "gpt-6-luna" && !payload.key?("reasoning") &&
            content.first == { "type" => "input_text", "text" => "Compare these documents" } &&
            images.map { |image| image.fetch("image_url") } == image_bytes.map { |bytes| "data:image/png;base64,#{Base64.strict_encode64(bytes)}" } &&
            images.all? { |image| image["detail"] == "high" } &&
            question == { "type" => "choice", "name" => "category", "instructions" => "Choose the document category",
              "choices" => [{ "value" => "invoice", "description" => "A bill" }, { "value" => "other", "description" => "Other documents" }] }
        end.to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: MultiJSON.generate(model: "gpt-6-luna", answers: [{ type: "choice", name: "category", choice: "invoice",
            probabilities: [{ value: "invoice", probability: 0.95 }, { value: "other", probability: 0.05 }], confidence: 0.9 }]),
        )
        llm = Llm.new(api_key_env: "OPENAI_API_KEY_R3X_TEST", max_retries: 0)

        decision = llm.judge("Compare these documents", model: "gpt-6-luna", images: image_bytes, resolution: :high,
          questions: { category: { type: :choice, instructions: "Choose the document category", options: { invoice: "A bill", other: "Other documents" } } })

        assert_equal :invoice, decision.category.choice
        assert_equal({ invoice: 0.95, other: 0.05 }, decision.category.probabilities)
        assert_in_delta 0.9, decision.category.confidence
        assert_requested request
      end

      test "message sends explicit thinking effort with structured Gemini output" do
        request = stub_gemini_generation do |payload|
          payload.dig("generationConfig", "thinkingConfig", "thinkingLevel") == "low" &&
            !payload.fetch("generationConfig").fetch("thinkingConfig").key?("thinkingBudget") &&
            payload.dig("generationConfig", "responseMimeType") == "application/json"
        end
        schema = R3x::Workflow::LlmSchema.define { string :status }
        llm = Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST", max_retries: 0)

        result = llm.message(model: "gemini-flash-latest", prompt: "Check this", schema:, thinking_effort: :low)

        assert_equal({ "status" => "OK" }, result.parsed)
        assert_requested request
      end

      test "image analysis sends explicit effort and a schema alongside its attachment" do
        request = stub_gemini_generation(model: "gemini-flash-lite-latest") do |payload|
          parts = payload.fetch("contents").flat_map { |content| content.fetch("parts") }
          payload.dig("generationConfig", "thinkingConfig", "thinkingLevel") == "minimal" &&
            payload.dig("generationConfig", "responseJsonSchema", "properties", "status", "type") == "string" &&
            parts.any? { |part| part["text"] == "Check image" } &&
            parts.any? { |part| part.dig("inline_data", "data") == IMAGE_PNG_BASE64 }
        end
        schema = R3x::Workflow::LlmSchema.define { string :status }
        llm = Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST", max_retries: 0)
        image_bytes = Base64.strict_decode64(IMAGE_PNG_BASE64)

        result = llm.analyze_image(image_bytes, model: "gemini-flash-lite-latest", prompt: "Check image", schema:, thinking_effort: :minimal)

        assert_equal({ "status" => "OK" }, result.parsed)
        assert_requested request
      end

      test "image analysis returns plain output without a schema" do
        request = stub_gemini_generation(text: "Image description") do |payload|
          parts = payload.fetch("contents").flat_map { |content| content.fetch("parts") }
          payload.dig("generationConfig", "responseJsonSchema").nil? &&
            parts.any? { |part| part["text"] == "Describe the image" } &&
            parts.any? { |part| part.key?("inline_data") }
        end
        llm = Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST", max_retries: 0)
        image_bytes = Base64.strict_decode64(IMAGE_PNG_BASE64)

        result = llm.analyze_image(image_bytes, model: "gemini-flash-latest", prompt: "Describe the image")

        assert_equal "Image description", result.content
        assert_requested request
      end

      test "thinking effort is scoped to one call and omission preserves provider defaults" do
        request = stub_gemini_generation(text: "Plain response")
        llm = Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST", max_retries: 0)

        llm.message(model: "gemini-flash-latest", prompt: "First", thinking_effort: :medium)
        result = llm.message(model: "gemini-flash-latest", prompt: "Second")

        assert_equal "Plain response", result.content
        assert_requested request, times: 2
        assert_requested(:post, %r{generativelanguage.googleapis.com/.*:generateContent}) do |http_request|
          payload = MultiJSON.parse(http_request.body)
          payload.dig("generationConfig", "thinkingConfig", "thinkingLevel") == "medium"
        end
        assert_requested(:post, %r{generativelanguage.googleapis.com/.*:generateContent}) do |http_request|
          !MultiJSON.parse(http_request.body).fetch("generationConfig").key?("thinkingConfig")
        end
      end

      test "inherits RubyLLM retry configuration" do
        R3x::GemLoader.require("ruby_llm")
        config = RubyLLM.config
        original_interval = config.retry_interval
        config.retry_interval = 0.25

        llm = Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST")
        context = llm.instance_variable_get(:@llm_context)

        assert_equal config.max_retries, context.config.max_retries
        assert_in_delta config.retry_interval, context.config.retry_interval
        assert_equal config.retry_backoff_factor, context.config.retry_backoff_factor
      ensure
        config.retry_interval = original_interval if config
      end

      [0, 5].each do |max_retries|
        test "overrides max_retries #{max_retries} only for this client" do
          R3x::GemLoader.require("ruby_llm")
          default_max_retries = RubyLLM.config.max_retries
          llm = Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST", max_retries:)
          other_llm = Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST")
          context = llm.instance_variable_get(:@llm_context)
          other_context = other_llm.instance_variable_get(:@llm_context)

          assert_equal max_retries, context.config.max_retries
          assert_equal default_max_retries, RubyLLM.config.max_retries
          assert_equal default_max_retries, other_context.config.max_retries
          assert_in_delta RubyLLM.config.retry_interval, context.config.retry_interval
          assert_equal RubyLLM.config.retry_backoff_factor, context.config.retry_backoff_factor
        end
      end

      test "translates transient provider errors" do
        request = gemini_request
          .to_return_json(status: 503, body: { error: { code: 503, message: "high demand", status: "UNAVAILABLE" } })
        llm = Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST", max_retries: 0)

        error = assert_raises(Llm::TransientError) do
          llm.message(model: "gemini-flash-latest", prompt: "hello")
        end

        assert_includes error.message, "high demand"
        assert_instance_of RubyLLM::ServiceUnavailableError, error.cause
        assert_requested request, times: 1
      end

      [Net::ReadTimeout, Errno::ECONNREFUSED].each do |failure|
        test "translates #{failure} after RubyLLM handles the transport failure" do
          request = gemini_request.to_raise(failure)
          llm = Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST", max_retries: 0)

          error = assert_raises(Llm::TransientError) do
            llm.message(model: "gemini-flash-latest", prompt: "hello")
          end

          assert_instance_of RubyLLM::ConnectionError, error.cause
          assert_requested request, times: 1
        end
      end

      test "does not translate certificate verification failures into transient errors" do
        request = gemini_request.to_raise(OpenSSL::SSL::SSLError.new("certificate verify failed"))
        llm = Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST", max_retries: 0)

        assert_raises(RubyLLM::ConnectionError) do
          llm.message(model: "gemini-flash-latest", prompt: "hello")
        end

        assert_requested request, times: 1
      end

      test "does not translate permanent provider errors" do
        request = gemini_request
          .to_return_json(status: 400, body: { error: { code: 400, message: "bad request", status: "INVALID_ARGUMENT" } })
        llm = Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST", max_retries: 0)

        error = assert_raises(RubyLLM::BadRequestError) do
          llm.message(model: "gemini-flash-latest", prompt: "hello")
        end

        assert_includes error.message, "bad request"
        assert_requested request, times: 1
      end

      test "opencode go provider keeps underscore slug for dynamic model context switching" do
        llm = Llm.new(api_key_env: "OPENCODE_GO_API_KEY_R3X_TEST")
        context = llm.instance_variable_get(:@llm_context)
        chat = context.chat(model: "deepseek-chat", provider: :opencode_go)

        assert_equal "opencode_go", RubyLLM::Providers::OpenCodeGo.slug
        assert_equal "opencode_go", chat.model.provider
        assert_equal "opencode_go", chat.with_context(context).model.provider
      end

      test "classify sends text and categories to the selected OpenCode Go model" do
        request = stub_request(:post, "https://opencode.ai/zen/go/v1/chat/completions")
          .with(headers: { "Authorization" => "Bearer opencode-key" }) do |http_request|
            payload = MultiJSON.parse(http_request.body)
            prompt = payload.fetch("messages").last.fetch("content")

            payload["model"] == "deepseek-chat" &&
              prompt.include?("Payment was declined") && prompt.include?("billing: Problems with payments") &&
              payload.dig("response_format", "json_schema", "schema", "properties", "category", "enum") == %w[billing other]
          end
          .to_return(
            status: 200,
            headers: { "Content-Type" => "application/json" },
            body: MultiJSON.generate(
              id: "chatcmpl-test",
              object: "chat.completion",
              created: 1,
              model: "deepseek-chat",
              choices: [{ index: 0, message: { role: "assistant", content: '{"category":"billing"}' }, finish_reason: "stop" }],
              usage: { prompt_tokens: 2, completion_tokens: 2, total_tokens: 4 },
            ),
          )

        llm = Llm.new(api_key_env: "OPENCODE_GO_API_KEY_R3X_TEST", max_retries: 0)

        result = llm.classify(text: "Payment was declined", model: "deepseek-chat", categories: { billing: "Problems with payments" })

        assert_equal({ "category" => "billing" }, result)
        assert_requested request
      end

      test "provider registry is idempotent" do
        R3x::GemLoader.require("ruby_llm")

        Llm::ProviderRegistry.register!
        Llm::ProviderRegistry.register!

        assert_same RubyLLM::Providers::OpenCodeGo, RubyLLM::Provider.providers.fetch(:opencode_go)
        assert_same RubyLLM::Providers::Cloudflare, RubyLLM::Provider.providers.fetch(:cloudflare)
      end

      test "does not pin chat options to the first provider initialized in a process" do
        gemini = Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST")
        opencode_go = Llm.new(api_key_env: "OPENCODE_GO_API_KEY_R3X_TEST")

        assert_equal({}, gemini.instance_variable_get(:@chat_options))
        assert_equal({ provider: :opencode_go, assume_model_exists: true }, opencode_go.instance_variable_get(:@chat_options))
      end

      test "rejects a blank credential env name" do
        [nil, ""].each do |api_key_env|
          error = assert_raises(ArgumentError) { Llm.new(api_key_env:) }

          assert_equal "api_key_env is required", error.message
        end
      end

      test "rejects malformed credential env names" do
        %w[GEMINI CLOUDFLARE_API_TOKENISH GEMINI_API_KEYTEST].each do |api_key_env|
          error = assert_raises(ArgumentError) { Llm.new(api_key_env:) }

          assert_equal "LLM credential env name must contain _API_KEY or _API_TOKEN", error.message
        end
      end

      test "rejects a credential env name with an unregistered provider" do
        error = assert_raises(ArgumentError) do
          Llm.new(api_key_env: "UNKNOWN_SERVICE_API_KEY")
        end

        assert_equal "Unsupported LLM provider for UNKNOWN_SERVICE_API_KEY: unknown_service", error.message
      end

      test "configures RubyLLM logger to Rails.logger lazily" do
        R3x::GemLoader.require("ruby_llm")

        original_logger = RubyLLM.config.logger
        RubyLLM.configure { |config| config.logger = nil }
        RubyLLM.instance_variable_set(:@logger, nil)

        begin
          Llm.new(api_key_env: "GEMINI_API_KEY_R3X_TEST")

          assert_not_nil RubyLLM.config.logger
          assert_same RubyLLM.config.logger, RubyLLM.logger
        ensure
          RubyLLM.configure { |config| config.logger = original_logger }
          RubyLLM.instance_variable_set(:@logger, nil)
        end
      end

      private

      def gemini_request(model: "gemini-flash-latest")
        stub_request(:post, "https://generativelanguage.googleapis.com/v1beta/models/#{model}:generateContent")
          .with(headers: { "X-Goog-Api-Key" => "gemini-key" })
      end

      def stub_gemini_generation(model: "gemini-flash-latest", text: '{"status":"OK"}', &check_payload)
        request = gemini_request(model:)
        request = request.with { |http_request| check_payload.call(MultiJSON.parse(http_request.body)) } if check_payload
        request.to_return(
          status: 200,
          headers: { "Content-Type" => "application/json" },
          body: MultiJSON.generate(
            candidates: [{ content: { role: "model", parts: [{ text: }] }, finishReason: "STOP" }],
            usageMetadata: { promptTokenCount: 1, candidatesTokenCount: 1, totalTokenCount: 2 },
          ),
        )
      end
    end
  end
end
