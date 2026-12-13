# frozen_string_literal: true

require "test_helper"
require "good_job/cli"

module R3x
  module Workflow
    class EntrypointTest < ActiveSupport::TestCase
      test "GoodJob logs cron dispatch failures reported by its task observer" do
        error = ActiveRecord::ConnectionNotEstablished.new("cron database unavailable")

        logs = capture_logged_output { GoodJob::CronManager.task_observer(Time.current, nil, error) }

        assert_includes logs, "GoodJob background task failed"
        assert_includes logs, "cron database unavailable"
      end

      test "web-only boot skips workflow loading" do
        Boot.expects(:load_and_schedule!).never

        with_env("R3X_JOBS_IN_PUMA" => "false") { Entrypoint.boot_server! }
      end

      test "combined Puma boot configures workflows" do
        Boot.expects(:load_and_schedule!)

        with_env("R3X_JOBS_IN_PUMA" => "") { Entrypoint.boot_server! }
      end

      test "invalid combined Puma configuration fails before executing jobs" do
        Boot.expects(:load_and_schedule!).never

        with_env("R3X_JOBS_IN_PUMA" => "fasle") do
          error = assert_raises(ArgumentError) { Entrypoint.boot_server! }

          assert_equal 'Invalid boolean for R3X_JOBS_IN_PUMA: "fasle"', error.message
        end
      end

      test "combined jobs leave the previous schedule intact when the worker cannot start" do
        previous_arguments = ARGV.dup
        ARGV.replace(%w[start --threads=1])
        GoodJobSchema.stubs(:verify_worker!).raises("Cannot write executions")
        Boot.expects(:load_and_schedule!).never

        error = assert_raises(RuntimeError) { Entrypoint.start_jobs! }

        assert_equal "Cannot write executions", error.message
      ensure
        ARGV.replace(previous_arguments)
      end

      test "worker loads workflows and has no cron entries" do
        previous_options = GoodJob.configuration.options.dup
        order = sequence("startup")

        Boot.expects(:load!).in_sequence(order)
        GoodJob::CLI.expects(:start).in_sequence(order).with do |argv|
          assert_equal ARGV, argv
          assert_empty GoodJob.configuration.cron_entries
        end

        with_env("GOOD_JOB_ENABLE_CRON" => "true", "GOOD_JOB_CRON" => '{"inherited":{"cron":"* * * * *"}}') do
          Entrypoint.start_jobs_worker!
        end
      ensure
        GoodJob.configuration.options.replace(previous_options)
      end
    end
  end
end
