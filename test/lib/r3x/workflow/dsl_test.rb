# frozen_string_literal: true

require "test_helper"

module R3x
  class WorkflowDslTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    class RetryingWorkflow < R3x::Workflow::Base
      retry_on_llm_error attempts: 3, wait: 2.minutes

      def run
        raise R3x::Client::Llm::TransientError, "provider busy"
      end
    end

    test "LLM retries double the initial wait and stop at the attempt limit" do
      freeze_time do
        job = RetryingWorkflow.new

        [2.minutes, 4.minutes].each do |delay|
          job = assert_enqueued_with(job: RetryingWorkflow, at: delay.from_now) { job.perform_now }
        end

        assert_raises(R3x::Client::Llm::TransientError) { job.perform_now }
      end
    end

    class DedupHelperWorkflow < R3x::Workflow::Base
      trigger :schedule, cron: "0 * * * *"

      def run
        workflow_dedup_key(candidates: [nil, "post-123"])
      end
    end

    test "workflow_key is derived from class name by convention" do
      klass = Class.new(R3x::Workflow::Base) do
        def self.name
          "Workflows::MyAwesomeWorkflow"
        end
      end

      assert_equal "my_awesome_workflow", klass.workflow_key
    end

    test "workflow_key works for single word class" do
      klass = Class.new(R3x::Workflow::Base) do
        def self.name
          "Workflows::Test"
        end
      end

      assert_equal "test", klass.workflow_key
    end

    test "base exposes workflow_dedup_key helper" do
      assert_equal "wf:dedup_helper_workflow:post-123", DedupHelperWorkflow.new.run
    end

    test "trigger :schedule requires cron option" do
      error = assert_raises(ConfigurationError) do
        Class.new(R3x::Workflow::Base) do
          def self.name
            "Test"
          end
          trigger :schedule
        end
      end

      assert_includes error.message, "Invalid trigger :schedule for Test"
      assert_includes error.message, "Cron can't be blank"
    end

    test "trigger :schedule accepts valid cron expression" do
      with_env("R3X_TIMEZONE" => nil) do
        klass = Class.new(R3x::Workflow::Base) do
          def self.name
            "Test"
          end
          trigger :schedule, cron: "0 13 * * *"
        end

        schedule = klass.schedulable_triggers.first

        assert schedule
        assert_equal :schedule, schedule.type
        assert_equal "0 13 * * *", schedule.cron
        assert_nil schedule.timezone
        assert_equal "0 13 * * *", schedule.schedule
      end
    end

    test "trigger :schedule accepts human readable cron" do
      with_env("R3X_TIMEZONE" => nil) do
        klass = Class.new(R3x::Workflow::Base) do
          def self.name
            "Test"
          end
          trigger :schedule, cron: "every day at 13:00"
        end

        schedule = klass.schedulable_triggers.first

        assert schedule
        assert_equal "every day at 13:00", schedule.cron
        assert_nil schedule.timezone
        assert_equal "every day at 13:00", schedule.schedule
      end
    end

    test "trigger :schedule accepts timezone" do
      klass = Class.new(R3x::Workflow::Base) do
        def self.name
          "Test"
        end

        trigger :schedule, cron: "0 13 * * *", timezone: "Europe/Paris"
      end

      schedule = klass.schedulable_triggers.first

      assert schedule
      assert_equal "Europe/Paris", schedule.timezone
      assert_equal "0 13 * * * Europe/Paris", schedule.schedule
    end

    test "trigger :schedule normalizes Rails timezone names to TZInfo names" do
      klass = Class.new(R3x::Workflow::Base) do
        def self.name
          "Test"
        end

        trigger :schedule, cron: "0 13 * * *", timezone: "Pacific Time (US & Canada)"
      end

      schedule = klass.schedulable_triggers.first

      assert schedule
      assert_equal "America/Los_Angeles", schedule.timezone
      assert_equal "0 13 * * * America/Los_Angeles", schedule.schedule
    end

    test "trigger :schedule uses default timezone from env" do
      with_env("R3X_TIMEZONE" => "UTC") do
        klass = Class.new(R3x::Workflow::Base) do
          def self.name
            "Test"
          end

          trigger :schedule, cron: "0 13 * * *"
        end

        schedule = klass.schedulable_triggers.first

        assert schedule
        assert_equal "UTC", schedule.timezone
        assert_equal "0 13 * * * UTC", schedule.schedule
      end
    end

    test "trigger :schedule uses timezone embedded in cron" do
      with_env("R3X_TIMEZONE" => "UTC") do
        klass = Class.new(R3x::Workflow::Base) do
          def self.name
            "Test"
          end

          trigger :schedule, cron: "every day at 13:00 Europe/Paris"
        end

        schedule = klass.schedulable_triggers.first

        assert schedule
        assert_equal "Europe/Paris", schedule.timezone
        assert_equal "every day at 13:00 Europe/Paris", schedule.schedule
      end
    end

    test "trigger :schedule rejects invalid cron" do
      error = assert_raises(ConfigurationError) do
        Class.new(R3x::Workflow::Base) do
          def self.name
            "Test"
          end
          trigger :schedule, cron: "invalid cron syntax"
        end
      end

      assert_includes error.message, "Cron is not a valid cron expression"
    end

    test "trigger :schedule rejects invalid timezone" do
      error = assert_raises(ConfigurationError) do
        Class.new(R3x::Workflow::Base) do
          def self.name
            "Test"
          end

          trigger :schedule, cron: "0 13 * * *", timezone: "Mars/Olympus"
        end
      end

      assert_includes error.message, "Timezone timezone: 'Mars/Olympus' is not a valid timezone"
    end

    test "trigger :schedule rejects invalid default timezone from env" do
      with_env("R3X_TIMEZONE" => "Mars/Olympus") do
        error = assert_raises(ConfigurationError) do
          Class.new(R3x::Workflow::Base) do
            def self.name
              "Test"
            end

            trigger :schedule, cron: "0 13 * * *"
          end
        end

        assert_includes error.message, "Timezone timezone: 'Mars/Olympus' is not a valid timezone"
      end
    end

    test "trigger :schedule rejects conflicting timezone option and embedded cron timezone" do
      error = assert_raises(ConfigurationError) do
        Class.new(R3x::Workflow::Base) do
          def self.name
            "Test"
          end

          trigger :schedule, cron: "0 13 * * * Europe/Paris", timezone: "UTC"
        end
      end

      assert_includes error.message, "use either timezone: or a timezone embedded in cron, not both"
    end

    test "trigger :schedule rejects matching timezone option and embedded cron timezone" do
      error = assert_raises(ConfigurationError) do
        Class.new(R3x::Workflow::Base) do
          def self.name
            "Test"
          end

          trigger :schedule, cron: "0 13 * * * Europe/Paris", timezone: "Europe/Paris"
        end
      end

      assert_includes error.message, "use either timezone: or a timezone embedded in cron, not both"
    end

    test "triggers_by_key returns a copy of the declared triggers" do
      workflow = Class.new(R3x::Workflow::Base)
      manual = workflow.trigger(:manual, key: :refresh)

      workflow.triggers_by_key.clear

      assert_equal({ "manual:refresh" => manual }, workflow.triggers_by_key)
    end

    test "a subclass has its own trigger declarations" do
      parent = Class.new(R3x::Workflow::Base)
      parent.trigger(:schedule, key: :daily, cron: "0 8 * * *")
      child = Class.new(parent)
      child.trigger(:manual, key: :refresh)

      assert_equal ["manual:refresh"], child.triggers_by_key.keys
      assert_equal ["schedule:daily"], parent.triggers_by_key.keys
    end

    test "schedulable_triggers returns only schedules in declaration order" do
      workflow = Class.new(R3x::Workflow::Base) do
        trigger :schedule, key: :weekly, cron: "0 9 * * 1"
        trigger :manual, key: :refresh
        trigger :schedule, key: :daily, cron: "0 8 * * *"
      end

      assert_equal %w[weekly daily], workflow.schedulable_triggers.map(&:key)
    end

    test "triggers returns all registered triggers" do
      klass = Class.new(R3x::Workflow::Base) do
        def self.name
          "Test"
        end
        trigger :schedule, cron: "0 * * * *"
      end

      triggers = klass.triggers

      assert_equal 1, triggers.size
      assert_equal [:schedule], triggers.map(&:type)
    end

    test "trigger :schedule rejects blank cron (empty string and whitespace)" do
      [
        "",
        "   ",
      ].each do |cron|
        error = assert_raises(ConfigurationError) do
          Class.new(R3x::Workflow::Base) do
            def self.name
              "Test"
            end
            trigger(:schedule, cron:)
          end
        end

        assert_includes error.message, "Cron can't be blank"
      end
    end

    test "supported_types lists the supported trigger types in order" do
      assert_equal %i[manual schedule], R3x::Triggers.supported_types
    end

    test "trigger accepts type names as strings" do
      workflow = Class.new(R3x::Workflow::Base) do
        trigger "manual", key: :refresh
        trigger "schedule", key: :daily, cron: "0 8 * * *"
      end

      assert_equal %i[manual schedule], workflow.triggers.map(&:type)
    end

    test "unknown trigger type reports the supported types" do
      workflow = Class.new(R3x::Workflow::Base)

      error = assert_raises(ArgumentError) { workflow.trigger(:unknown) }

      assert_equal "Unknown trigger type: unknown. Supported types: :manual, :schedule", error.message
    end
  end
end
