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

    test "schedule_all! persists dashboard metadata matching the GoodJob cron entries" do
      with_env("R3X_TIMEZONE" => nil) do
        cron = RecurringTasksConfig.schedule_all!
        task = RecurringTask.find_by!(class_name: "Workflows::TestWorkflow")
        entry = GoodJob::CronEntry.new(cron.fetch(task.key.to_sym).merge(key: task.key.to_sym))

        assert_predicate entry, :valid?
        assert_equal entry.job_class, task.class_name
        assert_equal entry.args, task.arguments
        assert_equal entry.set.fetch(:queue), task.queue_name
        assert_equal entry.display_schedule, task.schedule
      end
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

    test "schedule_all! removes stale workflow tasks" do
      RecurringTask.create!(
        key: "workflow:test_workflow:stale_trigger",
        class_name: R3x::TestSupport::DashboardWorkflowJob.name,
        queue_name: "default",
        arguments: ["stale"],
        schedule: "0 * * * *",
      )

      RecurringTasksConfig.schedule_all!

      assert_not RecurringTask.exists?(key: "workflow:test_workflow:stale_trigger")
    end

    test "load_and_schedule! preserves recurring tasks when a configured workflow path is missing" do
      task_key = "workflow:audit_probe:schedule:probe"
      RecurringTask.create!(
        key: task_key,
        class_name: R3x::TestSupport::DashboardWorkflowJob.name,
        queue_name: "default",
        arguments: ["schedule:probe"],
        schedule: "0 * * * *",
      )
      with_env("R3X_WORKFLOW_PATHS" => Rails.root.join("tmp/missing-workflow-catalog").to_s) do
        error = assert_raises(ArgumentError) do
          Workflow::Boot.load_and_schedule!
        end

        assert_includes error.message, "R3X_WORKFLOW_PATHS"
        assert_predicate RecurringTask.where(key: task_key), :exists?
      end
    end

    test "schedule_all! is idempotent" do
      RecurringTasksConfig.schedule_all!
      first_count = RecurringTask.where("key LIKE 'workflow:test_workflow:%'").count

      RecurringTasksConfig.schedule_all!
      second_count = RecurringTask.where("key LIKE 'workflow:test_workflow:%'").count

      assert_equal first_count, second_count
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

    test "a missing dashboard table leaves the current cron schedule available" do
      RecurringTask.connection.execute("ALTER TABLE r3x_recurring_tasks RENAME TO unavailable_table")
      expected = RecurringTasksConfig.to_h

      logs = capture_logged_output { assert_equal expected, RecurringTasksConfig.schedule_all! }

      assert_includes logs, "Dashboard schedule sync failed"
      assert_includes logs, "r3x_recurring_tasks"
    end

    test "a failed dashboard upsert rolls back stale removal without losing cron" do
      task = RecurringTask.create!(
        key: "workflow:old:schedule:removed",
        class_name: "Workflows::Old",
        queue_name: "default",
        arguments: ["schedule:removed"],
        schedule: "0 * * * *",
      )
      RecurringTask.connection.execute("ALTER TABLE r3x_recurring_tasks ADD CONSTRAINT reject_refresh CHECK (false) NOT VALID")

      assert_equal RecurringTasksConfig.to_h, RecurringTasksConfig.schedule_all!
      assert_predicate task.reload, :persisted?
    end

    test "a missing dashboard column leaves cron available" do
      RecurringTask.connection.remove_column(:r3x_recurring_tasks, :queue_name)
      RecurringTask.reset_column_information

      logs = capture_logged_output { assert_equal RecurringTasksConfig.to_h, RecurringTasksConfig.schedule_all! }

      assert_includes logs, "Dashboard schedule sync failed"
      assert_includes logs, "queue_name"
    ensure
      RecurringTask.reset_column_information
    end

    test "a missing dashboard index leaves cron available" do
      RecurringTask.connection.remove_index(:r3x_recurring_tasks, :key)
      RecurringTask.reset_column_information

      assert_equal RecurringTasksConfig.to_h, RecurringTasksConfig.schedule_all!
    ensure
      RecurringTask.reset_column_information
    end

    test "invalid upsert arguments do not look like a dashboard outage" do
      RecurringTask.stubs(:upsert_all).raises(ArgumentError, "Unexpected input")

      error = assert_raises(ArgumentError) { RecurringTasksConfig.schedule_all! }

      assert_equal "Unexpected input", error.message
    end

    test "load_and_schedule! propagates SQL errors from scheduling" do
      scheduling_error = ActiveRecord::StatementInvalid.new("Recurring task synchronization failed")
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

    test "schedule_all! does not delete foreign tasks" do
      RecurringTask.create!(
        key: "foreign_system:task",
        class_name: R3x::TestSupport::DashboardWorkflowJob.name,
        queue_name: "default",
        arguments: ["foreign"],
        schedule: "0 * * * *",
      )

      RecurringTasksConfig.schedule_all!

      assert RecurringTask.exists?(key: "foreign_system:task")
    end
  end
end
