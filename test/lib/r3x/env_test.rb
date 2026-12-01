# frozen_string_literal: true

require "test_helper"
require "open3"
require "tempfile"

module R3x
  class EnvTest < ActiveSupport::TestCase
    # fetch tests

    test "returns value when present" do
      with_env("R3X_TEST_ENV_VAR" => "https://example.com") do
        assert_equal "https://example.com", Env.fetch("R3X_TEST_ENV_VAR")
      end
    end

    test "raises when missing" do
      with_env("R3X_TEST_ENV_VAR" => nil) do
        error = assert_raises(ArgumentError) { Env.fetch!("R3X_TEST_ENV_VAR") }
        assert_equal "Missing R3X_TEST_ENV_VAR", error.message
      end
    end

    test "raises when blank" do
      with_env("R3X_TEST_ENV_VAR" => "") do
        error = assert_raises(ArgumentError) { Env.fetch!("R3X_TEST_ENV_VAR") }
        assert_equal "Missing R3X_TEST_ENV_VAR", error.message
      end
    end

    test "raises when whitespace only" do
      with_env("R3X_TEST_ENV_VAR" => "   ") do
        error = assert_raises(ArgumentError) { Env.fetch!("R3X_TEST_ENV_VAR") }
        assert_equal "Missing R3X_TEST_ENV_VAR", error.message
      end
    end

    test "validated_key accepts symbol names and returns strings" do
      assert_equal "EXAMPLE_URL", Env.validated_key(:EXAMPLE_URL, prefix: "EXAMPLE_URL_")
      assert_equal "EXAMPLE_URL_DEV", Env.validated_key(:EXAMPLE_URL_DEV, prefix: "EXAMPLE_URL_")
    end

    test "validated_key rejects names that are neither strings nor symbols" do
      error = assert_raises(ArgumentError) { Env.validated_key(42, prefix: "EXAMPLE_URL_") }
      assert_match(/String/, error.message)
    end

    test "validated_key preserves the approved name if the caller changes its string" do
      key = +"EXAMPLE_URL_DEV"
      approved = Env.validated_key(key, prefix: "EXAMPLE_URL_")
      key.replace("OTHER_SECRET")

      assert_equal "EXAMPLE_URL_DEV", approved
    end

    # secure_fetch with String prefix

    test "secure_fetch with string prefix returns value when key starts with prefix" do
      with_env("GEMINI_API_KEY_TEST" => "AIza-test-key") do
        assert_equal "AIza-test-key", Env.secure_fetch("GEMINI_API_KEY_TEST", prefix: "GEMINI_API_KEY_")
      end
    end

    test "secure_fetch with string prefix ending in underscore accepts base key" do
      with_env("GEMINI_API_KEY" => "AIza-base-key") do
        assert_equal "AIza-base-key", Env.secure_fetch("GEMINI_API_KEY", prefix: "GEMINI_API_KEY_")
      end
    end

    test "secure_fetch with string prefix rejects a value passed as the key without echoing it" do
      secret = "https://example.com/webhook/example-token"
      error = assert_raises(ArgumentError) do
        Env.secure_fetch(secret, prefix: "DISCORD_WEBHOOK_URL_")
      end

      assert_equal "Env key must be 'DISCORD_WEBHOOK_URL' or start with 'DISCORD_WEBHOOK_URL_'", error.message
    end

    test "secure_fetch with string prefix raises when value is missing" do
      with_env("GEMINI_API_KEY_MISSING" => nil) do
        error = assert_raises(ArgumentError) do
          Env.secure_fetch("GEMINI_API_KEY_MISSING", prefix: "GEMINI_API_KEY_")
        end

        assert_equal "Missing GEMINI_API_KEY_MISSING", error.message
      end
    end

    # secure_fetch with Regexp prefix

    test "secure_fetch with regexp returns value when key matches" do
      with_env("GEMINI_API_KEY_TEST" => "AIza-valid") do
        assert_equal "AIza-valid", Env.secure_fetch("GEMINI_API_KEY_TEST", prefix: /\AGEMINI_API_KEY_[A-Z0-9_]+\z/)
      end
    end

    test "secure_fetch with regexp rejects a value passed as the key without echoing it" do
      secret = "example-sensitive-value"
      prefix = /\AGEMINI_API_KEY_[A-Z0-9_]+\z/
      error = assert_raises(ArgumentError) do
        Env.secure_fetch(secret, prefix:)
      end

      assert_equal "Env key must match #{prefix}", error.message
    end

    test "secure_fetch with regexp rejects lowercase in key" do
      with_env("GEMINI_API_KEY_test" => "AIza-test") do
        error = assert_raises(ArgumentError) do
          Env.secure_fetch("GEMINI_API_KEY_test", prefix: /\AGEMINI_API_KEY_[A-Z0-9_]+\z/)
        end

        assert_match(/must match/, error.message)
      end
    end

    test "secure_fetch with regexp rejects injection characters" do
      with_env("GEMINI_API_KEY_TEST;INJECTED" => "AIza-test") do
        error = assert_raises(ArgumentError) do
          Env.secure_fetch("GEMINI_API_KEY_TEST;INJECTED", prefix: /\AGEMINI_API_KEY_[A-Z0-9_]+\z/)
        end

        assert_match(/must match/, error.message)
      end
    end

    test "secure_fetch with regexp rejects path traversal" do
      with_env("GEMINI_API_KEY_../../../ETC" => "AIza-test") do
        error = assert_raises(ArgumentError) do
          Env.secure_fetch("GEMINI_API_KEY_../../../ETC", prefix: /\AGEMINI_API_KEY_[A-Z0-9_]+\z/)
        end

        assert_match(/must match/, error.message)
      end
    end

    test "secure_fetch raises on unsupported prefix type" do
      with_env("SOME_KEY" => "value") do
        error = assert_raises(ArgumentError) do
          Env.secure_fetch("SOME_KEY", prefix: 42)
        end

        assert_match(/must be a String or Regexp/, error.message)
      end
    end

    # fetch_boolean tests

    test "fetch_boolean returns true for truthy values" do
      %w[1 true].each do |value|
        with_env("R3X_TEST_ENV_VAR" => value) do
          assert Env.fetch_boolean("R3X_TEST_ENV_VAR"), "Expected true for #{value.inspect}"
        end
      end
    end

    test "fetch_boolean returns false for falsy values" do
      %w[0 false].each do |value|
        with_env("R3X_TEST_ENV_VAR" => value) do
          assert_not Env.fetch_boolean("R3X_TEST_ENV_VAR"), "Expected false for #{value.inspect}"
        end
      end
    end

    test "fetch_boolean returns nil when env var is missing" do
      with_env("R3X_TEST_ENV_VAR" => nil) do
        assert_nil Env.fetch_boolean("R3X_TEST_ENV_VAR")
      end
    end

    test "fetch_boolean returns nil when env var is blank" do
      with_env("R3X_TEST_ENV_VAR" => "") do
        assert_nil Env.fetch_boolean("R3X_TEST_ENV_VAR")
      end
    end

    test "fetch_boolean returns default when env var is missing or blank" do
      with_env("R3X_TEST_ENV_VAR" => nil) do
        assert Env.fetch_boolean("R3X_TEST_ENV_VAR", true)
        assert_not Env.fetch_boolean("R3X_TEST_ENV_VAR", false)
      end

      with_env("R3X_TEST_ENV_VAR" => "   ") do
        assert Env.fetch_boolean("R3X_TEST_ENV_VAR", true)
      end
    end

    test "fetch_boolean preserves explicit false when default is true" do
      with_env("R3X_TEST_ENV_VAR" => "false") do
        assert_not Env.fetch_boolean("R3X_TEST_ENV_VAR", true)
      end
    end

    test "fetch_boolean rejects invalid values and alternative spellings" do
      %w[invalid yes no on off TRUE FALSE].each do |value|
        with_env("R3X_TEST_ENV_VAR" => value) do
          error = assert_raises(ArgumentError) { Env.fetch_boolean("R3X_TEST_ENV_VAR") }
          assert_equal "Invalid boolean for R3X_TEST_ENV_VAR: #{value.inspect}", error.message
        end
      end
    end

    test "works without ActiveSupport loaded" do
      script = <<~RUBY
        require_relative "lib/r3x/env"
        raise "expected default true" unless R3x::Env.fetch_boolean("R3X_STANDALONE_BOOL", true) == true
        raise "expected false" unless R3x::Env.fetch_boolean("R3X_STANDALONE_FALSE", true) == false
        raise "expected present" unless R3x::Env.present?("R3X_STANDALONE_FALSE")
        raise "expected nil" unless R3x::Env.fetch("R3X_STANDALONE_BLANK").nil?
        raise "expected default for Unicode whitespace" unless R3x::Env.fetch_boolean("R3X_STANDALONE_BLANK", true) == true
      RUBY

      env = {
        "LC_ALL"               => "C.UTF-8",
        "R3X_STANDALONE_BOOL"  => nil,
        "R3X_STANDALONE_FALSE" => "false",
        "R3X_STANDALONE_BLANK" => "\u00A0",
      }
      output, errors, status = Open3.capture3(env, RbConfig.ruby, "-e", script, chdir: Rails.root.to_s)

      assert_predicate status, :success?, "#{output}\n#{errors}"
    end
  end
end
