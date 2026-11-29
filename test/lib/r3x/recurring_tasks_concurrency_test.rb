# frozen_string_literal: true

require "test_helper"
require_relative "../../fixtures/workflows/test_workflow/workflow"

class R3x::RecurringTasksConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    skip "SQLite serializes the preceding stale-task deletion" unless SolidQueue::RecurringTask.connection.adapter_name == "PostgreSQL"

    @original_workflows = R3x::Workflow::Registry.all
    R3x::Workflow::Registry.replace!([Workflows::TestWorkflow])
    TestDbCleanup.clear_runtime_tables!
    trigger = Workflows::TestWorkflow.schedulable_triggers.first
    @key = R3x::Workflow::RecurringTaskKey.build(workflow_key: Workflows::TestWorkflow.workflow_key, trigger_key: trigger.unique_key)
  end

  teardown do
    if @original_workflows
      TestDbCleanup.clear_runtime_tables!
      R3x::Workflow::Registry.replace!(@original_workflows)
    end
  end

  test "two schedulers create the same missing task without aborting either synchronization" do
    reads = Queue.new
    release = Queue.new
    failures = Queue.new
    checked = {}
    mutex = Mutex.new
    threads = []
    subscriber = ->(event) do
      next unless event.payload[:name] == "SolidQueue::RecurringTask Load"
      next unless event.payload[:binds].any? { |bind| bind.name == "key" && bind.value_for_database == @key }

      first_read = mutex.synchronize do
        connection = event.payload.fetch(:connection)
        next false if checked[connection]

        checked[connection] = true
      end
      next unless first_read

      reads << true
      raise "Timed out waiting to release concurrent scheduler reads" unless release.pop(timeout: 10)
    end

    ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
      threads = 2.times.map do
        Thread.new do # rubocop:disable ThreadSafety/NewThread -- Exercise real concurrent database connections.
          SolidQueue::RecurringTask.connection_pool.with_connection do |connection|
            connection.transaction do
              connection.execute("SET LOCAL lock_timeout = '5s'")
              connection.execute("SET LOCAL statement_timeout = '5s'")
              R3x::RecurringTasksConfig.schedule_all!
            end
          end
        rescue => error
          failures << error
        end
      end

      2.times { assert reads.pop(timeout: 10), "Both schedulers must read the missing task before either inserts it" }

      assert_not SolidQueue::RecurringTask.exists?(key: @key)

      2.times { release << true }

      threads.each { |thread| assert thread.join(10), "Scheduler did not finish within its database timeout" }
    end

    assert_empty Array.new(failures.size) { failures.pop }

    task = SolidQueue::RecurringTask.find_by!(key: @key)

    assert_equal 1, SolidQueue::RecurringTask.where(key: @key).count
    assert_equal Workflows::TestWorkflow.name, task.class_name
    assert_equal [Workflows::TestWorkflow.schedulable_triggers.first.unique_key], task.arguments
    assert_not_predicate task, :static?
  ensure
    2.times { release << true } if release
    threads&.each do |thread|
      thread.kill if thread.alive?
      thread.join(10)
    end
  end
end
