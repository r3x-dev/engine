# frozen_string_literal: true

require "test_helper"

module R3x
  class RecurringTasksConfigTest < ActiveSupport::TestCase
    def run
      with_env("R3X_WORKFLOW_PATHS" => Rails.root.join("test/fixtures/workflows").to_s) { super }
    end

    setup do
      R3x::Workflow::PackLoader.load!(rebuild_registry: true)
    end

    test "generates recurring tasks from workflow DSL" do
      with_env("R3X_TIMEZONE" => nil) do
        tasks = RecurringTasksConfig.to_h

        expected_key = "workflow:test_workflow:schedule:"
        task = tasks.find { |k, _| k.to_s.start_with?(expected_key) }&.last

        assert task, "Expected task with key starting with #{expected_key}"
        assert_equal "Workflows::TestWorkflow", task[:class]
        assert_equal "0 * * * * Etc/UTC", task[:cron]
        assert_equal "default", task.dig(:set, :queue)
      end
    end

    test "only includes workflows with schedule triggers" do
      workflow_class = Class.new(R3x::Workflow::Base) do
        def self.name
          "Workflows::NoSchedule"
        end
      end

      R3x::Workflow::Registry.register(workflow_class)

      tasks = RecurringTasksConfig.to_h

      assert_not tasks.keys.any? { |key| key.to_s.start_with?("workflow:no_schedule:") }

      Workflow::Registry.reset!
    end

    test "schedule_all! logs workflow and trigger context" do
      with_env("R3X_TIMEZONE" => nil) do
        workflow_class = R3x::Workflow::Registry.fetch("test_workflow")
        schedule_trigger = workflow_class.schedulable_triggers.first

        output = capture_logged_output do
          RecurringTasksConfig.schedule_all!
        end

        assert_includes output, "R3x::RecurringTasksConfig"
        assert_includes output, "r3x.workflow_key=test_workflow"
        assert_includes output, "r3x.trigger_key=#{schedule_trigger.unique_key}"
        assert_includes output, "Scheduled recurring task"
        assert_includes output, "recurring tasks"
      end
    end

    test "to_h appends timezone to schedule when trigger declares one" do
      workflow_class = Class.new(R3x::Workflow::Base) do
        def self.name
          "Workflows::TimezoneAware"
        end

        trigger :schedule, cron: "0 13 * * *", timezone: "Europe/Paris"
      end

      R3x::Workflow::Registry.register(workflow_class)

      task = RecurringTasksConfig.to_h.values.find { |entry| entry[:class] == "Workflows::TimezoneAware" }

      assert task
      assert_equal "0 13 * * * Europe/Paris", task[:cron]
    ensure
      Workflow::Registry.reset!
      Workflow::PackLoader.load!(rebuild_registry: true)
    end

    test "to_h uses default timezone env for schedules without explicit timezone" do
      with_env("R3X_TIMEZONE" => "UTC") do
        tasks = RecurringTasksConfig.to_h
        expected_key = "workflow:test_workflow:schedule:"
        task = tasks.find { |k, _| k.to_s.start_with?(expected_key) }&.last

        assert task, "Expected task with key starting with #{expected_key}"
        assert_equal "0 * * * * UTC", task[:cron]
      end
    end

    test "to_h keeps embedded cron timezone without appending env timezone" do
      with_env("R3X_TIMEZONE" => "UTC") do
        workflow_class = Class.new(R3x::Workflow::Base) do
          def self.name
            "Workflows::EmbeddedTimezone"
          end

          trigger :schedule, cron: "0 13 * * * Europe/Paris"
        end

        R3x::Workflow::Registry.register(workflow_class)

        task = RecurringTasksConfig.to_h.values.find { |entry| entry[:class] == "Workflows::EmbeddedTimezone" }

        assert task
        assert_equal "0 13 * * * Europe/Paris", task[:cron]
      ensure
        Workflow::Registry.reset!
        Workflow::PackLoader.load!(rebuild_registry: true)
      end
    end

    test "load_and_schedule! rejects a missing workflow path" do
      with_env("R3X_WORKFLOW_PATHS" => Rails.root.join("tmp/missing-workflow-catalog").to_s) do
        error = assert_raises(ArgumentError) do
          Workflow::Boot.load_and_schedule!
        end

        assert_includes error.message, "R3X_WORKFLOW_PATHS"
      end
    end

    %w[good_jobs good_job_settings good_job_processes good_job_executions good_job_concurrency_claims good_job_batches].each do |table|
      test "scheduling requires #{table}" do
        GoodJob::Job.connection.execute("ALTER TABLE #{table} RENAME TO unavailable_table")

        error = assert_raises(ActiveRecord::StatementInvalid) { RecurringTasksConfig.schedule_all! }

        assert_includes error.message, table
      end
    end

    test "the scheduler requires a unique occurrence index" do
      GoodJob::Job.connection.execute("DROP INDEX index_good_jobs_on_cron_key_and_cron_at_cond")

      assert_raises(ActiveRecord::StatementInvalid) { RecurringTasksConfig.schedule_all! }
    end

    test "preparing a schedule never queues a probe job" do
      assert_no_difference -> { GoodJob::Job.count } do
        RecurringTasksConfig.schedule_all!
      end
    end

    test "load_and_schedule! propagates SQL errors from scheduling" do
      scheduling_error = ActiveRecord::StatementInvalid.new("Queue verification failed")
      RecurringTasksConfig.stubs(:schedule_all!).raises(scheduling_error)

      error = assert_raises(ActiveRecord::StatementInvalid) do
        Workflow::Boot.load_and_schedule!
      end

      assert_same scheduling_error, error
    end

    test "load_and_schedule! requires the database to be prepared" do
      scheduling_error = ActiveRecord::NoDatabaseError.new("Database has not been prepared")
      RecurringTasksConfig.stubs(:schedule_all!).raises(scheduling_error)

      error = assert_raises(ActiveRecord::NoDatabaseError) do
        Workflow::Boot.load_and_schedule!
      end

      assert_same scheduling_error, error
    end
  end
end
