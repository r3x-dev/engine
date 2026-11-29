# frozen_string_literal: true

require "test_helper"

module R3x
  class RecurringTasksConfigTest < ActiveSupport::TestCase
    setup do
      @original_workflow_paths = ENV["R3X_WORKFLOW_PATHS"]
      @original_timezone = ENV["R3X_TIMEZONE"]
      ENV["R3X_WORKFLOW_PATHS"] = Rails.root.join("test/fixtures/workflows").to_s
      R3x::Workflow::PackLoader.load!(rebuild_registry: true)
    end

    teardown do
      ENV["R3X_WORKFLOW_PATHS"] = @original_workflow_paths
      ENV["R3X_TIMEZONE"] = @original_timezone
      SolidQueue::RecurringTask.dynamic.where("key LIKE 'workflow:test_workflow:%'").delete_all
      SolidQueue::RecurringTask.dynamic.where("key LIKE 'workflow:audit_probe:%'").delete_all
    end

    test "generates recurring tasks from workflow DSL" do
      ENV.delete("R3X_TIMEZONE")

      tasks = RecurringTasksConfig.to_h

      expected_key = "workflow:test_workflow:schedule:"
      task = tasks.find { |k, _| k.start_with?(expected_key) }&.last

      assert task, "Expected task with key starting with #{expected_key}"
      assert_equal "Workflows::TestWorkflow", task["class"]
      assert_equal "0 * * * *", task["schedule"]
      assert_equal "default", task["queue"]
    end

    test "only includes workflows with schedule triggers" do
      workflow_class = Class.new(R3x::Workflow::Base) do
        def self.name
          "Workflows::NoSchedule"
        end
      end

      R3x::Workflow::Registry.register(workflow_class)

      tasks = RecurringTasksConfig.to_h

      assert_not tasks.key?("no_schedule")

      Workflow::Registry.reset!
    end

    test "schedule_all! persists dynamic tasks via SolidQueue" do
      ENV.delete("R3X_TIMEZONE")

      RecurringTasksConfig.schedule_all!

      dynamic_tasks = SolidQueue::RecurringTask.dynamic.where("key LIKE 'workflow:test_workflow:%'")

      assert_predicate dynamic_tasks, :any?, "Expected dynamic tasks to be created"

      task = dynamic_tasks.find { |t| t.key.include?(":schedule:") }

      assert task, "Expected a schedule trigger task"
      assert_equal "Workflows::TestWorkflow", task.class_name
      assert_equal "0 * * * *", task.schedule
    end

    test "schedule_all! logs workflow and trigger context" do
      ENV.delete("R3X_TIMEZONE")
      workflow_class = R3x::Workflow::Registry.fetch("test_workflow")
      schedule_trigger = workflow_class.schedulable_triggers.first

      output = capture_logged_output do
        RecurringTasksConfig.schedule_all!
      end

      assert_includes output, "R3x::RecurringTasksConfig"
      assert_includes output, "r3x.workflow_key=test_workflow"
      assert_includes output, "r3x.trigger_key=#{schedule_trigger.unique_key}"
      assert_includes output, "Scheduled recurring task"
      assert_includes output, "dynamic recurring tasks"
    end

    test "to_h appends timezone to schedule when trigger declares one" do
      workflow_class = Class.new(R3x::Workflow::Base) do
        def self.name
          "Workflows::TimezoneAware"
        end

        trigger :schedule, cron: "0 13 * * *", timezone: "Europe/Paris"
      end

      R3x::Workflow::Registry.register(workflow_class)

      task = RecurringTasksConfig.to_h.values.find { |entry| entry["class"] == "Workflows::TimezoneAware" }

      assert task
      assert_equal "0 13 * * * Europe/Paris", task["schedule"]
    ensure
      Workflow::Registry.reset!
      Workflow::PackLoader.load!(rebuild_registry: true)
    end

    test "to_h uses default timezone env for schedules without explicit timezone" do
      ENV["R3X_TIMEZONE"] = "UTC"

      tasks = RecurringTasksConfig.to_h
      expected_key = "workflow:test_workflow:schedule:"
      task = tasks.find { |k, _| k.start_with?(expected_key) }&.last

      assert task, "Expected task with key starting with #{expected_key}"
      assert_equal "0 * * * * UTC", task["schedule"]
    end

    test "to_h keeps embedded cron timezone without appending env timezone" do
      ENV["R3X_TIMEZONE"] = "UTC"

      workflow_class = Class.new(R3x::Workflow::Base) do
        def self.name
          "Workflows::EmbeddedTimezone"
        end

        trigger :schedule, cron: "0 13 * * * Europe/Paris"
      end

      R3x::Workflow::Registry.register(workflow_class)

      task = RecurringTasksConfig.to_h.values.find { |entry| entry["class"] == "Workflows::EmbeddedTimezone" }

      assert task
      assert_equal "0 13 * * * Europe/Paris", task["schedule"]
    ensure
      Workflow::Registry.reset!
      Workflow::PackLoader.load!(rebuild_registry: true)
    end

    test "schedule_all! removes stale dynamic tasks" do
      SolidQueue.schedule_recurring_task(
        "workflow:test_workflow:stale_trigger",
        class: R3x::TestSupport::DashboardWorkflowJob.name,
        args: ["stale"],
        schedule: "0 * * * *",
      )

      assert SolidQueue::RecurringTask.dynamic.find_by(key: "workflow:test_workflow:stale_trigger")

      RecurringTasksConfig.schedule_all!

      assert_not SolidQueue::RecurringTask.dynamic.find_by(key: "workflow:test_workflow:stale_trigger")
    end

    test "load_and_schedule! preserves recurring tasks when a configured workflow path is missing" do
      task_key = "workflow:audit_probe:schedule:probe"
      SolidQueue.schedule_recurring_task(
        task_key,
        class: R3x::TestSupport::DashboardWorkflowJob.name,
        args: ["schedule:probe"],
        schedule: "0 * * * *",
      )
      ENV["R3X_WORKFLOW_PATHS"] = Rails.root.join("tmp/missing-workflow-catalog").to_s

      error = assert_raises(ArgumentError) do
        Workflow::Boot.load_and_schedule!
      end

      assert_includes error.message, "R3X_WORKFLOW_PATHS"
      assert_predicate SolidQueue::RecurringTask.where(key: task_key), :exists?
    end

    test "schedule_all! is idempotent" do
      RecurringTasksConfig.schedule_all!
      first_count = SolidQueue::RecurringTask.dynamic.where("key LIKE 'workflow:test_workflow:%'").count

      RecurringTasksConfig.schedule_all!
      second_count = SolidQueue::RecurringTask.dynamic.where("key LIKE 'workflow:test_workflow:%'").count

      assert_equal first_count, second_count
    end

    test "schedule_all! updates scheduling fields without replacing operator metadata" do
      workflow = Workflow::Registry.fetch("test_workflow")
      trigger = workflow.schedulable_triggers.first
      key = Workflow::RecurringTaskKey.build(workflow_key: workflow.workflow_key, trigger_key: trigger.unique_key)
      task = SolidQueue::RecurringTask.create!(
        key:, class_name: R3x::TestSupport::DashboardWorkflowJob.name, arguments: ["old"], schedule: "0 1 * * *",
        queue_name: "old", priority: 7, description: "Operator description", static: false
      )

      RecurringTasksConfig.schedule_all!
      task.reload

      assert_equal workflow.name, task.class_name
      assert_equal [trigger.unique_key], task.arguments
      assert_equal trigger.schedule, task.schedule
      assert_equal ActiveJob::Base.default_queue_name, task.queue_name
      assert_equal 7, task.priority
      assert_equal "Operator description", task.description
      assert_not_predicate task, :static?
    end

    test "schedule_all! refuses a static key collision and rolls back stale task deletion" do
      workflow = Workflow::Registry.fetch("test_workflow")
      trigger = workflow.schedulable_triggers.first
      key = Workflow::RecurringTaskKey.build(workflow_key: workflow.workflow_key, trigger_key: trigger.unique_key)
      task = SolidQueue::RecurringTask.create!(
        key:, class_name: workflow.name, arguments: ["static"], schedule: "0 1 * * *", static: true,
      )
      stale_task = SolidQueue::RecurringTask.create!(
        key: "workflow:audit_probe:schedule:stale", class_name: workflow.name, schedule: "0 1 * * *", static: false,
      )
      original_attributes = task.attributes

      assert_raises(ActiveRecord::RecordNotUnique, ActiveRecord::RecordNotFound) do
        RecurringTasksConfig.schedule_all!
      end

      assert_equal original_attributes, task.reload.attributes
      assert_predicate SolidQueue::RecurringTask.where(id: stale_task.id), :exists?
    end

    test "schedule_all! validates schedules before committing stale task deletion" do
      workflow = Workflow::Registry.fetch("test_workflow")
      workflow.schedulable_triggers.first.stubs(:schedule).returns("not a schedule")
      stale_task = SolidQueue::RecurringTask.create!(
        key: "workflow:audit_probe:schedule:stale", class_name: workflow.name, schedule: "0 1 * * *", static: false,
      )

      error = assert_raises(ActiveRecord::RecordInvalid) do
        RecurringTasksConfig.schedule_all!
      end

      assert error.record.errors.of_kind?(:schedule, :unsupported)
      assert_predicate SolidQueue::RecurringTask.where(id: stale_task.id), :exists?
    end

    test "load_and_schedule! propagates SQL errors from recurring task synchronization" do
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

    test "schedule_all! does not delete foreign dynamic tasks" do
      SolidQueue.schedule_recurring_task(
        "foreign_system:task",
        class: R3x::TestSupport::DashboardWorkflowJob.name,
        args: ["foreign"],
        schedule: "0 * * * *",
      )

      RecurringTasksConfig.schedule_all!

      assert SolidQueue::RecurringTask.dynamic.find_by(key: "foreign_system:task")
    ensure
      SolidQueue::RecurringTask.dynamic.where(key: "foreign_system:task").delete_all
    end
  end
end
