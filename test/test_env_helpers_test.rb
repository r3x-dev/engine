# frozen_string_literal: true

require "test_helper"

class TestEnvHelpersTest < ActiveSupport::TestCase
  test "restores an existing value and an unset key after an exception" do
    with_env("R3X_PROBE_EXISTING" => "original", "R3X_PROBE_ABSENT" => nil) do
      error = assert_raises(RuntimeError) do
        with_env("R3X_PROBE_EXISTING" => "temporary", "R3X_PROBE_ABSENT" => "temporary") do
          assert_equal "temporary", ENV["R3X_PROBE_EXISTING"]
          assert_equal "temporary", ENV["R3X_PROBE_ABSENT"]
          raise "fixture interrupted"
        end
      end

      assert_equal "fixture interrupted", error.message
      assert_equal "original", ENV["R3X_PROBE_EXISTING"]
      assert_nil ENV["R3X_PROBE_ABSENT"]
    end
  end
end
