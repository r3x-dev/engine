# frozen_string_literal: true

require "test_helper"

module R3x
  module Workflow
    class EntrypointTest < ActiveSupport::TestCase
      test "jobs boot action schedules when solid queue is out of process" do
        assert_equal :load_and_schedule, Entrypoint.jobs_boot_action(solid_queue_in_puma: nil)
      end

      test "jobs boot action only loads workflows when solid queue runs in puma" do
        %w[true 1].each do |value|
          assert_equal :load, Entrypoint.jobs_boot_action(solid_queue_in_puma: value)
        end
      end

      test "jobs boot action schedules when solid queue in puma is explicitly disabled" do
        %w[false 0].each do |value|
          assert_equal :load_and_schedule, Entrypoint.jobs_boot_action(solid_queue_in_puma: value)
        end
      end

      test "web-only boot does not load workflows" do
        calls = []
        boot = build_boot_double(calls)

        Entrypoint.boot_server!(solid_queue_in_puma: "false", boot:)

        assert_empty calls
      end

      test "default Puma boot loads and schedules workflows" do
        calls = []
        boot = build_boot_double(calls)

        Entrypoint.boot_server!(boot:)

        assert_equal [:load_and_schedule], calls
      end

      test "blank Solid Queue configuration keeps the combined Puma default" do
        with_env("SOLID_QUEUE_IN_PUMA" => "") do
          calls = []

          Entrypoint.boot_server!(boot: build_boot_double(calls))

          assert_equal [:load_and_schedule], calls
        end
      end

      test "invalid boolean Solid Queue configuration raises ArgumentError" do
        ["fasle", "no", "f", "off", "False", " false "].each do |value|
          with_env("SOLID_QUEUE_IN_PUMA" => value) do
            error = assert_raises(ArgumentError) do
              Entrypoint.boot_server!(boot: build_boot_double([]))
            end

            assert_equal "Invalid boolean for SOLID_QUEUE_IN_PUMA: #{value.inspect}", error.message
          end
        end
      end

      test "start_jobs dispatches boot before starting the cli" do
        calls = []
        boot = build_boot_double(calls)
        cli = build_cli_double(calls)

        Entrypoint.start_jobs!(argv: ["--skip-daemon"], env: { "SOLID_QUEUE_IN_PUMA" => " " }, boot:, cli:)
        Entrypoint.start_jobs!(argv: ["--skip-daemon"], env: { "SOLID_QUEUE_IN_PUMA" => "true" }, boot:, cli:)

        assert_equal [
          :load_and_schedule,
          [:cli, ["--skip-daemon"]],
          :load,
          [:cli, ["--skip-daemon"]],
        ], calls
      end

      test "start_jobs_worker overrides inherited queue settings before starting the cli" do
        calls = []
        env = {
          "SOLID_QUEUE_CONFIG"         => "config/queue.scheduler.yml",
          "SOLID_QUEUE_SKIP_RECURRING" => "false",
        }

        cli = build_cli_double(calls) do
          assert_equal "config/queue.worker.yml", env.fetch("SOLID_QUEUE_CONFIG")
          assert_equal "true", env.fetch("SOLID_QUEUE_SKIP_RECURRING")
        end

        Entrypoint.start_jobs_worker!(argv: ["check"], env:, boot: build_boot_double(calls), cli:)

        assert_equal [:load, [:cli, ["check"]]], calls
      end

      test "start_jobs_scheduler overrides inherited queue settings before starting the cli" do
        calls = []
        env = {
          "SOLID_QUEUE_CONFIG"         => "config/queue.worker.yml",
          "SOLID_QUEUE_SKIP_RECURRING" => "true",
        }

        cli = build_cli_double(calls) do
          assert_equal "config/queue.scheduler.yml", env.fetch("SOLID_QUEUE_CONFIG")
          assert_equal "false", env.fetch("SOLID_QUEUE_SKIP_RECURRING")
        end

        Entrypoint.start_jobs_scheduler!(argv: ["check"], env:, boot: build_boot_double(calls), cli:)

        assert_equal [:load_and_schedule, [:cli, ["check"]]], calls
      end

      private

      def build_boot_double(calls)
        Module.new do
          define_singleton_method(:load!) { calls << :load }
          define_singleton_method(:load_and_schedule!) { calls << :load_and_schedule }
        end
      end

      def build_cli_double(calls, &on_start)
        Class.new do
          define_singleton_method(:start) do |argv|
            on_start&.call
            calls << [:cli, argv]
          end
        end
      end
    end
  end
end
