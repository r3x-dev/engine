# frozen_string_literal: true

require "test_helper"

module R3x
  class RuntimeProfileTest < ActiveSupport::TestCase
    setup do
      RuntimeProfile.instance_variable_set(:@current, nil)
    end

    teardown do
      RuntimeProfile.instance_variable_set(:@current, nil)
    end

    test "defaults to web profile" do
      with_env("R3X_RUNTIME_PROFILE" => nil) do
        assert_equal "web", RuntimeProfile.current
        assert_equal [:web], RuntimeProfile.bundler_groups
        assert_not_predicate RuntimeProfile, :jobs?
        assert_not_predicate RuntimeProfile, :workflow_cli?
        assert_not_predicate RuntimeProfile, :headless?
      end
    end

    test "recognizes jobs profile" do
      with_env("R3X_RUNTIME_PROFILE" => "jobs") do
        assert_equal "jobs", RuntimeProfile.current
        assert_equal [], RuntimeProfile.bundler_groups
        assert_predicate RuntimeProfile, :jobs?
        assert_not_predicate RuntimeProfile, :workflow_cli?
        assert_predicate RuntimeProfile, :headless?
      end
    end

    test "recognizes workflow_cli profile" do
      with_env("R3X_RUNTIME_PROFILE" => "workflow_cli") do
        assert_equal "workflow_cli", RuntimeProfile.current
        assert_equal [], RuntimeProfile.bundler_groups
        assert_not_predicate RuntimeProfile, :jobs?
        assert_predicate RuntimeProfile, :workflow_cli?
        assert_predicate RuntimeProfile, :headless?
      end
    end

    test "rejects unsupported profiles" do
      with_env("R3X_RUNTIME_PROFILE" => "sidekiq") do
        error = assert_raises(ArgumentError) do
          RuntimeProfile.current
        end

        assert_includes error.message, "Unsupported R3X_RUNTIME_PROFILE"
      end
    end
  end
end
