# frozen_string_literal: true

require "test_helper"
require "puma/configuration"
require "puma/log_writer"

class PumaConfigTest < ActiveSupport::TestCase
  test "single-process hot restart drains GoodJob" do
    with_env("R3X_JOBS_IN_PUMA" => "true") do
      config = load_puma_config(workers: 0)
      GoodJob.capsule.expects(:shutdown)

      config.run_hooks(:before_restart, Object.new, Puma::LogWriter.stdio)
    end
  end

  test "clustered Puma allows time for both web and GoodJob shutdown" do
    with_env("R3X_JOBS_IN_PUMA" => "true", "GOOD_JOB_SHUTDOWN_TIMEOUT" => "60") do
      config = load_puma_config(workers: 2)

      assert_equal 90, config.options[:worker_shutdown_timeout]
    end
  end

  test "clustered Puma rejects an unbounded GoodJob shutdown timeout" do
    with_env("R3X_JOBS_IN_PUMA" => "true", "GOOD_JOB_SHUTDOWN_TIMEOUT" => "-1") do
      error = assert_raises(ArgumentError) { load_puma_config(workers: 2) }

      assert_includes error.message, "nonnegative GOOD_JOB_SHUTDOWN_TIMEOUT"
    end
  end

  private

  def load_puma_config(workers:)
    Puma::Configuration.new(config_files: [Rails.root.join("config/puma.rb").to_s], workers:).tap(&:clamp)
  end
end
